use std::borrow::Cow;
use std::collections::BTreeMap;
use std::fmt;
use std::path::PathBuf;

use serde::ser::SerializeStruct;
use serde::{Serialize, Serializer};
use team_model::ids::Ts;

use crate::link::{Host, Kind, Link};
use crate::moment::Moment;
use crate::text::{Line, Text};

pub const VERSION: u32 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoTranscript {
    NoSound,
    NoAudio,
    NoSpeechTool,
    TooLong,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NotSeen {
    PastTheEnd,
    Unreadable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Missing {
    Transcript(NoTranscript),
    Speech,
    Body,
    Subscribers,
    Cut,
    Pictures(usize),
    Frame { at: Moment, why: NotSeen },
}

impl Missing {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Missing::Transcript(_) => "transcript",
            Missing::Speech => "speech",
            Missing::Body => "body",
            Missing::Subscribers => "subscribers",
            Missing::Cut => "cut",
            Missing::Pictures(_) => "pictures",
            Missing::Frame { .. } => "frame",
        }
    }

    #[must_use]
    pub fn sentence(self) -> Cow<'static, str> {
        Cow::Borrowed(match self {
            Missing::Transcript(NoTranscript::NoSound) => {
                "no transcript: the site gave no sound, so this is the caption alone"
            }
            Missing::Transcript(NoTranscript::NoAudio) => {
                "no whole transcript: some audio could not be had or written down"
            }
            Missing::Transcript(NoTranscript::NoSpeechTool) => {
                "no transcript: the speech tool is not installed"
            }
            Missing::Transcript(NoTranscript::TooLong) => {
                "no transcript: it is longer than 60 minutes"
            }
            Missing::Speech => "no speech was found in the audio",
            Missing::Body => "only the abstract could be had",
            Missing::Subscribers => "the site says the full text is for subscribers",
            Missing::Cut => "the text was cut at 400,000 characters",
            Missing::Pictures(1) => "the post's picture was not read",
            Missing::Pictures(count) => {
                return Cow::Owned(format!("the post's {count} pictures were not read"));
            }
            Missing::Frame { at, why } => {
                let why = match why {
                    NotSeen::PastTheEnd => "the video ends before it",
                    NotSeen::Unreadable => "it could not be read",
                };
                return Cow::Owned(format!("no frame at {at}: {why}"));
            }
        })
    }
}

impl fmt::Display for Missing {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.sentence())
    }
}

impl Serialize for Missing {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut missing = serializer.serialize_struct("Missing", 2)?;
        missing.serialize_field("name", self.name())?;
        missing.serialize_field("sentence", &self.sentence())?;
        missing.end()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum Shows {
    #[serde(rename = "at")]
    At(Moment),
}

impl fmt::Display for Shows {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Shows::At(at) => write!(formatter, "frame at {at}"),
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct Image {
    pub png: Vec<u8>,
    pub shows: Shows,
}

impl fmt::Debug for Image {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Image")
            .field("png", &self.png.len())
            .field("shows", &self.shows)
            .finish()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct KeptImage {
    pub file: PathBuf,
    #[serde(flatten)]
    pub shows: Shows,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fetched {
    pub link: Link,
    pub kind: Kind,
    pub title: Option<Line>,
    pub author: Option<Line>,
    pub published: Option<Line>,
    pub text: Text,
    pub source: &'static str,
    pub missing: Vec<Missing>,
    pub hosts: Vec<Host>,
    pub tools: BTreeMap<&'static str, Line>,
    pub images: Vec<Image>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct RecordId(String);

impl RecordId {
    #[must_use]
    pub fn new(at: &Ts, random: [u8; 3]) -> Self {
        let time = at.as_str().replace(['-', ':'], "");
        let [a, b, c] = random;
        Self(format!("{time}-{a:02x}{b:02x}{c:02x}"))
    }

    #[must_use]
    pub fn time_in(name: &str) -> Option<Ts> {
        let (time, random) = name.split_once('-')?;
        let hex = |byte: u8| matches!(byte, b'0'..=b'9' | b'a'..=b'f');
        if random.len() != 6 || !random.bytes().all(hex) {
            return None;
        }
        let part = |range: std::ops::Range<usize>| time.get(range);
        let at = Ts::new(format!(
            "{}-{}-{}T{}:{}:{}Z",
            part(0..4)?,
            part(4..6)?,
            part(6..8)?,
            part(9..11)?,
            part(11..13)?,
            part(13..15)?,
        ))
        .ok()?;
        (at.as_str().replace(['-', ':'], "") == time).then_some(at)
    }

    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for RecordId {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Run {
    pub id: RecordId,
    pub text_file: PathBuf,
    pub fetched_at: Ts,
    pub milliseconds: u64,
    pub images: Vec<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Record {
    pub version: u32,
    pub id: RecordId,
    pub link: String,
    pub address: String,
    pub kind: Kind,
    pub title: Option<Line>,
    pub author: Option<Line>,
    pub published: Option<Line>,
    pub text_file: PathBuf,
    pub characters: usize,
    pub source: &'static str,
    pub missing: Vec<Missing>,
    pub images: Vec<KeptImage>,
    pub hosts: Vec<Host>,
    pub tools: BTreeMap<&'static str, Line>,
    pub fetched_at: Ts,
    pub milliseconds: u64,
}

impl Record {
    #[must_use]
    pub fn new(run: Run, given: &Link, fetched: &Fetched) -> Self {
        let mut missing = fetched.missing.clone();
        if fetched.text.was_cut() && !missing.contains(&Missing::Cut) {
            missing.push(Missing::Cut);
        }
        Self {
            version: VERSION,
            id: run.id,
            link: given.given().to_owned(),
            address: fetched.link.address().to_owned(),
            kind: fetched.kind,
            title: fetched.title.clone(),
            author: fetched.author.clone(),
            published: fetched.published.clone(),
            text_file: run.text_file,
            characters: fetched.text.characters(),
            source: fetched.source,
            missing,
            images: run
                .images
                .into_iter()
                .zip(&fetched.images)
                .map(|(file, image)| KeptImage {
                    file,
                    shows: image.shows,
                })
                .collect(),
            hosts: fetched.hosts.clone(),
            tools: fetched.tools.clone(),
            fetched_at: run.fetched_at,
            milliseconds: run.milliseconds,
        }
    }
}
