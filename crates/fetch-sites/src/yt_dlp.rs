use std::iter;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{Value, json};
use team_clock::Timestamp;
use team_fetch::failure::Failure;
use team_fetch::link::{Host, Kind, Link};
use team_fetch::text::Line;

use crate::capability::NODE_INSIDE;
use crate::hosts::Reach;
use crate::inside::PROXY;
use crate::pins::YT_DLP;
use crate::stage::{Ending, Ran, ReadOnly, Runs, Stage};
use crate::versions::Version;
use crate::work;

pub(crate) const PROGRAM: &str = "/tools/yt-dlp";
pub(crate) const FLAGS: [&str; 11] = [
    "--ignore-config",
    "--no-plugin-dirs",
    "--no-remote-components",
    "--no-cache-dir",
    "--no-playlist",
    "--proxy",
    PROXY,
    "--socket-timeout",
    "20",
    "--retries",
    "2",
];
pub(crate) const METADATA_LIMIT: Duration = Duration::from_secs(120);
const DOWNLOAD_LIMIT: Duration = Duration::from_secs(300);
const MOST_CAPTION_BYTES: u64 = 20 * 1024 * 1024;
const CHOSEN: &str = "chosen";
const ERROR: &str = "error:";
const STATUS: &str = "http error ";
const RATE_LIMIT: [&str; 6] = [
    "rate-limit",
    "http error 429",
    "too many requests",
    "wait a few minutes",
    "not a bot",
    "captcha challenge",
];
const LOGIN_WALL: [&str; 10] = [
    "--cookies",
    "registered users",
    "redirected to the login page",
    "http error 401",
    "http error 407",
    "private video",
    "video is private",
    "members-only",
    "join this channel",
    "confirm your age",
];
const ELSEWHERE: [&str; 1] = ["in your country"];
const GONE: [&str; 6] = [
    "video unavailable",
    "video is unavailable",
    "has been removed",
    "no longer available",
    "available anymore",
    "has been terminated",
];

pub(crate) struct YtDlp<'a> {
    program: PathBuf,
    node: Option<ReadOnly>,
    reach: Reach,
    pub(crate) runs: Runs<'a>,
}

pub(crate) enum Download {
    Done(u64),
    Nothing(Option<Failure>),
}

pub(crate) struct Video {
    pub(crate) place: usize,
    pub(crate) answer: Value,
}

impl<'a> YtDlp<'a> {
    pub(crate) fn new(version: &Version, kind: Kind, runs: Runs<'a>) -> Self {
        Self {
            program: version.path.clone(),
            node: None,
            reach: Reach::of(kind),
            runs,
        }
    }

    pub(crate) fn with_node(self, node: ReadOnly) -> Self {
        Self {
            node: Some(node),
            ..self
        }
    }

    pub(crate) fn answer(&mut self, link: &Link, flags: &[&str]) -> Result<Value, Failure> {
        let args = [&["-J"], flags, &["--", link.address()]].concat();
        let stage = self.stage(METADATA_LIMIT, &args);
        let ran = self.runs.run(&stage)?;
        if let Err(why) = ran.ended_well(&stage, link.host(), YT_DLP.name) {
            return Err(turned_away(&ran, link.host())
                .or_else(|| nothing_there(&ran, link.host()))
                .unwrap_or(why));
        }
        serde_json::from_slice(&ran.output)
            .ok()
            .filter(Value::is_object)
            .ok_or_else(|| Failure::NoUsableAnswer {
                host: link.host().clone(),
                tool: YT_DLP.name,
                code: 0,
            })
    }

    pub(crate) fn download(
        &mut self,
        video: &Video,
        choice: &[&str],
        file: &str,
        most: u64,
        link: &Link,
    ) -> Result<Download, Failure> {
        if most == 0 {
            return Ok(Download::Nothing(None));
        }
        let mut answer = video.answer.clone();
        if let Some(answer) = answer.as_object_mut() {
            answer.remove("original_url");
            answer.insert("webpage_url".to_owned(), link.address().into());
        }
        let place = video.place.to_string();
        let most_bytes = most.to_string();
        let args = [
            &["--load-info-json", "-"],
            choice,
            &[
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
        ]
        .concat();
        let stage = Stage {
            input: answer.to_string().into_bytes(),
            ..self.stage(DOWNLOAD_LIMIT, &args)
        };
        let ran = self.runs.run(&stage)?;
        if let Err(why) = ran.ended_well(&stage, link.host(), YT_DLP.name) {
            let why = turned_away(&ran, link.host()).unwrap_or(why);
            return Ok(Download::Nothing(Some(why)));
        }
        Ok(match work::length(self.runs.work, Path::new(file)) {
            Ok(bytes) if bytes <= most => Download::Done(bytes),
            _ => Download::Nothing(None),
        })
    }

    pub(crate) fn captions(
        &mut self,
        answer: &Value,
        track: &Value,
    ) -> Result<Option<Vec<u8>>, Failure> {
        let mut answer = answer.clone();
        if let Some(answer) = answer.as_object_mut() {
            for name in [
                "automatic_captions",
                "requested_subtitles",
                "original_url",
                "webpage_url",
            ] {
                answer.remove(name);
            }
            answer.insert("subtitles".to_owned(), json!({ CHOSEN: [track] }));
        }
        let args = [
            "--load-info-json",
            "-",
            "--skip-download",
            "--write-subs",
            "--sub-langs",
            CHOSEN,
            "--sub-format",
            "json3",
            "--abort-on-error",
            "-o",
            "captions",
        ];
        let stage = Stage {
            input: answer.to_string().into_bytes(),
            ..self.stage(METADATA_LIMIT, &args)
        };
        if self.runs.run(&stage)?.ending != Ending::Exited(0) {
            return Ok(None);
        }
        let file = Path::new("captions.chosen.json3");
        Ok(work::read(self.runs.work, file, MOST_CAPTION_BYTES).ok())
    }

    fn stage(&self, limit: Duration, args: &[&str]) -> Stage {
        let runtime = format!("node:{NODE_INSIDE}");
        let runtime: &[&str] = match self.node {
            Some(_) => &["--js-runtimes", &runtime],
            None => &[],
        };
        let program = ReadOnly {
            from: self.program.clone(),
            to: PROGRAM.into(),
        };
        Stage {
            args: [&FLAGS, runtime, args]
                .concat()
                .into_iter()
                .map(Into::into)
                .collect(),
            read_only: iter::once(program).chain(self.node.clone()).collect(),
            network: Some(self.reach),
            ..Stage::new(PROGRAM, limit)
        }
    }
}

pub(crate) struct Head {
    pub(crate) title: Option<Line>,
    pub(crate) author: Option<Line>,
    pub(crate) published: Option<Line>,
    pub(crate) description: String,
}

impl Head {
    pub(crate) fn of(answer: &Value) -> Self {
        let said = |name: &str| answer.get(name).and_then(Value::as_str);
        Self {
            title: said("title").and_then(Line::read),
            author: said("channel")
                .or_else(|| said("uploader"))
                .and_then(Line::read),
            published: date(answer).as_deref().and_then(Line::read),
            description: said("description").unwrap_or_default().to_owned(),
        }
    }
}

fn date(answer: &Value) -> Option<String> {
    let timestamp = answer.get("timestamp").and_then(Value::as_i64);
    if let Some(at) = timestamp.and_then(|seconds| Timestamp::from_second(seconds).ok()) {
        return Some(at.strftime("%Y-%m-%d").to_string());
    }
    let day = answer.get("upload_date")?.as_str()?;
    let (year, month_and_day) = day.split_at_checked(4)?;
    let (month, day_of_month) = month_and_day.split_at_checked(2)?;
    let digits = day.len() == 8 && day.bytes().all(|byte| byte.is_ascii_digit());
    digits.then(|| format!("{year}-{month}-{day_of_month}"))
}

pub(crate) fn formats(video: &Value) -> &[Value] {
    video
        .get("formats")
        .and_then(Value::as_array)
        .map_or(&[], Vec::as_slice)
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
    let errors = Errors::of(ran);
    let said = errors.status().filter(|status| matches!(status, 404 | 410));
    let gone = errors.say(&GONE) && !errors.say(&ELSEWHERE);
    Some(Failure::NothingThere {
        host: host.clone(),
        status: said.or(gone.then_some(404))?,
    })
}

struct Errors(Vec<String>);

impl Errors {
    fn of(ran: &Ran) -> Self {
        Self(
            String::from_utf8_lossy(&ran.errors)
                .to_lowercase()
                .lines()
                .filter(|line| line.starts_with(ERROR))
                .map(str::to_owned)
                .collect(),
        )
    }

    fn say(&self, words: &[&str]) -> bool {
        self.0
            .iter()
            .any(|line| words.iter().any(|word| line.contains(word)))
    }

    fn status(&self) -> Option<u16> {
        self.0.iter().find_map(|line| {
            let (_, after) = line.split_once(STATUS)?;
            after.get(..3)?.parse().ok()
        })
    }
}
