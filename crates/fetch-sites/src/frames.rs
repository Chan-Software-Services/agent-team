use std::collections::BTreeMap;
use std::num::NonZeroUsize;

use team_fetch::failure::Failure;
use team_fetch::link::Link;
use team_fetch::moment::Look;
use team_fetch::record::{Image, Missing, NotSeen, Shows};
use team_fetch::text::{Line, Text};

use crate::pins::YT_DLP;
use crate::still::{Still, Stills};
use crate::versions::Version;
use crate::yt_dlp::{Download, Video, YtDlp};

pub(crate) const SOURCE: &str = "yt-dlp frames";
const FILE: &str = "video";
const MOST_BYTES: u64 = 250 * 1024 * 1024;
const CHOICE: [&str; 4] = ["-f", "bv*[filesize<?250M]", "-S", "res:1080"];

pub(crate) struct Looked {
    pub(crate) text: Text,
    pub(crate) missing: Vec<Missing>,
    pub(crate) images: Vec<Image>,
}

pub(crate) fn looked(
    videos: &[Video],
    asked: NonZeroUsize,
    look: &Look,
    link: &Link,
    yt_dlp: &mut YtDlp<'_>,
    stills: &Stills<'_>,
) -> Result<Looked, Failure> {
    let video = videos.get(asked.get() - 1).ok_or(Failure::NoSuchVideo {
        videos: videos.len(),
        asked: asked.get(),
    })?;
    match yt_dlp.download(video, &CHOICE, FILE, MOST_BYTES, link)? {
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
    let Look::At(moments) = look;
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
    let times = images
        .iter()
        .map(|image| {
            let Shows::At(at) = image.shows;
            at.to_string()
        })
        .collect::<Vec<_>>();
    let text =
        Text::read(&format!("Frames at:\n{}", times.join("\n"))).ok_or(Failure::NothingReadable)?;
    Ok(Looked {
        text,
        missing,
        images,
    })
}

pub(crate) fn tools(yt_dlp: &Version) -> BTreeMap<&'static str, Line> {
    Line::read(yt_dlp.name())
        .map(|version| (YT_DLP.name, version))
        .into_iter()
        .collect()
}
