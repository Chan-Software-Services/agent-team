use std::mem;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_clock::Clock;
use team_fetch::failure::{ChromeWas, Failure};
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link, Place};
use team_fetch::record::Fetched;
use team_fetch::text::Text;
use team_platform::Platform;

use crate::capability::Capabilities;
use crate::curl;
use crate::heard::Heard;
use crate::hosts::Reach;
use crate::page::{self, unless_it_ends};
use crate::spacing::{Spaced, Spacing};
use crate::speech::Speech;
use crate::stage::{Ending, Runner, Runs};
use crate::update::{self, Current};
use crate::yt_dlp::{Head, Video, YtDlp, formats};

const SHARE_LIMIT: Duration = Duration::from_secs(60);
const HOME: &str = "/";
const LOGIN_PAGE: &str = "/accounts/login";
const A_POST: &str = "https://www.instagram.com/p/";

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
        if link.kind() != Kind::Reel {
            return Err(Failure::KindNotRead(link.kind()));
        }
        self.runner.ready()?;
        let lacking = self.capabilities.suffice_for(Kind::Reel)?;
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
        let link = &if *link.place() == Place::ReelShare {
            reel_shared(link, &mut runs, self.capabilities.chrome())?
        } else {
            link.clone()
        };
        let mut yt_dlp = YtDlp::new(&version, Kind::Reel, runs);
        let answer = yt_dlp.answer(link, &["--ignore-no-formats-error"])?;
        let head = Head::of(&answer);
        let videos = videos(answer);
        let heard = if videos.is_empty() && link.address().starts_with(A_POST) {
            Heard::default()
        } else {
            let speech = Speech::new(self.platform, self.runner, &self.work);
            Heard::of(&videos, link, &mut yt_dlp, &speech, lacking)?
        };
        let tools = heard.tools(&version);
        let text = [Some(head.description.as_str()), heard.speech.as_deref()]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
            .join("\n\n");
        let text =
            Text::read(&text).ok_or_else(|| heard.failed.unwrap_or(Failure::NothingReadable))?;
        Ok(Fetched {
            link: link.clone(),
            kind: Kind::Reel,
            title: head.title,
            author: head.author,
            published: head.published,
            text,
            source: if heard.speech.is_some() {
                "yt-dlp audio"
            } else {
                "yt-dlp caption"
            },
            missing: heard.missing.into_iter().collect(),
            hosts: yt_dlp.runs.hosts,
            tools,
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
        let tags = dom.match_indices(&opening).map(|(at, _)| &dom[at..]);
        tags.filter_map(|tag| tag.split_once('>').map(|(tag, _)| tag))
            .filter(|tag| attribute(tag, key) == Some(value))
            .find_map(|tag| Link::parse(attribute(tag, address)?).ok())
    })
}

fn attribute<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    let mut rest = tag;
    while let Some(at) = rest.find(name) {
        let before = rest[..at].chars().next_back();
        rest = &rest[at + name.len()..];
        if before.is_some_and(|before| !before.is_whitespace()) {
            continue;
        }
        let quoted = rest.trim_start().strip_prefix('=')?.trim_start();
        let quote = quoted
            .chars()
            .next()
            .filter(|quote| matches!(quote, '"' | '\''))?;
        return quoted[1..].split_once(quote).map(|(value, _)| value);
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

fn videos(mut answer: Value) -> Vec<Video> {
    let entries = answer.get_mut("entries").and_then(Value::as_array_mut);
    let entries = entries.map(mem::take);
    (1..)
        .zip(entries.unwrap_or_else(|| vec![answer]))
        .filter(|(_, entry)| !formats(entry).is_empty() || has_length(entry))
        .map(|(place, answer)| Video { place, answer })
        .collect()
}

fn has_length(entry: &Value) -> bool {
    let seconds = entry.get("duration").and_then(Value::as_f64);
    seconds.is_some_and(|seconds| seconds > 0.0)
}
