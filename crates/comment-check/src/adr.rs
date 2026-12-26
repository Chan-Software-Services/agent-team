use std::io::ErrorKind;

use crate::baseline::Violation;
use crate::describes;
use crate::error::Error;
use crate::project::Project;

pub(crate) fn check(project: &Project) -> Result<Vec<Violation>, Error> {
    let mut violations = Vec::new();
    for (path, file) in project.files_in_adr_dir()? {
        if !path.rsplit('/').next().is_some_and(is_adr_name) {
            continue;
        }
        let text = match std::fs::read_to_string(file) {
            Ok(text) => text,
            Err(why) if why.kind() == ErrorKind::NotFound => continue,
            Err(why) => {
                let why = why.to_string();
                violations.push(Violation::Unreadable { path, why });
                continue;
            }
        };
        match describes_entries(&text) {
            Ok(entries) => violations.extend(entries.into_iter().filter_map(|entry| {
                let unresolved = describes::resolve(project.root(), entry).err()?;
                Some(Violation::UnresolvedDescribes {
                    path: path.clone(),
                    entry: entry.to_owned(),
                    unresolved,
                })
            })),
            Err(why) => violations.push(Violation::UnreadableDescribes { path, why }),
        }
    }
    Ok(violations)
}

fn is_adr_name(name: &str) -> bool {
    name.strip_suffix(".md")
        .and_then(|stem| stem.split_once('-'))
        .is_some_and(|(number, slug)| {
            number.len() == 4
                && number.bytes().all(|byte| byte.is_ascii_digit())
                && !slug.is_empty()
        })
}

fn describes_entries(text: &str) -> Result<Vec<&str>, String> {
    let lines = front_matter(text)?;
    let value_of = |key| {
        lines
            .iter()
            .enumerate()
            .find_map(|(at, line)| Some((at, line.strip_prefix(key)?)))
    };
    if value_of("status:").is_some_and(|(_, status)| is_superseded(status)) {
        return Ok(Vec::new());
    }
    let Some((at, value)) = value_of("describes:") else {
        return Ok(Vec::new());
    };
    let entries = match without_comment(value) {
        "" => block_list(lines.get(at + 1..).unwrap_or_default())?,
        inline => inline_list(inline)?,
    };
    entries.into_iter().map(unquoted).collect()
}

fn front_matter(text: &str) -> Result<Vec<&str>, String> {
    let lines: Vec<&str> = text
        .trim_start_matches('\u{feff}')
        .lines()
        .map(str::trim_end)
        .collect();
    let mut fences = lines
        .iter()
        .enumerate()
        .filter_map(|(at, line)| (*line == "---").then_some(at));
    match (fences.next(), fences.next()) {
        (Some(open), Some(close)) => Ok(lines.get(open + 1..close).unwrap_or_default().to_vec()),
        (Some(0), None) => Err("its front matter is never closed".to_owned()),
        _ => Ok(Vec::new()),
    }
}

fn is_superseded(status: &str) -> bool {
    status
        .trim_start()
        .trim_start_matches(['"', '\''])
        .starts_with("superseded")
}

fn inline_list(value: &str) -> Result<Vec<&str>, String> {
    let list = value
        .strip_prefix('[')
        .ok_or_else(|| "it is not a list".to_owned())?
        .strip_suffix(']')
        .ok_or_else(|| "its list does not end its line with ]".to_owned())?;
    Ok(list
        .split(',')
        .map(str::trim)
        .filter(|entry| !entry.is_empty())
        .collect())
}

fn block_list<'text>(lines: &[&'text str]) -> Result<Vec<&'text str>, String> {
    let mut entries = Vec::new();
    for line in lines {
        let content = line.trim_start();
        if content.is_empty() || content.starts_with('#') {
            continue;
        }
        if let Some(item) = content.strip_prefix("- ") {
            entries.push(without_comment(item));
        } else if content.len() < line.len() || content.starts_with('-') {
            return Err(format!("{content} is not a list item"));
        } else {
            break;
        }
    }
    if entries.is_empty() {
        return Err("no list follows it".to_owned());
    }
    Ok(entries)
}

fn without_comment(value: &str) -> &str {
    let value = value.trim();
    if value.starts_with('#') {
        return "";
    }
    value
        .split_once(" #")
        .map_or(value, |(before, _)| before.trim_end())
}

fn unquoted(entry: &str) -> Result<&str, String> {
    match entry.chars().next() {
        Some(quote @ ('"' | '\'')) => entry
            .strip_prefix(quote)
            .and_then(|rest| rest.strip_suffix(quote))
            .ok_or_else(|| format!("{entry} has an unmatched quote")),
        _ => Ok(entry),
    }
}
