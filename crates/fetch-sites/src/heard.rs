use std::collections::BTreeMap;

use serde_json::Value;
use team_fetch::failure::Failure;
use team_fetch::link::Link;
use team_fetch::record::{Missing, NoTranscript};
use team_fetch::text::Line;

use crate::pins::{PINS, YT_DLP};
use crate::speech::{Said, Sound, Speech};
use crate::versions::Version;
use crate::yt_dlp::{Download, Video, YtDlp, formats};

const MOST_AUDIO_BYTES: u64 = 100 * 1024 * 1024;
const AUDIO: [&str; 2] = ["-f", "ba/b[acodec!=?none]"];

#[derive(Default)]
pub(crate) struct Heard {
    pub(crate) speech: Option<String>,
    pub(crate) missing: Option<Missing>,
    pub(crate) failed: Option<Failure>,
    transcribed: bool,
}

impl Heard {
    pub(crate) fn nothing(why: NoTranscript) -> Self {
        Self {
            missing: Some(Missing::Transcript(why)),
            ..Self::default()
        }
    }

    pub(crate) fn of(
        videos: &[Video],
        link: &Link,
        yt_dlp: &mut YtDlp<'_>,
        speech: &Speech<'_>,
        lacking: Option<Failure>,
    ) -> Result<Self, Failure> {
        if !videos.iter().any(may_hold_sound) {
            return Ok(Self::nothing(NoTranscript::NoSound));
        }
        if lacking.is_some() {
            return Ok(Self {
                failed: lacking,
                ..Self::nothing(NoTranscript::NoSpeechTool)
            });
        }
        let Audios { had, lost, failed } = Audios::of(videos, link, yt_dlp, speech)?;
        let files = had.iter().map(|audio| audio.file.clone());
        let each = match speech.of(&files.collect::<Vec<_>>())? {
            Said::TooLong => return Ok(Self::nothing(NoTranscript::TooLong)),
            Said::Each(each) => each,
        };
        let lost = lost || each.iter().any(Option::is_none);
        let transcribed = each.iter().any(Option::is_some);
        let said = had
            .iter()
            .zip(each)
            .filter_map(|(audio, words)| {
                let words = words.filter(|words| !words.is_empty())?;
                Some(if videos.len() == 1 {
                    format!("Transcript:\n{words}")
                } else {
                    format!("Transcript of video {}:\n{words}", audio.number)
                })
            })
            .collect::<Vec<_>>();
        Ok(Self {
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

    pub(crate) fn tools(&self, yt_dlp: &Version) -> BTreeMap<&'static str, Line> {
        let pins = if self.transcribed {
            PINS.as_slice()
        } else {
            &[YT_DLP]
        };
        pins.iter()
            .filter_map(|pin| {
                let version = if pin.name == YT_DLP.name {
                    yt_dlp.name()
                } else {
                    pin.version
                };
                Some((pin.name, Line::read(version)?))
            })
            .collect()
    }
}

#[derive(Default)]
struct Audios {
    had: Vec<Audio>,
    lost: bool,
    failed: Option<Failure>,
}

impl Audios {
    fn of(
        videos: &[Video],
        link: &Link,
        yt_dlp: &mut YtDlp<'_>,
        speech: &Speech<'_>,
    ) -> Result<Self, Failure> {
        let mut audios = Self::default();
        let mut bytes_left = MOST_AUDIO_BYTES;
        for (number, video) in (1..).zip(videos) {
            if !may_hold_sound(video) {
                continue;
            }
            let file = format!("audio-{number}");
            match yt_dlp.download(video, &AUDIO, &file, bytes_left, link)? {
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

fn may_hold_sound(video: &Video) -> bool {
    formats(&video.answer)
        .iter()
        .any(|format| format.get("acodec").and_then(Value::as_str) != Some("none"))
}
