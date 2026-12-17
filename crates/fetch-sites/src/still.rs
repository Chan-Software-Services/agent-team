use std::path::Path;
use std::time::Duration;

use png::{BitDepth, ColorType, Encoder};
use team_fetch::failure::Failure;
use team_fetch::moment::Moment;
use team_fetch::record::NotSeen;

use crate::stage::{Ending, Runner, Stage};

pub(crate) const PROGRAM: &str = "/usr/bin/ffmpeg";
const LIMIT: Duration = Duration::from_secs(60);
const SHRUNK: &str = "scale=w='min(iw,1920)':h='min(ih,1920)':force_original_aspect_ratio=decrease";
const MOST_SIDE: u32 = 1920;
const SIDE_DIGITS: usize = 4;
const HEADER: &[u8] = b"P6\n";
const DEPTH: &[u8] = b"255\n";

pub(crate) enum Still {
    Png(Vec<u8>),
    Not(NotSeen),
}

pub(crate) struct Stills<'a> {
    runner: &'a dyn Runner,
    work: &'a Path,
}

impl<'a> Stills<'a> {
    pub(crate) fn new(runner: &'a dyn Runner, work: &'a Path) -> Self {
        Self { runner, work }
    }

    pub(crate) fn at(&self, file: &str, at: Moment) -> Result<Still, Failure> {
        let second = at.second().to_string();
        self.still(&["-ss", &second, "-i", file])
    }

    pub(crate) fn picture(&self, file: &str) -> Result<Option<Vec<u8>>, Failure> {
        Ok(match self.still(&["-i", file])? {
            Still::Png(png) => Some(png),
            Still::Not(_) => None,
        })
    }

    fn still(&self, input: &[&str]) -> Result<Still, Failure> {
        let before = ["-nostdin", "-v", "error", "-protocol_whitelist", "file"];
        let after = [
            "-map",
            "0:v:0",
            "-frames:v",
            "1",
            "-vf",
            SHRUNK,
            "-pix_fmt",
            "rgb24",
            "-c:v",
            "ppm",
            "-f",
            "image2pipe",
            "-",
        ];
        let stage = Stage {
            args: [before.as_slice(), input, &after]
                .concat()
                .into_iter()
                .map(Into::into)
                .collect(),
            ..Stage::new(PROGRAM, LIMIT)
        };
        let ran = self.runner.run(&stage, self.work)?;
        Ok(match ran.ending {
            Ending::Exited(0) if ran.output.is_empty() => Still::Not(NotSeen::PastTheEnd),
            Ending::Exited(0) => {
                png_of(&ran.output).map_or(Still::Not(NotSeen::Unreadable), Still::Png)
            }
            Ending::Exited(_) | Ending::OverTime | Ending::OverBytes => {
                Still::Not(NotSeen::Unreadable)
            }
        })
    }
}

fn png_of(ppm: &[u8]) -> Option<Vec<u8>> {
    let (width, height, pixels) = pixels(ppm)?;
    let mut png = Vec::new();
    let mut encoder = Encoder::new(&mut png, width, height);
    encoder.set_color(ColorType::Rgb);
    encoder.set_depth(BitDepth::Eight);
    let mut writer = encoder.write_header().ok()?;
    writer.write_image_data(pixels).ok()?;
    writer.finish().ok()?;
    Some(png)
}

fn pixels(ppm: &[u8]) -> Option<(u32, u32, &[u8])> {
    let rest = ppm.strip_prefix(HEADER)?;
    let (width, rest) = side(rest, b' ')?;
    let (height, rest) = side(rest, b'\n')?;
    let pixels = rest.strip_prefix(DEPTH)?;
    let length = usize::try_from(u64::from(width) * u64::from(height) * 3).ok()?;
    (pixels.len() == length).then_some((width, height, pixels))
}

fn side(bytes: &[u8], end: u8) -> Option<(u32, &[u8])> {
    let digits = bytes
        .iter()
        .take(SIDE_DIGITS + 1)
        .position(|byte| *byte == end)?;
    let (number, [_, rest @ ..]) = bytes.split_at(digits) else {
        return None;
    };
    if number.first().is_none_or(|first| *first == b'0') || !number.iter().all(u8::is_ascii_digit) {
        return None;
    }
    let side = std::str::from_utf8(number).ok()?.parse().ok()?;
    (1..=MOST_SIDE).contains(&side).then_some((side, rest))
}
