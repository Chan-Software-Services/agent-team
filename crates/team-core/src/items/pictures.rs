use std::collections::BTreeMap;
use std::error::Error;
use std::fmt;
use std::path::{Path, PathBuf};

use crate::markdown;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pictured {
    pub text: String,
    pub first: Section,
    pub followed_by: Vec<Section>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Section {
    pub text: String,
    pub pictures: Vec<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fault {
    Missing {
        place: String,
        named: String,
    },
    TooMany {
        place: String,
        count: usize,
        limit: usize,
    },
    SharedName {
        name: String,
        first: String,
        second: String,
    },
    BoldNumber {
        line: String,
    },
    OpenFence {
        line: String,
    },
}

impl fmt::Display for Fault {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Fault::Missing { place, named } => {
                let named = if named.is_empty() {
                    "an empty path"
                } else {
                    named
                };
                write!(
                    f,
                    "{place} names {named}, which is no file at an absolute or ~/ path"
                )
            }
            Fault::TooMany {
                place,
                count,
                limit,
            } => write!(
                f,
                "{place} names {count} pictures, and one question takes {limit}"
            ),
            Fault::SharedName {
                name,
                first,
                second,
            } => write!(
                f,
                "{name} is named under both {first} and {second}, and a name means one look in the whole ask"
            ),
            Fault::BoldNumber { line } => write!(
                f,
                "the line \"{line}\" starts with a bold number, and in an ask with pictures a question starts **Q<n>** and no other line starts with a bold number"
            ),
            Fault::OpenFence { line } => write!(
                f,
                "the line \"{line}\" stands after a code fence that never closes, so close the fence"
            ),
        }
    }
}

impl Error for Fault {}

pub fn read(
    text: &str,
    limit: usize,
    resolve: impl Fn(&str) -> Option<PathBuf>,
) -> Result<Option<Pictured>, Vec<Fault>> {
    let lines = || markdown::with_code_marked(text.split('\n'));
    let hidden = markdown::unclosed_fence(text.split('\n')).and_then(|from| {
        text.split('\n')
            .skip(from)
            .find(|line| after_mark(line).is_some())
    });
    if hidden.is_none() && !lines().any(|(line, is_code)| !is_code && after_mark(line).is_some()) {
        return Ok(None);
    }
    let mut chunks = Vec::new();
    let mut current = Chunk::default();
    let mut faults = Vec::new();
    for (line, is_code) in lines() {
        if let Some(question) = (!is_code).then(|| question_of(line)).flatten() {
            let next = Chunk {
                question: Some(question),
                ..Chunk::default()
            };
            chunks.push(std::mem::replace(&mut current, next));
        }
        if !is_code && line.strip_prefix("**").and_then(bold_number).is_some() {
            faults.push(Fault::BoldNumber {
                line: line.trim_end().to_owned(),
            });
        }
        let Some(listed) = (!is_code).then(|| after_mark(line)).flatten() else {
            current.lines.push(line.to_owned());
            continue;
        };
        let mut names: Vec<String> = Vec::new();
        for named in listed.split(',').map(str::trim) {
            let Some(path) = (!named.is_empty()).then(|| resolve(named)).flatten() else {
                faults.push(Fault::Missing {
                    place: current.place(),
                    named: named.to_owned(),
                });
                continue;
            };
            let name = name_of(&path);
            if !names.contains(&name) {
                names.push(name);
            }
            if !current.pictures.contains(&path) {
                current.pictures.push(path);
            }
        }
        current
            .lines
            .push(format!("Pictures: {}", names.join(", ")));
    }
    chunks.push(current);
    faults.extend(too_many(&chunks, limit));
    faults.extend(shared_names(&chunks));
    faults.extend(hidden.map(|line| Fault::OpenFence {
        line: line.trim().to_owned(),
    }));
    if !faults.is_empty() {
        return Err(faults);
    }
    let rewritten: Vec<&str> = chunks
        .iter()
        .flat_map(|chunk| chunk.lines.iter().map(String::as_str))
        .collect();
    let text = rewritten.join("\n");
    let mut sections = chunks
        .into_iter()
        .map(|chunk| Section {
            text: chunk.lines.join("\n").trim().to_owned(),
            pictures: chunk.pictures,
        })
        .filter(|section| !section.text.is_empty());
    Ok(sections.next().map(|first| Pictured {
        text,
        first,
        followed_by: sections.collect(),
    }))
}

#[derive(Default)]
struct Chunk {
    question: Option<String>,
    lines: Vec<String>,
    pictures: Vec<PathBuf>,
}

impl Chunk {
    fn place(&self) -> String {
        self.question
            .clone()
            .unwrap_or_else(|| "the round".to_owned())
    }
}

fn question_of(line: &str) -> Option<String> {
    bold_number(line.strip_prefix("**Q")?).map(|number| format!("Q{number}"))
}

fn bold_number(after_opening: &str) -> Option<&str> {
    let (number, _) = after_opening.split_once("**")?;
    (!number.is_empty() && number.bytes().all(|byte| byte.is_ascii_digit())).then_some(number)
}

fn after_mark(line: &str) -> Option<&str> {
    let line = line.trim_start();
    let line = match line.strip_prefix('-') {
        Some(rest) if rest.starts_with(char::is_whitespace) => rest.trim_start(),
        _ => line,
    };
    line.strip_prefix("**Pictures:**")
        .or_else(|| line.strip_prefix("Pictures:"))
}

fn name_of(path: &Path) -> String {
    let file = path
        .file_name()
        .map(|file| file.to_string_lossy().into_owned())
        .unwrap_or_default();
    match file.split_once('-') {
        Some((name, _)) => name.to_owned(),
        None => file,
    }
}

fn too_many(chunks: &[Chunk], limit: usize) -> impl Iterator<Item = Fault> {
    chunks
        .iter()
        .filter(move |chunk| chunk.pictures.len() > limit)
        .map(move |chunk| Fault::TooMany {
            place: chunk.place(),
            count: chunk.pictures.len(),
            limit,
        })
}

fn shared_names(chunks: &[Chunk]) -> Vec<Fault> {
    let mut held: BTreeMap<String, (usize, &String)> = BTreeMap::new();
    let mut faults = Vec::new();
    let questions = chunks
        .iter()
        .filter_map(|chunk| chunk.question.as_ref().map(|question| (question, chunk)))
        .enumerate();
    for (index, (question, chunk)) in questions {
        let mut names: Vec<String> = chunk.pictures.iter().map(|path| name_of(path)).collect();
        names.sort();
        names.dedup();
        for name in names {
            let (holder, first) = *held.entry(name.clone()).or_insert((index, question));
            if holder != index {
                faults.push(Fault::SharedName {
                    name,
                    first: first.clone(),
                    second: question.clone(),
                });
            }
        }
    }
    faults
}
