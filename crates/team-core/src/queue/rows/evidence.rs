use jiff::Timestamp;
use team_model::ids::{HandoffId, TaskId};

const COMMIT_DIGITS: std::ops::RangeInclusive<usize> = 7..=40;

struct Run<'a> {
    before: &'a str,
    text: &'a str,
    after: &'a str,
}

fn runs<'a>(text: &'a str, kept: impl Fn(char) -> bool) -> Vec<Run<'a>> {
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(rest) = text.get(at..) {
        let Some(start) = rest.find(&kept) else {
            break;
        };
        let start = at + start;
        let Some((before, tail)) = text.split_at_checked(start) else {
            break;
        };
        let length = tail.find(|c| !kept(c)).unwrap_or(tail.len());
        let Some((run, after)) = tail.split_at_checked(length) else {
            break;
        };
        found.push(Run {
            before,
            text: run,
            after,
        });
        at = start + length;
    }
    found
}

fn words(text: &str) -> Vec<Run<'_>> {
    runs(text, |c| c.is_ascii_alphanumeric())
}

pub fn items(evidence: &str) -> impl Iterator<Item = &str> {
    runs(evidence, |c| {
        c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-')
    })
    .into_iter()
    .filter(|run| !run.before.ends_with('/') && !run.after.starts_with('/'))
    .flat_map(|run| {
        let trimmed = run.text.trim_matches(|c: char| !c.is_ascii_alphanumeric());
        std::iter::once(run.text).chain((trimmed != run.text).then_some(trimmed))
    })
}

pub fn holds_reference(evidence: &str) -> bool {
    words(evidence)
        .iter()
        .any(|word| is_record_id(word.text) || is_commit(word) || is_pull_request(word))
        || evidence
            .split_whitespace()
            .any(|token| is_time(token) || is_line_of_a_file(token) || is_url(token))
}

fn is_record_id(word: &str) -> bool {
    (word.starts_with('T') && TaskId::new(word).is_ok()) || HandoffId::new(word).is_ok()
}

fn is_commit(word: &Run<'_>) -> bool {
    if !COMMIT_DIGITS.contains(&word.text.len())
        || !word.text.chars().all(|c| c.is_ascii_hexdigit())
        || word.before.ends_with(['-', '_'])
        || word.after.starts_with(['-', '_'])
    {
        return false;
    }
    word.text.contains(|c: char| c.is_ascii_alphabetic())
        || words(word.before)
            .last()
            .is_some_and(|last| last.text.eq_ignore_ascii_case("commit"))
}

fn is_number(text: &str) -> bool {
    !text.starts_with('0') && !text.is_empty() && text.chars().all(|c| c.is_ascii_digit())
}

fn is_pull_request(word: &Run<'_>) -> bool {
    word.text == "PR"
        && word.after.strip_prefix(' ').is_some_and(|after| {
            words(after.strip_prefix('#').unwrap_or(after))
                .first()
                .is_some_and(|number| number.before.is_empty() && is_number(number.text))
        })
}

fn is_time(token: &str) -> bool {
    let token = token.trim_matches(|c: char| !c.is_ascii_alphanumeric());
    token.ends_with('Z') && token.contains('T') && token.parse::<Timestamp>().is_ok()
}

fn is_url(token: &str) -> bool {
    ["https://", "http://"].iter().any(|scheme| {
        token
            .split_once(scheme)
            .is_some_and(|(_, host)| host.starts_with(|c: char| c.is_ascii_alphanumeric()))
    })
}

fn is_line_of_a_file(token: &str) -> bool {
    let parts: Vec<&str> = token.split(':').collect();
    parts.windows(2).any(|pair| match pair {
        [file, line] => is_file(file.strip_suffix('`').unwrap_or(file)) && starts_with_a_line(line),
        _ => false,
    })
}

fn is_file(file: &str) -> bool {
    let name = file.rsplit('/').next().unwrap_or(file);
    let is_bare = name.len() == file.len() && !name.trim_start_matches('.').contains('.');
    let start = name.trim_start_matches(|c: char| !c.is_ascii_alphanumeric());
    name.ends_with(|c: char| c.is_ascii_alphanumeric())
        && file.contains(|c: char| c.is_ascii_alphabetic())
        && (!is_bare || start.starts_with(|c: char| c.is_ascii_alphabetic()))
}

fn starts_with_a_line(text: &str) -> bool {
    words(text)
        .first()
        .is_some_and(|line| line.before.is_empty() && is_number(line.text))
}
