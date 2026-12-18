use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

use team_fetch::failure::Failure;
use team_fetch::moment::Moment;

use crate::stage::{Ending, Runner, Stage};
use crate::still::PROGRAM;

pub(crate) const SOURCE: &str = "yt-dlp changes";
pub(crate) const HEADING: &str = "The picture changes at:";
const LIMIT: Duration = Duration::from_secs(300);
const MEASURED: &str =
    "fps=5,scale=320:-2,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file=-";
const TIME: &str = "pts_time:";
const SCORE: &str = "lavfi.scene_score=";
const LEAST: f64 = 0.003;
const OVER_MEDIAN: f64 = 5.0;
const MOST: usize = 40;

struct Reading {
    at: Duration,
    score: f64,
}

pub(crate) fn of(runner: &dyn Runner, work: &Path, file: &str) -> Result<Vec<Moment>, Failure> {
    let args = [
        "-nostdin",
        "-v",
        "error",
        "-protocol_whitelist",
        "file",
        "-i",
        file,
        "-map",
        "0:v:0",
        "-vf",
        MEASURED,
        "-f",
        "null",
        "-",
    ];
    let stage = Stage {
        args: args.iter().map(Into::into).collect(),
        ..Stage::new(PROGRAM, LIMIT)
    };
    let ran = runner.run(&stage, work)?;
    if ran.ending != Ending::Exited(0) {
        return Err(Failure::NoChanges);
    }
    let readings = readings(&String::from_utf8_lossy(&ran.output));
    if readings.is_empty() {
        return Err(Failure::NoChanges);
    }
    Ok([Moment::from_second(0)]
        .into_iter()
        .chain(changes(&readings))
        .collect())
}

fn readings(output: &str) -> Vec<Reading> {
    let mut at = None;
    let mut readings = Vec::new();
    for line in output.lines() {
        if let Some(score) = line.strip_prefix(SCORE) {
            let score = score.trim().parse::<f64>().ok();
            let score = score.filter(|score| score.is_finite() && *score >= 0.0);
            if let (Some(at), Some(score)) = (at.take(), score) {
                readings.push(Reading { at, score });
            }
        } else {
            at = line
                .split_whitespace()
                .find_map(|word| word.strip_prefix(TIME))
                .and_then(|time| time.parse::<f64>().ok())
                .and_then(|time| Duration::try_from_secs_f64(time).ok());
        }
    }
    readings
}

fn changes(readings: &[Reading]) -> Vec<Moment> {
    let last = readings.iter().map(|reading| reading.at).max();
    let least = LEAST.max(OVER_MEDIAN * median(readings));
    let mut seconds = BTreeMap::<u64, f64>::new();
    for reading in readings.iter().filter(|reading| reading.score >= least) {
        let second = Moment::down_from(reading.at).second() + 1;
        if last.is_some_and(|last| Duration::from_secs(second) <= last) {
            let highest = seconds.entry(second).or_insert(reading.score);
            *highest = highest.max(reading.score);
        }
    }
    let mut kept = seconds.into_iter().collect::<Vec<_>>();
    kept.sort_by(|(early, high), (late, low)| low.total_cmp(high).then(early.cmp(late)));
    kept.truncate(MOST);
    let mut kept = kept
        .into_iter()
        .map(|(second, _)| Moment::from_second(second))
        .collect::<Vec<_>>();
    kept.sort_unstable();
    kept
}

fn median(readings: &[Reading]) -> f64 {
    let mut scores = readings
        .iter()
        .map(|reading| reading.score)
        .collect::<Vec<_>>();
    scores.sort_by(f64::total_cmp);
    let middle = scores.len() / 2;
    match (scores.get(middle.wrapping_sub(1)), scores.get(middle)) {
        (Some(below), Some(above)) if scores.len() % 2 == 0 => f64::midpoint(*below, *above),
        (_, Some(middle)) => *middle,
        _ => 0.0,
    }
}
