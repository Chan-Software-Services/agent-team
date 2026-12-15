use std::time::Duration;

use serde_json::Value;
use team_fetch::moment::Moment;

const FORMAT: &str = "json3";
const MOST_LINES_SHOWN: usize = 10;
const ENGLISH: &str = "en";
const ORIGINAL: &str = "-orig";
const TRANSLATED: &str = "tlang=";

pub(crate) struct Track<'a> {
    pub(crate) entry: &'a Value,
    pub(crate) source: &'static str,
}

impl<'a> Track<'a> {
    pub(crate) fn of(answer: &'a Value) -> Option<Self> {
        let by_hand = tracks(answer, "subtitles");
        let mut by_youtube = tracks(answer, "automatic_captions");
        by_youtube.retain(|(_, entry)| !is_translated(entry));
        let own = answer.get("language").and_then(Value::as_str);
        let own = own.or_else(|| by_youtube.first().map(|(language, _)| *language));
        let of_own = |tracks| own.and_then(|own| in_language(tracks, own));
        if let Some(entry) = of_own(&by_hand).or_else(|| in_language(&by_hand, ENGLISH)) {
            return Some(Self {
                entry,
                source: "yt-dlp captions, made by a person",
            });
        }
        of_own(&by_youtube).map(|entry| Self {
            entry,
            source: "yt-dlp captions, made by YouTube",
        })
    }
}

fn tracks<'a>(answer: &'a Value, made: &str) -> Vec<(&'a str, &'a Value)> {
    let tracks = answer.get(made).and_then(Value::as_object);
    tracks
        .into_iter()
        .flatten()
        .filter_map(|(key, formats)| {
            let entry = formats
                .as_array()?
                .iter()
                .find(|entry| entry.get("ext").and_then(Value::as_str) == Some(FORMAT))?;
            Some((key.strip_suffix(ORIGINAL).unwrap_or(key), entry))
        })
        .collect()
}

fn is_translated(entry: &Value) -> bool {
    let address = entry.get("url").and_then(Value::as_str);
    address.is_some_and(|address| address.contains(TRANSLATED))
}

fn in_language<'a>(tracks: &[(&'a str, &'a Value)], language: &str) -> Option<&'a Value> {
    let same = tracks.iter().find(|(key, _)| *key == language);
    same.or_else(|| {
        let of_one_tongue = |(key, _): &&(&str, _)| tongue(key) == tongue(language);
        tracks.iter().find(of_one_tongue)
    })
    .map(|(_, entry)| *entry)
}

fn tongue(language: &str) -> &str {
    language.split('-').next().unwrap_or(language)
}

pub(crate) fn read(captions: &[u8]) -> Option<String> {
    let captions: Value = serde_json::from_slice(captions).ok()?;
    let events = captions.get("events")?.as_array()?;
    let mut lines = Vec::new();
    let mut times = Vec::new();
    for event in events {
        let at = event
            .get("tStartMs")
            .and_then(Value::as_u64)
            .map(|at| Moment::down_from(Duration::from_millis(at)));
        for line in not_yet_shown(&lines, shown(event)) {
            if lines.last() != Some(&line) {
                lines.push(line);
                times.push(at);
            }
        }
    }
    let timed = times.iter().zip(&lines).map(|(at, line)| match at {
        Some(at) => format!("{at} {line}"),
        None => line.clone(),
    });
    (!lines.is_empty()).then(|| timed.collect::<Vec<_>>().join("\n"))
}

fn not_yet_shown(before: &[String], mut shown: Vec<String>) -> Vec<String> {
    let still_shown = (0..=shown.len().min(MOST_LINES_SHOWN)).rev().find(|count| {
        shown
            .get(..*count)
            .is_some_and(|tail| before.ends_with(tail))
    });
    shown.split_off(still_shown.unwrap_or_default())
}

fn shown(event: &Value) -> Vec<String> {
    let segments = event.get("segs").and_then(Value::as_array);
    segments
        .into_iter()
        .flatten()
        .filter_map(|segment| segment.get("utf8")?.as_str())
        .collect::<String>()
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(str::to_owned)
        .collect()
}
