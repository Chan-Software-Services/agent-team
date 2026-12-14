use std::num::NonZeroUsize;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_clock::Clock;
use team_fetch::failure::Failure;
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Kind, Link};
use team_fetch::moment::{Look, Moment};
use team_fetch::record::{Fetched, NoTranscript};
use team_fetch::text::{Line, Text};
use team_platform::Platform;

use crate::capability::Capabilities;
use crate::captions::{self, Track};
use crate::frames::{self, Looked, Looking};
use crate::heard::Heard;
use crate::pins::YT_DLP;
use crate::speech::{MOST_SECONDS, Speech};
use crate::stage::{Runner, Runs};
use crate::update::{self, Current};
use crate::versions::Version;
use crate::yt_dlp::{self, Head, YtDlp};

pub struct Video<'a> {
    platform: &'a dyn Platform,
    runner: &'a dyn Runner,
    clock: &'a dyn Clock,
    capabilities: Capabilities<'a>,
    work: PathBuf,
}

impl<'a> Video<'a> {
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

impl Fetcher for Video<'_> {
    fn kind(&self) -> Kind {
        Kind::Video
    }

    fn capability(&self) -> Capability {
        self.capabilities.of(Kind::Video)
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        let lacking = |capabilities: &Capabilities<'_>| capabilities.suffice_for(Kind::Video);
        let Answered {
            version,
            lacking,
            mut yt_dlp,
            answer,
        } = self.answered(link, lacking)?;
        let head = Head::of(&answer);
        let chapters = chapters(&answer);
        let captions = captioned(&answer, &mut yt_dlp)?;
        let heard = if captions.is_some() {
            Heard::default()
        } else if is_too_long(&answer) {
            Heard::nothing(NoTranscript::TooLong)
        } else {
            let speech = Speech::new(self.platform, self.runner, &self.work);
            let videos = [yt_dlp::Video { place: 1, answer }];
            Heard::of(&videos, link, &mut yt_dlp, &speech, lacking)?
        };
        let tools = heard.tools(&version);
        let (transcript, source) = match (captions, heard.speech) {
            (Some((words, source)), _) => (Some(format!("Transcript:\n{words}")), source),
            (None, Some(speech)) => (Some(speech), "yt-dlp audio"),
            (None, None) => (None, "yt-dlp description"),
        };
        let title = head.title.as_ref().map(Line::to_string);
        let text = [title, Some(head.description), chapters, transcript]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
            .join("\n\n");
        let text =
            Text::read(&text).ok_or_else(|| heard.failed.unwrap_or(Failure::NothingReadable))?;
        Ok(Fetched {
            link: link.clone(),
            kind: Kind::Video,
            title: head.title,
            author: head.author,
            published: head.published,
            text,
            source,
            missing: heard.missing.into_iter().collect(),
            hosts: yt_dlp.runs.hosts,
            tools,
            images: Vec::new(),
        })
    }

    fn look(&self, link: &Link, video: NonZeroUsize, look: &Look) -> Result<Fetched, Failure> {
        let lacking = |capabilities: &Capabilities<'_>| capabilities.suffice_to_look(Kind::Video);
        let Answered {
            version,
            mut yt_dlp,
            answer,
            ..
        } = self.answered(link, lacking)?;
        let head = Head::of(&answer);
        let videos = [yt_dlp::Video { place: 1, answer }];
        let looking = Looking {
            link,
            yt_dlp: &mut yt_dlp,
            runner: self.runner,
            work: &self.work,
        };
        let Looked {
            text,
            source,
            missing,
            images,
        } = frames::looked(looking, &videos, video, look)?;
        Ok(Fetched {
            link: link.clone(),
            kind: Kind::Video,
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
    }
}

struct Answered<'r> {
    version: Version,
    lacking: Option<Failure>,
    yt_dlp: YtDlp<'r>,
    answer: Value,
}

impl Video<'_> {
    fn answered(
        &self,
        link: &Link,
        needs: impl FnOnce(&Capabilities<'_>) -> Result<Option<Failure>, Failure>,
    ) -> Result<Answered<'_>, Failure> {
        if link.kind() != Kind::Video {
            return Err(Failure::KindNotRead(link.kind()));
        }
        self.runner.ready()?;
        let lacking = needs(&self.capabilities)?;
        let Current { version, asked } = update::current(
            self.platform,
            self.runner,
            self.clock,
            &self.capabilities,
            Kind::Video,
        )?;
        let runs = Runs::new(self.runner, &self.work).having_asked(asked);
        let mut yt_dlp =
            YtDlp::new(&version, Kind::Video, runs).with_node(self.capabilities.node());
        let answer = yt_dlp.answer(link, &[])?;
        if has_not_ended(&answer) {
            return Err(Failure::NoUsableAnswer {
                host: link.host().clone(),
                tool: YT_DLP.name,
                code: 0,
            });
        }
        Ok(Answered {
            version,
            lacking,
            yt_dlp,
            answer,
        })
    }
}

fn captioned(
    answer: &Value,
    yt_dlp: &mut YtDlp<'_>,
) -> Result<Option<(String, &'static str)>, Failure> {
    let Some(track) = Track::of(answer) else {
        return Ok(None);
    };
    let captions = yt_dlp.captions(answer, track.entry)?;
    let words = captions.and_then(|captions| captions::read(&captions));
    Ok(words.map(|words| (words, track.source)))
}

fn has_not_ended(answer: &Value) -> bool {
    let status = answer.get("live_status").and_then(Value::as_str);
    matches!(status, Some("is_live" | "is_upcoming"))
}

fn is_too_long(answer: &Value) -> bool {
    let seconds = answer.get("duration").and_then(Value::as_f64);
    seconds.is_some_and(|seconds| seconds > Duration::from_secs(MOST_SECONDS).as_secs_f64())
}

fn chapters(answer: &Value) -> Option<String> {
    let chapters = answer.get("chapters")?.as_array()?;
    let lines = chapters.iter().filter_map(|chapter| {
        let title = Line::read(chapter.get("title")?.as_str()?)?;
        let start = chapter.get("start_time")?.as_f64()?;
        let start = Moment::down_from(Duration::try_from_secs_f64(start).ok()?);
        Some(format!("{start} {title}"))
    });
    let lines = lines.collect::<Vec<_>>();
    (!lines.is_empty()).then(|| format!("Chapters:\n{}", lines.join("\n")))
}
