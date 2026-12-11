use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_clock::Timestamp;
use team_fetch::failure::Failure;
use team_fetch::link::{Host, Kind, Link};
use team_fetch::text::Line;
use team_platform::Platform;

use crate::hosts::Reach;
use crate::inside::PROXY;
use crate::pins::YT_DLP;
use crate::stage::{Ran, ReadOnly, Runs, Stage};
use crate::{install, work};

const PROGRAM: &str = "/tools/yt-dlp";
const METADATA_LIMIT: Duration = Duration::from_secs(120);
const DOWNLOAD_LIMIT: Duration = Duration::from_secs(300);
const ERROR: &str = "error:";
const STATUS: &str = "http error ";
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

pub(crate) struct YtDlp<'a> {
    program: PathBuf,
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
    pub(crate) fn new(platform: &dyn Platform, kind: Kind, runs: Runs<'a>) -> Self {
        Self {
            program: YT_DLP.installed(&install::tools(platform)).path,
            reach: Reach::of(kind),
            runs,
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

    pub(crate) fn audio(
        &mut self,
        video: &Video,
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
        let args = [
            "--load-info-json",
            "-",
            "-f",
            "ba/b[acodec!=?none]",
            "--abort-on-error",
            "--playlist-items",
            &video.place.to_string(),
            "--max-filesize",
            &most.to_string(),
            "--fixup",
            "never",
            "-o",
            file,
        ];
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

    fn stage(&self, limit: Duration, args: &[&str]) -> Stage {
        let common = [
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
        Stage {
            args: common.iter().chain(args).map(Into::into).collect(),
            read_only: vec![ReadOnly {
                from: self.program.clone(),
                to: PROGRAM.into(),
            }],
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
            published: answer
                .get("timestamp")
                .and_then(Value::as_i64)
                .and_then(|seconds| Timestamp::from_second(seconds).ok())
                .and_then(|at| Line::read(&at.strftime("%Y-%m-%d").to_string())),
            description: said("description").unwrap_or_default().to_owned(),
        }
    }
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
    let status = Errors::of(ran).status()?;
    matches!(status, 404 | 410).then(|| Failure::NothingThere {
        host: host.clone(),
        status,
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
