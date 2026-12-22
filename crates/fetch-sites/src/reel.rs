use std::mem;
use std::num::NonZeroUsize;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_clock::Clock;
use team_fetch::failure::{ChromeWas, Failure};
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link, Place};
use team_fetch::moment::Look;
use team_fetch::record::Fetched;
use team_fetch::text::Text;
use team_platform::Platform;

use crate::capability::Capabilities;
use crate::curl;
use crate::frames::{self, Looked, Looking};
use crate::heard::Heard;
use crate::hosts::Reach;
use crate::page::{self, unless_it_ends};
use crate::pictures::{self, Pictures};
use crate::spacing::{Spaced, Spacing};
use crate::speech::Speech;
use crate::stage::{Ending, Runner, Runs};
use crate::still::Stills;
use crate::update::{self, Current};
use crate::versions::Version;
use crate::yt_dlp::{Head, Video, YtDlp, formats};

const SHARE_LIMIT: Duration = Duration::from_secs(60);
const HOME: &str = "/";
const LOGIN_PAGE: &str = "/accounts/login";
const A_POST: &str = "https://www.instagram.com/p/";
const NO_CAPTION: &str = "The post has no caption.";

pub struct Reel<'a> {
    platform: &'a dyn Platform,
    runner: &'a dyn Runner,
    clock: &'a dyn Clock,
    capabilities: Capabilities<'a>,
    work: PathBuf,
}

impl<'a> Reel<'a> {
    #[must_use]
    pub fn new(
        platform: &'a dyn Platform,
        runner: &'a dyn Runner,
        clock: &'a dyn Clock,
        capabilities: Capabilities<'a>,
        work: &Path,
    ) -> Self {
        Self {
            platform,
            runner,
            clock,
            capabilities,
            work: work.to_path_buf(),
        }
    }
}

impl Fetcher for Reel<'_> {
    fn kind(&self) -> Kind {
        Kind::Reel
    }

    fn capability(&self) -> Capability {
        self.capabilities.of(Kind::Reel)
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        let lacking = |capabilities: &Capabilities<'_>| capabilities.suffice_for(Kind::Reel);
        self.answered(link, lacking, |answered| {
            let Answered {
                link,
                version,
                lacking,
                mut yt_dlp,
                head,
                seen: Seen { videos, pictures },
            } = answered;
            let heard = if videos.is_empty() && link.address().starts_with(A_POST) {
                Heard::default()
            } else {
                let speech = Speech::new(self.platform, self.runner, &self.work);
                Heard::of(&videos, &link, &mut yt_dlp, &speech, lacking)?
            };
            let turned_away = matches!(
                heard.failed,
                Some(Failure::RateLimit { .. } | Failure::LoginWall { .. })
            );
            let pictures = if turned_away || !self.capabilities.decodes() {
                Pictures::unread(pictures.len())
            } else {
                let stills = Stills::new(self.runner, &self.work);
                Pictures::read(&pictures, &mut yt_dlp.runs, &stills)?
            };
            let tools = heard.tools(&version);
            let text = [Some(head.description.as_str()), heard.speech.as_deref()]
                .into_iter()
                .flatten()
                .collect::<Vec<_>>()
                .join("\n\n");
            let text = match Text::read(&text) {
                Some(text) => text,
                None if !pictures.images.is_empty() => {
                    Text::read(NO_CAPTION).ok_or(Failure::NothingReadable)?
                }
                None => {
                    return Err(heard
                        .failed
                        .or(pictures.failed)
                        .unwrap_or(Failure::NothingReadable));
                }
            };
            Ok(Fetched {
                link,
                kind: Kind::Reel,
                title: head.title,
                author: head.author,
                published: head.published,
                text,
                source: if heard.speech.is_some() {
                    "yt-dlp audio"
                } else if !pictures.images.is_empty() {
                    pictures::SOURCE
                } else {
                    "yt-dlp caption"
                },
                missing: heard.missing.into_iter().chain(pictures.missing).collect(),
                hosts: yt_dlp.runs.hosts,
                tools,
                images: pictures.images,
            })
        })
    }

    fn look(&self, link: &Link, video: NonZeroUsize, look: &Look) -> Result<Fetched, Failure> {
        let lacking = |capabilities: &Capabilities<'_>| capabilities.suffice_to_look(Kind::Reel);
        self.answered(link, lacking, |answered| {
            let Answered {
                link,
                version,
                mut yt_dlp,
                head,
                seen,
                ..
            } = answered;
            let looking = Looking {
                link: &link,
                yt_dlp: &mut yt_dlp,
                runner: self.runner,
                work: &self.work,
            };
            let Looked {
                text,
                source,
                missing,
                images,
            } = frames::looked(looking, &seen.videos, video, look)?;
            Ok(Fetched {
                link,
                kind: Kind::Reel,
                title: head.title,
                author: head.author,
                published: head.published,
                text,
                source,
                missing,
                hosts: yt_dlp.runs.hosts,
                tools: frames::tools(&version),
                images,
            })
        })
    }
}

struct Answered<'r> {
    link: Link,
    version: Version,
    lacking: Option<Failure>,
    yt_dlp: YtDlp<'r>,
    head: Head,
    seen: Seen,
}

impl Reel<'_> {
    fn answered<T>(
        &self,
        link: &Link,
        needs: impl FnOnce(&Capabilities<'_>) -> Result<Option<Failure>, Failure>,
        then: impl FnOnce(Answered<'_>) -> Result<T, Failure>,
    ) -> Result<T, Failure> {
        if link.kind() != Kind::Reel {
            return Err(Failure::KindNotRead(link.kind()));
        }
        self.runner.ready()?;
        let lacking = needs(&self.capabilities)?;
        let Current { version, asked } = update::current(
            self.platform,
            self.runner,
            self.clock,
            &self.capabilities,
            Kind::Reel,
        )?;
        let spaced = Spaced {
            spacing: &Spacing::new(self.platform, self.clock),
            runner: self.runner,
        };
        let mut runs = Runs::new(&spaced, &self.work).having_asked(asked);
        let link = if *link.place() == Place::ReelShare {
            reel_shared(link, &mut runs, self.capabilities.chrome())?
        } else {
            link.clone()
        };
        let mut yt_dlp = YtDlp::new(&version, Kind::Reel, runs);
        let answer = yt_dlp.answer(&link, &["--ignore-no-formats-error"])?;
        let head = Head::of(&answer);
        let seen = Seen::of(answer, link.address().starts_with(A_POST));
        then(Answered {
            link,
            version,
            lacking,
            yt_dlp,
            head,
            seen,
        })
    }
}

fn reel_shared(
    share: &Link,
    runs: &mut Runs<'_>,
    chrome: Option<PathBuf>,
) -> Result<Link, Failure> {
    let reach = Reach::of(Kind::Reel);
    let stage = curl::redirect(reach, SHARE_LIMIT, curl::user_agent(share), share);
    let ran = runs.run(&stage)?;
    let host = share.host().clone();
    let redirected = curl::redirected(&ran, &stage, share)?;
    if let Some(link) = redirected.as_ref().and_then(|link| resolved(link, &host)) {
        return link;
    }
    let Some(chrome) = chrome else {
        return Err(Failure::ShareNotResolved {
            host,
            chrome: ChromeWas::Missing,
        });
    };
    if let Some(link) = browse(chrome, share, runs)?.and_then(|link| resolved(&link, &host)) {
        return link;
    }
    Err(Failure::ShareNotResolved {
        host,
        chrome: ChromeWas::NoReel,
    })
}

fn resolved(link: &Link, host: &Host) -> Option<Result<Link, Failure>> {
    if matches!(link.place(), Place::Reel { .. }) {
        Some(Ok(link.clone()))
    } else if is_login_wall(link) {
        Some(Err(Failure::LoginWall { host: host.clone() }))
    } else {
        None
    }
}

fn browse(chrome: PathBuf, share: &Link, runs: &mut Runs<'_>) -> Result<Option<Link>, Failure> {
    let stage = page::headless(chrome, curl::AS_CHROME, Reach::of(Kind::Reel), share);
    let Some(ran) = unless_it_ends(runs.run(&stage))? else {
        return Ok(None);
    };
    if ran.ending != Ending::Exited(0) {
        return Ok(None);
    }
    Ok(canonical(&String::from_utf8_lossy(&ran.output)))
}

fn canonical(dom: &str) -> Option<Link> {
    [
        ("meta", "property", "og:url", "content"),
        ("link", "rel", "canonical", "href"),
    ]
    .into_iter()
    .find_map(|(tag, key, value, address)| {
        let opening = format!("<{tag} ");
        let tags = dom.split(&opening).skip(1);
        tags.filter_map(|tag| tag.split_once('>').map(|(tag, _)| tag))
            .filter(|tag| attribute(tag, key) == Some(value))
            .find_map(|tag| Link::parse(attribute(tag, address)?).ok())
    })
}

fn attribute<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    let mut rest = tag;
    while let Some((head, after)) = rest.split_once(name) {
        let before = head.chars().next_back();
        rest = after;
        if before.is_some_and(|before| !before.is_whitespace()) {
            continue;
        }
        let quoted = rest.trim_start().strip_prefix('=')?.trim_start();
        let quote = quoted
            .chars()
            .next()
            .filter(|quote| matches!(quote, '"' | '\''))?;
        return quoted
            .strip_prefix(quote)?
            .split_once(quote)
            .map(|(value, _)| value);
    }
    None
}

fn is_login_wall(link: &Link) -> bool {
    let site = link.address().strip_prefix("https://");
    let site = site.map(|site| site.strip_prefix("www.").unwrap_or(site));
    let Some(path) = site.and_then(|site| site.strip_prefix("instagram.com")) else {
        return false;
    };
    path.split('?').next() == Some(HOME) || path.starts_with(LOGIN_PAGE)
}

struct Seen {
    videos: Vec<Video>,
    pictures: Vec<Value>,
}

impl Seen {
    fn of(mut answer: Value, a_post: bool) -> Self {
        let entries = answer.get_mut("entries").and_then(Value::as_array_mut);
        let entries = entries.map(mem::take);
        let (videos, stills): (Vec<_>, Vec<_>) = (1..)
            .zip(entries.unwrap_or_else(|| vec![answer]))
            .partition(|(_, entry)| !formats(entry).is_empty() || has_length(entry));
        Self {
            videos: videos
                .into_iter()
                .map(|(place, answer)| Video { place, answer })
                .collect(),
            pictures: if a_post {
                stills.into_iter().map(|(_, still)| still).collect()
            } else {
                Vec::new()
            },
        }
    }
}

fn has_length(entry: &Value) -> bool {
    let seconds = entry.get("duration").and_then(Value::as_f64);
    seconds.is_some_and(|seconds| seconds > 0.0)
}
