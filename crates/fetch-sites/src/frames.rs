use std::collections::BTreeMap;
use std::num::NonZeroUsize;
use std::path::Path;

use team_fetch::failure::Failure;
use team_fetch::link::Link;
use team_fetch::moment::{Look, Moment, Moments};
use team_fetch::record::{Image, Missing, NotSeen, Shows};
use team_fetch::text::{Line, Text};

use crate::changes;
use crate::pins::YT_DLP;
use crate::stage::Runner;
use crate::still::{Still, Stills};
use crate::versions::Version;
use crate::yt_dlp::{Download, Video, YtDlp};

pub(crate) const SOURCE: &str = "yt-dlp frames";
const FILE: &str = "video";
const MOST_BYTES: u64 = 250 * 1024 * 1024;
const FORMAT: &str = "bv*[filesize<?250M]";
const FOR_FRAMES: &str = "res:1080";
const FOR_CHANGES: &str = "res:360";

pub(crate) struct Looked {
    pub(crate) text: Text,
    pub(crate) source: &'static str,
    pub(crate) missing: Vec<Missing>,
    pub(crate) images: Vec<Image>,
}

pub(crate) struct Looking<'a, 'r> {
    pub(crate) link: &'a Link,
    pub(crate) yt_dlp: &'a mut YtDlp<'r>,
    pub(crate) runner: &'a dyn Runner,
    pub(crate) work: &'a Path,
}

pub(crate) fn looked(
    looking: Looking<'_, '_>,
    videos: &[Video],
    asked: NonZeroUsize,
    look: &Look,
) -> Result<Looked, Failure> {
    let Looking {
        link,
        yt_dlp,
        runner,
        work,
    } = looking;
    let video = videos.get(asked.get() - 1).ok_or(Failure::NoSuchVideo {
        videos: videos.len(),
        asked: asked.get(),
    })?;
    let resolution = match look {
        Look::At(_) => FOR_FRAMES,
        Look::Changes => FOR_CHANGES,
    };
    let choice = ["-f", FORMAT, "-S", resolution];
    match yt_dlp.download(video, &choice, FILE, MOST_BYTES, link)? {
        Download::Done(_) => {}
        Download::Nothing(Some(why)) => return Err(why),
        Download::Nothing(None) => {
            return Err(Failure::NoUsableAnswer {
                host: link.host().clone(),
                tool: YT_DLP.name,
                code: 0,
            });
        }
    }
    match look {
        Look::At(moments) => frames(moments, &Stills::new(runner, work)),
        Look::Changes => {
            let changes = changes::of(runner, work, FILE)?;
            Ok(Looked {
                text: listed(changes::HEADING, changes)?,
                source: changes::SOURCE,
                missing: Vec::new(),
                images: Vec::new(),
            })
        }
    }
}

fn frames(moments: &Moments, stills: &Stills<'_>) -> Result<Looked, Failure> {
    let mut images = Vec::new();
    let mut missing = Vec::new();
    for at in moments.iter() {
        match stills.at(FILE, at)? {
            Still::Png(png) => images.push(Image {
                png,
                shows: Shows::At(at),
            }),
            Still::Not(why) => missing.push(Missing::Frame { at, why }),
        }
    }
    if images.is_empty() {
        let past_the_end = |part: &Missing| {
            matches!(
                part,
                Missing::Frame {
                    why: NotSeen::PastTheEnd,
                    ..
                }
            )
        };
        return Err(if missing.iter().all(past_the_end) {
            Failure::PastTheEnd
        } else {
            Failure::NoFrame
        });
    }
    let times = images.iter().filter_map(|image| match image.shows {
        Shows::At(at) => Some(at),
        Shows::Picture { .. } => None,
    });
    Ok(Looked {
        text: listed("Frames at:", times)?,
        source: SOURCE,
        missing,
        images,
    })
}

fn listed(heading: &str, times: impl IntoIterator<Item = Moment>) -> Result<Text, Failure> {
    let lines = [heading.to_owned()]
        .into_iter()
        .chain(times.into_iter().map(|at| at.to_string()))
        .collect::<Vec<_>>();
    Text::read(&lines.join("\n")).ok_or(Failure::NothingReadable)
}

pub(crate) fn tools(yt_dlp: &Version) -> BTreeMap<&'static str, Line> {
    Line::read(yt_dlp.name())
        .map(|version| (YT_DLP.name, version))
        .into_iter()
        .collect()
}
