use std::fs;
use std::path::{Path, PathBuf};
use std::thread;
use std::time::Duration;

use team_fetch::failure::Failure;
use team_platform::Platform;

use crate::install;
use crate::pins::{SPEECH_MODEL, VOICE_MODEL, WHISPER};
use crate::stage::{Ending, ReadOnly, Runner, Stage, not_started};
use crate::work;

const LOCK: &str = "speech.lock";
const MOST_SECONDS: u64 = 60 * 60;
const BYTES_A_SECOND: u64 = 32_000;
const HEADER_BYTES: u64 = 44;
const MOST_THREADS: usize = 8;
const PROBE_LIMIT: Duration = Duration::from_secs(60);
const CONVERT_LIMIT: Duration = Duration::from_secs(120);
const SPEECH_LIMIT: Duration = Duration::from_secs(120);
const WHISPER_PLACE: &str = "/tools/whisper";
const SPEECH_MODEL_PLACE: &str = "/tools/speech-model";
const VOICE_MODEL_PLACE: &str = "/tools/voice-model";

pub struct Speech<'a> {
    platform: &'a dyn Platform,
    runner: &'a dyn Runner,
    work: &'a Path,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Sound {
    Present,
    Absent,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Said {
    TooLong,
    Each(Vec<Option<String>>),
}

impl<'a> Speech<'a> {
    #[must_use]
    pub fn new(platform: &'a dyn Platform, runner: &'a dyn Runner, work: &'a Path) -> Self {
        Self {
            platform,
            runner,
            work,
        }
    }

    pub fn sound(&self, file: &str) -> Result<Sound, Failure> {
        let stage = stage(
            "/usr/bin/ffprobe",
            PROBE_LIMIT,
            &[
                "-v",
                "error",
                "-protocol_whitelist",
                "file",
                "-select_streams",
                "a",
                "-show_entries",
                "stream=codec_type",
                "-of",
                "csv=p=0",
                file,
            ],
        );
        Ok(match self.output(&stage)? {
            None => Sound::Unknown,
            Some(streams) if streams.trim().is_empty() => Sound::Absent,
            Some(_) => Sound::Present,
        })
    }

    pub fn of(&self, files: &[String]) -> Result<Said, Failure> {
        if files.is_empty() {
            return Ok(Said::Each(Vec::new()));
        }
        let state = self.platform.state_dir().join("fetch");
        fs::create_dir_all(&state).map_err(not_started)?;
        let _held = self
            .platform
            .lock_exclusive(&state.join(LOCK), None)
            .map_err(not_started)?;
        let mut left = MOST_SECONDS * BYTES_A_SECOND;
        let mut sounds = Vec::new();
        for file in files {
            let sound = self.converted(file, left)?;
            if let Some((_, bytes)) = &sound {
                let Some(rest) = left.checked_sub(*bytes) else {
                    return Ok(Said::TooLong);
                };
                left = rest;
            }
            sounds.push(sound);
        }
        sounds
            .into_iter()
            .map(|sound| match sound {
                Some((sound, bytes)) => self.transcribed(&sound, bytes),
                None => Ok(None),
            })
            .collect::<Result<_, _>>()
            .map(Said::Each)
    }

    fn converted(&self, file: &str, most: u64) -> Result<Option<(String, u64)>, Failure> {
        let sound = format!("{file}.wav");
        let seconds = (most / BYTES_A_SECOND + 1).to_string();
        let stage = stage(
            "/usr/bin/ffmpeg",
            CONVERT_LIMIT,
            &[
                "-nostdin",
                "-v",
                "error",
                "-protocol_whitelist",
                "file",
                "-i",
                file,
                "-map",
                "0:a:0",
                "-t",
                &seconds,
                "-ac",
                "1",
                "-ar",
                "16000",
                "-c:a",
                "pcm_s16le",
                "-bitexact",
                "-f",
                "wav",
                "-y",
                &sound,
            ],
        );
        if self.output(&stage)?.is_none() {
            return Ok(None);
        }
        let length = work::length(self.work, Path::new(&sound));
        Ok(length
            .ok()
            .map(|bytes| (sound, bytes.saturating_sub(HEADER_BYTES))))
    }

    fn transcribed(&self, sound: &str, bytes: u64) -> Result<Option<String>, Failure> {
        let threads = thread::available_parallelism()
            .map_or(1, |threads| threads.get().min(MOST_THREADS))
            .to_string();
        let tools = install::tools(self.platform);
        let whisper = WHISPER.installed(&tools).path;
        let place = |from: PathBuf, to: &str| ReadOnly {
            from,
            to: to.into(),
        };
        let stage = Stage {
            read_only: vec![
                place(
                    whisper.parent().unwrap_or(&whisper).to_path_buf(),
                    WHISPER_PLACE,
                ),
                place(SPEECH_MODEL.installed(&tools).path, SPEECH_MODEL_PLACE),
                place(VOICE_MODEL.installed(&tools).path, VOICE_MODEL_PLACE),
            ],
            ..stage(
                &format!("{WHISPER_PLACE}/whisper-cli"),
                SPEECH_LIMIT + 2 * Duration::from_secs(bytes / BYTES_A_SECOND),
                &[
                    "-l",
                    "auto",
                    "-nt",
                    "-np",
                    "-sns",
                    "--vad",
                    "-vm",
                    VOICE_MODEL_PLACE,
                    "-m",
                    SPEECH_MODEL_PLACE,
                    "-t",
                    &threads,
                    "-f",
                    sound,
                ],
            )
        };
        Ok(self.output(&stage)?.map(|words| {
            let lines = words.lines().map(str::trim).collect::<Vec<_>>();
            lines.join("\n").trim().to_owned()
        }))
    }

    fn output(&self, stage: &Stage) -> Result<Option<String>, Failure> {
        let ran = self.runner.run(stage, self.work)?;
        Ok((ran.ending == Ending::Exited(0))
            .then(|| String::from_utf8_lossy(&ran.output).into_owned()))
    }
}

fn stage(program: &str, limit: Duration, args: &[&str]) -> Stage {
    Stage {
        args: args.iter().map(Into::into).collect(),
        ..Stage::new(program, limit)
    }
}
