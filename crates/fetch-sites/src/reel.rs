use std::mem;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_clock::{Clock, Timestamp};
use team_fetch::failure::Failure;
use team_fetch::fetcher::{Capability, Extent, Fetcher};
use team_fetch::link::{Host, Kind, Link, Place};
use team_fetch::record::{Fetched, Missing, NoTranscript};
use team_fetch::text::{Line, Text};
use team_platform::Platform;

use crate::capability::Capabilities;
use crate::hosts::Reach;
use crate::install;
use crate::pins::{PINS, YT_DLP};
use crate::spacing::Spacing;
use crate::speech::{Said, Sound, Speech};
use crate::stage::{Ran, Runner, Stage};
use crate::yt_dlp::Errors;
use crate::{curl, work, yt_dlp};

const SHARE_LIMIT: Duration = Duration::from_secs(60);
const METADATA_LIMIT: Duration = Duration::from_secs(120);
const DOWNLOAD_LIMIT: Duration = Duration::from_secs(300);
const RATE_LIMIT: [&str; 4] = [
    "rate-limit",
    "http error 429",
    "too many requests",
    "wait a few minutes",
];
const LOGIN_WALL: [&str; 5] = [
    "--cookies",
    "registered users",
    "redirected to the login page",
    "http error 401",
    "http error 407",
];
const HOME: &str = "/";
const LOGIN_PAGE: &str = "/accounts/login";
const A_POST: &str = "https://www.instagram.com/p/";
const MOST_AUDIO_BYTES: u64 = 100 * 1024 * 1024;

pub struct Reel<'a> {
    platform: &'a dyn Platform,
    runner: &'a dyn Runner,
    spacing: Spacing<'a>,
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
            spacing: Spacing::new(platform, clock),
            capabilities,
            work: work.to_path_buf(),
        }
    }

    fn reel_shared(&self, share: &Link, hosts: &mut Vec<Host>) -> Result<Link, Failure> {
        let stage = curl::stage(
            Reach::of(Kind::Reel),
            SHARE_LIMIT,
            curl::AS_CHROME,
            [
                "--proto",
                "=https",
                "--output",
                "/dev/null",
                "--write-out",
                "%{http_code} %{redirect_url}",
                "--",
                share.address(),
            ],
        );
        let ran = self.ask(&stage, hosts)?;
        ran.ended_well(&stage, share.host(), curl::NAME)?;
        let host = share.host().clone();
        let answer = String::from_utf8_lossy(&ran.output);
        let (status, address) = answer.split_once(' ').unwrap_or_default();
        match status.parse() {
            Ok(401 | 407) => return Err(Failure::LoginWall { host }),
            Ok(429) => return Err(Failure::RateLimit { host }),
            Ok(status @ (404 | 410)) => return Err(Failure::NothingThere { host, status }),
            _ => {}
        }
        match Link::parse(address) {
            Ok(link) if matches!(link.place(), Place::Reel { .. }) => Ok(link),
            Ok(link) if is_login_wall(&link) => Err(Failure::LoginWall { host }),
            Err(why @ Failure::PrivateAddress { .. }) => Err(why),
            _ => Err(Failure::NoUsableAnswer {
                host,
                tool: curl::NAME,
                code: 0,
            }),
        }
    }

    fn post(&self, link: &Link, hosts: &mut Vec<Host>) -> Result<Post, Failure> {
        let stage = yt_dlp::stage(
            &install::tools(self.platform),
            Reach::of(Kind::Reel),
            METADATA_LIMIT,
            ["-J", "--ignore-no-formats-error", "--", link.address()],
        );
        let ran = self.ask(&stage, hosts)?;
        if let Err(why) = ran.ended_well(&stage, link.host(), YT_DLP.name) {
            return Err(turned_away(&ran, link.host())
                .or_else(|| nothing_there(&ran, link.host()))
                .unwrap_or(why));
        }
        Post::read(&ran.output).ok_or_else(|| Failure::NoUsableAnswer {
            host: link.host().clone(),
            tool: YT_DLP.name,
            code: 0,
        })
    }

    fn audios(&self, post: &Post, link: &Link, hosts: &mut Vec<Host>) -> Result<Audios, Failure> {
        let speech = Speech::new(self.platform, self.runner, &self.work);
        let mut audios = Audios::default();
        let mut bytes_left = MOST_AUDIO_BYTES;
        for (index, video) in post.videos.iter().enumerate() {
            if !may_hold_sound(&video.answer) {
                continue;
            }
            let number = index + 1;
            let file = format!("audio-{number}");
            match self.download(video, &file, bytes_left, link, hosts)? {
                Download::Done(bytes) => bytes_left = bytes_left.saturating_sub(bytes),
                Download::Nothing(why) => {
                    if audios.lose(why) {
                        break;
                    }
                    continue;
                }
            }
            match speech.sound(&file)? {
                Sound::Present => audios.had.push(Audio { number, file }),
                Sound::Absent => {}
                Sound::Unknown => audios.lost = true,
            }
        }
        Ok(audios)
    }

    fn heard(&self, post: &Post, link: &Link, hosts: &mut Vec<Host>) -> Result<Heard, Failure> {
        let Audios { had, lost, failed } = self.audios(post, link, hosts)?;
        let files = had.iter().map(|audio| audio.file.clone());
        let speech = Speech::new(self.platform, self.runner, &self.work);
        let each = match speech.of(&files.collect::<Vec<_>>())? {
            Said::TooLong => return Ok(Heard::nothing(NoTranscript::TooLong)),
            Said::Each(each) => each,
        };
        let lost = lost || each.iter().any(Option::is_none);
        let transcribed = each.iter().any(Option::is_some);
        let said = had
            .iter()
            .zip(each)
            .filter_map(|(audio, words)| {
                let words = words.filter(|words| !words.is_empty())?;
                Some(if post.videos.len() == 1 {
                    format!("Transcript:\n{words}")
                } else {
                    format!("Transcript of video {}:\n{words}", audio.number)
                })
            })
            .collect::<Vec<_>>();
        Ok(Heard {
            missing: if lost {
                Some(Missing::Transcript(NoTranscript::NoAudio))
            } else if had.is_empty() {
                Some(Missing::Transcript(NoTranscript::NoSound))
            } else if said.is_empty() {
                Some(Missing::Speech)
            } else {
                None
            },
            speech: (!said.is_empty()).then(|| said.join("\n\n")),
            transcribed,
            failed,
        })
    }

    fn download(
        &self,
        video: &Video,
        file: &str,
        most: u64,
        link: &Link,
        hosts: &mut Vec<Host>,
    ) -> Result<Download, Failure> {
        if most == 0 {
            return Ok(Download::Nothing(None));
        }
        let mut answer = video.answer.clone();
        if let Some(answer) = answer.as_object_mut() {
            answer.remove("original_url");
            answer.insert("webpage_url".to_owned(), link.address().into());
        }
        let most_bytes = most.to_string();
        let place = video.place.to_string();
        let stage = Stage {
            input: answer.to_string().into_bytes(),
            ..yt_dlp::stage(
                &install::tools(self.platform),
                Reach::of(Kind::Reel),
                DOWNLOAD_LIMIT,
                [
                    "--load-info-json",
                    "-",
                    "-f",
                    "ba/b[acodec!=?none]",
                    "--abort-on-error",
                    "--playlist-items",
                    &place,
                    "--max-filesize",
                    &most_bytes,
                    "--fixup",
                    "never",
                    "-o",
                    file,
                ],
            )
        };
        let ran = self.ask(&stage, hosts)?;
        if let Err(why) = ran.ended_well(&stage, link.host(), YT_DLP.name) {
            let why = turned_away(&ran, link.host()).unwrap_or(why);
            return Ok(Download::Nothing(Some(why)));
        }
        Ok(match work::length(&self.work, Path::new(file)) {
            Ok(bytes) if bytes <= most => Download::Done(bytes),
            _ => Download::Nothing(None),
        })
    }

    fn ask(&self, stage: &Stage, hosts: &mut Vec<Host>) -> Result<Ran, Failure> {
        let ran = self.spacing.asked(|| self.runner.run(stage, &self.work))?;
        for host in &ran.traffic.hosts {
            if !hosts.contains(host) {
                hosts.push(host.clone());
            }
        }
        Ok(ran)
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
        let capability = self.capability();
        let missing_tool = capability.missing.first().map(|tool| Failure::MissingTool {
            kind: Kind::Reel,
            tool: *tool,
        });
        if let (Extent::None, Some(why)) = (capability.extent, &missing_tool) {
            return Err(why.clone());
        }
        let mut hosts = Vec::new();
        let link = &if *link.place() == Place::ReelShare {
            self.reel_shared(link, &mut hosts)?
        } else {
            link.clone()
        };
        let post = self.post(link, &mut hosts)?;
        let heard = if post.videos.is_empty() && link.address().starts_with(A_POST) {
            Heard::default()
        } else if !post
            .videos
            .iter()
            .any(|video| may_hold_sound(&video.answer))
        {
            Heard::nothing(NoTranscript::NoSound)
        } else if capability.extent == Extent::Whole {
            self.heard(&post, link, &mut hosts)?
        } else {
            Heard {
                failed: missing_tool,
                ..Heard::nothing(NoTranscript::NoSpeechTool)
            }
        };
        let text = [Some(post.caption.as_str()), heard.speech.as_deref()]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
            .join("\n\n");
        let text =
            Text::read(&text).ok_or_else(|| heard.failed.unwrap_or(Failure::NothingReadable))?;
        let pins = if heard.transcribed {
            PINS.as_slice()
        } else {
            &[YT_DLP]
        };
        Ok(Fetched {
            link: link.clone(),
            kind: Kind::Reel,
            title: post.title,
            author: post.author,
            published: post.published,
            text,
            source: if heard.speech.is_some() {
                "yt-dlp audio"
            } else {
                "yt-dlp caption"
            },
            missing: heard.missing.into_iter().collect(),
            hosts,
            tools: pins
                .iter()
                .filter_map(|pin| Some((pin.name, Line::read(pin.version)?)))
                .collect(),
        })
    }
}

#[derive(Default)]
struct Heard {
    speech: Option<String>,
    missing: Option<Missing>,
    transcribed: bool,
    failed: Option<Failure>,
}

impl Heard {
    fn nothing(why: NoTranscript) -> Self {
        Self {
            missing: Some(Missing::Transcript(why)),
            ..Self::default()
        }
    }
}

enum Download {
    Done(u64),
    Nothing(Option<Failure>),
}

#[derive(Default)]
struct Audios {
    had: Vec<Audio>,
    lost: bool,
    failed: Option<Failure>,
}

impl Audios {
    fn lose(&mut self, why: Option<Failure>) -> bool {
        self.lost = true;
        let turned_away = matches!(
            why,
            Some(Failure::RateLimit { .. } | Failure::LoginWall { .. })
        );
        if turned_away || self.failed.is_none() {
            self.failed = why;
        }
        turned_away
    }
}

struct Audio {
    number: usize,
    file: String,
}

struct Post {
    title: Option<Line>,
    author: Option<Line>,
    published: Option<Line>,
    caption: String,
    videos: Vec<Video>,
}

struct Video {
    place: usize,
    answer: Value,
}

impl Post {
    fn read(answer: &[u8]) -> Option<Self> {
        let answer: Value = serde_json::from_slice(answer).ok()?;
        answer.as_object()?;
        let said = |name: &str| answer.get(name).and_then(Value::as_str);
        Some(Self {
            title: said("title").and_then(Line::read),
            author: said("channel")
                .or_else(|| said("uploader"))
                .and_then(Line::read),
            published: answer
                .get("timestamp")
                .and_then(Value::as_i64)
                .and_then(|seconds| Timestamp::from_second(seconds).ok())
                .and_then(|at| Line::read(&at.strftime("%Y-%m-%d").to_string())),
            caption: said("description").unwrap_or_default().to_owned(),
            videos: videos(answer),
        })
    }
}

fn is_login_wall(link: &Link) -> bool {
    let site = link.address().strip_prefix("https://");
    let site = site.map(|site| site.strip_prefix("www.").unwrap_or(site));
    let Some(path) = site.and_then(|site| site.strip_prefix("instagram.com")) else {
        return false;
    };
    path.split('?').next() == Some(HOME) || path.starts_with(LOGIN_PAGE)
}

fn turned_away(ran: &Ran, host: &Host) -> Option<Failure> {
    let errors = Errors::of(ran);
    let host = host.clone();
    if errors.say(&RATE_LIMIT) {
        Some(Failure::RateLimit { host })
    } else if errors.say(&LOGIN_WALL) {
        Some(Failure::LoginWall { host })
    } else {
        None
    }
}

fn nothing_there(ran: &Ran, host: &Host) -> Option<Failure> {
    let status = Errors::of(ran).status()?;
    matches!(status, 404 | 410).then(|| Failure::NothingThere {
        host: host.clone(),
        status,
    })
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

fn formats(video: &Value) -> &[Value] {
    video
        .get("formats")
        .and_then(Value::as_array)
        .map_or(&[], Vec::as_slice)
}

fn has_length(entry: &Value) -> bool {
    let seconds = entry.get("duration").and_then(Value::as_f64);
    seconds.is_some_and(|seconds| seconds > 0.0)
}

fn may_hold_sound(video: &Value) -> bool {
    formats(video)
        .iter()
        .any(|format| format.get("acodec").and_then(Value::as_str) != Some("none"))
}
