use std::collections::BTreeMap;
use std::ops::Range;

use super::pages::{attribute, cite_parts, elements, guide_base, in_parts, pages, under, words};
use super::{Edition, Element};

const OPENING: &str = "<cite";

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Versions {
    pub old: Option<Vec<u8>>,
    pub new: Option<Vec<u8>>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Tally {
    pub kept: usize,
    pub moved: usize,
    pub changed: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Carried {
    pub name: String,
    pub bytes: Vec<u8>,
    pub tally: Option<Tally>,
}

enum Outcome {
    Kept,
    Moved(usize, usize),
    Changed,
}

struct Edit {
    span: Range<usize>,
    with: String,
}

pub(super) fn carried(
    edition: &Edition,
    date: &str,
    commit: &str,
    sources: &BTreeMap<String, Versions>,
) -> Vec<Carried> {
    let mut carried: Vec<Carried> = pages(edition)
        .iter()
        .map(|page| {
            let bytes = &page.file.bytes;
            let old = guide_base(page.nodes).unwrap_or_default();
            let mut edits = Vec::new();
            let mut tally = Tally::default();
            for (element, above) in elements(page.nodes) {
                match element.name.as_str() {
                    "meta" if attribute(element, "name") == Some("guide-base") => {
                        swap(&mut edits, bytes, element, old, commit);
                    }
                    "code" if !under(&above, "main") && words(element) == old => {
                        swap(&mut edits, bytes, element, old, commit);
                    }
                    "time" if !under(&above, "main") && words(element) == edition.date => {
                        swap(&mut edits, bytes, element, &edition.date, date);
                    }
                    "cite" if !in_parts(page, element, &above) => {
                        cite(&mut edits, &mut tally, bytes, element, old, sources);
                    }
                    _ => {}
                }
            }
            Carried {
                name: page.file.name.clone(),
                bytes: edited(bytes, edits),
                tally: Some(tally),
            }
        })
        .collect();
    let copied: Vec<Carried> = edition
        .files
        .iter()
        .filter(|file| carried.iter().all(|page| page.name != file.name))
        .map(|file| Carried {
            name: file.name.clone(),
            bytes: file.bytes.clone(),
            tally: None,
        })
        .collect();
    carried.extend(copied);
    carried
}

fn occurrences(bytes: &[u8], span: &Range<usize>, sought: &str) -> Vec<Range<usize>> {
    let Some(within) = bytes.get(span.clone()) else {
        return Vec::new();
    };
    if sought.is_empty() {
        return Vec::new();
    }
    within
        .windows(sought.len())
        .enumerate()
        .filter(|(_, window)| *window == sought.as_bytes())
        .map(|(at, _)| span.start + at..span.start + at + sought.len())
        .collect()
}

fn swap(edits: &mut Vec<Edit>, bytes: &[u8], element: &Element, old: &str, new: &str) {
    for span in occurrences(bytes, &element.span, old) {
        edits.push(Edit {
            span,
            with: new.to_owned(),
        });
    }
}

fn shown(bytes: &[u8], element: &Range<usize>, text: &str, tail: usize) -> Option<Range<usize>> {
    let mut before = std::str::from_utf8(bytes.get(element.clone())?)
        .ok()?
        .trim_end();
    while let Some((head, closing)) = before.rsplit_once("</") {
        if !closing.ends_with('>') || closing.contains('<') {
            break;
        }
        before = head.trim_end();
    }
    if !before.ends_with(text) {
        return None;
    }
    let end = element.start + before.len();
    Some(end.checked_sub(tail)?..end)
}
fn cite(
    edits: &mut Vec<Edit>,
    tally: &mut Tally,
    bytes: &[u8],
    element: &Element,
    old: &str,
    sources: &BTreeMap<String, Versions>,
) {
    if attribute(element, "data-changed").is_some() {
        tally.changed += 1;
        return;
    }
    let text = words(element);
    match outcome(&text, sources) {
        Outcome::Kept => {
            tally.kept += 1;
            return;
        }
        Outcome::Moved(first, last) => {
            if let Some((_, written)) = text.rsplit_once(':') {
                let numbers = if written.contains('-') {
                    format!(":{first}-{last}")
                } else {
                    format!(":{first}")
                };
                if let Some(span) = shown(bytes, &element.span, &text, written.len() + 1) {
                    edits.push(Edit {
                        span,
                        with: numbers,
                    });
                    tally.moved += 1;
                    return;
                }
            }
        }
        Outcome::Changed => {}
    }
    let after = element.span.start + OPENING.len();
    edits.push(Edit {
        span: after..after,
        with: format!(" data-changed=\"{old}\""),
    });
    tally.changed += 1;
}

fn lines(version: Option<&Vec<u8>>) -> Option<Vec<&str>> {
    let text = std::str::from_utf8(version?).ok()?;
    (!text.contains('\0')).then(|| text.split_terminator('\n').collect())
}

fn outcome(text: &str, sources: &BTreeMap<String, Versions>) -> Outcome {
    let Some((path, first, last)) = cite_parts(text) else {
        return Outcome::Changed;
    };
    let Some(versions) = sources.get(path) else {
        return Outcome::Changed;
    };
    let (Some(old), Some(new)) = (lines(versions.old.as_ref()), lines(versions.new.as_ref()))
    else {
        return Outcome::Changed;
    };
    let span = first - 1..last;
    let Some(wanted) = old.get(span.clone()) else {
        return Outcome::Changed;
    };
    if new.get(span) == Some(wanted) {
        return Outcome::Kept;
    }
    let mut places = new
        .windows(wanted.len())
        .enumerate()
        .filter(|(_, window)| *window == wanted)
        .map(|(at, _)| at + 1);
    match (places.next(), places.next()) {
        (Some(place), None) => Outcome::Moved(place, place + last - first),
        (None | Some(_), None | Some(_)) => Outcome::Changed,
    }
}

fn edited(bytes: &[u8], mut edits: Vec<Edit>) -> Vec<u8> {
    edits.sort_by_key(|edit| edit.span.start);
    let mut out = Vec::with_capacity(bytes.len());
    let mut done = 0;
    for edit in edits {
        let Some(before) = bytes.get(done..edit.span.start) else {
            continue;
        };
        out.extend_from_slice(before);
        out.extend_from_slice(edit.with.as_bytes());
        done = edit.span.end;
    }
    out.extend_from_slice(bytes.get(done..).unwrap_or_default());
    out
}
