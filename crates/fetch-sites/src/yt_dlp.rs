use std::path::Path;
use std::time::Duration;

use crate::hosts::Reach;
use crate::inside::PROXY;
use crate::pins::YT_DLP;
use crate::stage::{Ran, ReadOnly, Stage};

const PROGRAM: &str = "/tools/yt-dlp";
const ERROR: &str = "error:";
const STATUS: &str = "http error ";

#[must_use]
pub fn stage<'a>(
    tools: &Path,
    reach: Reach,
    limit: Duration,
    args: impl IntoIterator<Item = &'a str>,
) -> Stage {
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
        args: common.into_iter().chain(args).map(Into::into).collect(),
        read_only: vec![ReadOnly {
            from: YT_DLP.installed(tools).path,
            to: PROGRAM.into(),
        }],
        network: Some(reach),
        ..Stage::new(PROGRAM, limit)
    }
}

#[derive(Debug)]
pub struct Errors(Vec<String>);

impl Errors {
    #[must_use]
    pub fn of(ran: &Ran) -> Self {
        Self(
            String::from_utf8_lossy(&ran.errors)
                .to_lowercase()
                .lines()
                .filter(|line| line.starts_with(ERROR))
                .map(str::to_owned)
                .collect(),
        )
    }

    #[must_use]
    pub fn say(&self, words: &[&str]) -> bool {
        self.0
            .iter()
            .any(|line| words.iter().any(|word| line.contains(word)))
    }

    #[must_use]
    pub fn status(&self) -> Option<u16> {
        self.0.iter().find_map(|line| {
            let (_, after) = line.split_once(STATUS)?;
            after.get(..3)?.parse().ok()
        })
    }
}
