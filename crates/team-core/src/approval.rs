use std::fmt;

use team_model::consult;
use team_model::ids::TaskId;

use crate::items::{Part, numbered_parts, text_before_parts};

const OPENINGS: &[&str] = &[
    "ok",
    "okay",
    "approved",
    "go ahead",
    "permission granted",
    "do it",
    "run it",
    "as recommended",
];

const RECOMMENDATION_OPENINGS: &[&str] = &[
    "fix it as recommended",
    "do it as recommended",
    "run it as recommended",
];

const WORDS_BESIDE_AN_OPENING: &[&str] = &[
    "to", "this", "that", "please", "thanks", "now", "the", "script", "yes",
];

const PLAIN_MARKS: &str = ",.!:;'-";

const QUESTION_MARKS: [char; 25] = [
    '?',
    '¿',
    '\u{37E}',
    '\u{55E}',
    '\u{61F}',
    '\u{1367}',
    '\u{1945}',
    '‽',
    '⁇',
    '⁈',
    '⁉',
    '❓',
    '❔',
    '\u{2CFA}',
    '\u{2CFB}',
    '\u{2E18}',
    '⸮',
    '\u{2E54}',
    '\u{A60F}',
    '\u{A6F7}',
    '︖',
    '﹖',
    '？',
    '\u{11143}',
    '\u{1E95F}',
];

const DOUBTS: &[&str] = &[
    "not",
    "no",
    "never",
    "cannot",
    "dont",
    "but",
    "however",
    "actually",
    "instead",
    "until",
    "till",
    "unless",
    "except",
    "only",
    "if",
    "when",
    "once",
    "after",
    "before",
    "first",
    "later",
    "tomorrow",
    "tonight",
    "hold",
    "stop",
    "cancel",
    "skip",
    "change",
    "edit",
    "replace",
    "remove",
    "check",
    "moment",
    "maybe",
    "perhaps",
    "yet",
    "soon",
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
    "minute",
    "minutes",
    "hour",
    "hours",
    "day",
    "days",
    "week",
    "weeks",
];

const WAITS: &[&str] = &["wait", "waiting"];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    NeitherYesNorPlainApproval,
    NoPart(u32),
    PartNotApproval(u32),
    TextOutsideParts(u32),
}

impl fmt::Display for Refusal {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Refusal::NeitherYesNorPlainApproval => {
                formatter.write_str("it is neither a yes nor a plain approval")
            }
            Refusal::NoPart(item) => write!(formatter, "it has no part numbered {item}"),
            Refusal::PartNotApproval(item) => {
                write!(
                    formatter,
                    "its part {item} is neither a yes nor a plain approval"
                )
            }
            Refusal::TextOutsideParts(item) => {
                write!(
                    formatter,
                    "it holds text outside its numbered parts, so part {item} needs \"{item} yes\""
                )
            }
        }
    }
}

impl std::error::Error for Refusal {}

pub fn approves(text: &str, task: &TaskId, item: Option<u32>) -> Result<(), Refusal> {
    let Some(number) = item else {
        return if answer_approves(text, task) {
            Ok(())
        } else {
            Err(Refusal::NeitherYesNorPlainApproval)
        };
    };
    let mine: Vec<Part> = numbered_parts(text)
        .into_iter()
        .filter(|part| part.n == number)
        .collect();
    if mine.is_empty() {
        return Err(Refusal::NoPart(number));
    }
    if !mine.iter().all(|part| answer_approves(&part.text, task)) {
        return Err(Refusal::PartNotApproval(number));
    }
    let every_part_says_yes = mine
        .iter()
        .all(|part| says_yes(&read_lines(&part.text, task)));
    if !every_part_says_yes && holds_text_outside_its_parts(text, task) {
        return Err(Refusal::TextOutsideParts(number));
    }
    Ok(())
}

fn holds_text_outside_its_parts(text: &str, task: &TaskId) -> bool {
    text.split('\n').any(|line| {
        !read_lines(&text_before_parts(line), task)
            .concat()
            .is_empty()
    })
}

#[must_use]
pub fn recommends_running(question: &str) -> bool {
    question
        .split('\n')
        .filter(|line| names_a_recommendation(line))
        .all(|line| consult::recommendation(line).is_some_and(says_run_it))
}

fn names_a_recommendation(line: &str) -> bool {
    line.trim_start_matches(|c: char| !c.is_alphabetic())
        .to_lowercase()
        .starts_with("recommend")
}

fn says_run_it(recommended: &str) -> bool {
    let text = recommended.trim().to_lowercase();
    let Some(rest) = after_word(&text, "run it") else {
        return false;
    };
    if matches!(rest.trim(), "" | ".") {
        return true;
    }
    let reason = rest.strip_prefix(',').unwrap_or(rest).trim_start();
    ["since", "because"]
        .iter()
        .any(|word| after_word(reason, word).is_some())
}

fn answer_approves(text: &str, task: &TaskId) -> bool {
    let lines = read_lines(text, task);
    if says_yes(&lines) {
        return true;
    }
    let answer = lines.join("\n");
    let answer = answer.trim_start();
    is_a_plain_approval(answer) || names_the_recommendation(answer)
}

pub(crate) fn read_lines(text: &str, task: &TaskId) -> Vec<String> {
    let task = task.as_str().to_lowercase();
    text.replace('’', "'")
        .to_lowercase()
        .split('\n')
        .map(|line| unaddressed(line, &task).trim().to_owned())
        .collect()
}

fn says_yes(lines: &[String]) -> bool {
    lines.iter().any(|line| starts_with_yes(line))
}

fn unaddressed<'a>(line: &'a str, task: &str) -> &'a str {
    let line = line.trim_start();
    let line = unmarked(line).trim_start();
    let Some(rest) = line.strip_prefix(task) else {
        return line;
    };
    if let Some(after) = rest.strip_prefix([':', ',']) {
        after
    } else if rest.is_empty() || rest.starts_with(char::is_whitespace) {
        rest
    } else {
        line
    }
}

fn unmarked(line: &str) -> &str {
    if let Some(rest) = line.strip_prefix(['-', '*']) {
        return rest;
    }
    let after_digits = line.trim_start_matches(|c: char| c.is_ascii_digit());
    if after_digits.len() == line.len() {
        return line;
    }
    after_digits.strip_prefix(['.', ')']).unwrap_or(line)
}

fn starts_with_yes(line: &str) -> bool {
    line.strip_prefix("yes")
        .is_some_and(|rest| !rest.starts_with(|c: char| c.is_alphanumeric() || c == '_'))
}

fn after_word<'a>(text: &'a str, words: &str) -> Option<&'a str> {
    let mut rest = text;
    for (at, word) in words.split(' ').enumerate() {
        if at > 0 {
            let spaced = rest.trim_start_matches([' ', '\t', '\r']);
            if spaced.len() == rest.len() {
                return None;
            }
            rest = spaced;
        }
        rest = rest.strip_prefix(word)?;
        if rest.starts_with(|c: char| c.is_alphanumeric() || matches!(c, '_' | '\'' | '-')) {
            return None;
        }
    }
    Some(rest)
}

pub(crate) fn words(text: &str) -> impl Iterator<Item = &str> {
    text.split(|c: char| !(c.is_alphanumeric() || c == '\''))
        .map(|word| word.trim_matches('\''))
        .filter(|word| !word.is_empty())
}

pub(crate) fn holds_plain_marks_alone(text: &str) -> bool {
    text.chars()
        .all(|c| c.is_alphanumeric() || c.is_whitespace() || PLAIN_MARKS.contains(c))
}

fn goes_beside_an_opening(word: &str) -> bool {
    WORDS_BESIDE_AN_OPENING.contains(&word)
        || OPENINGS
            .iter()
            .any(|opening| opening.split(' ').any(|part| part == word))
}

fn is_a_plain_approval(answer: &str) -> bool {
    OPENINGS
        .iter()
        .any(|opening| after_word(answer, opening).is_some())
        && holds_plain_marks_alone(answer)
        && words(answer).all(goes_beside_an_opening)
}

fn names_the_recommendation(answer: &str) -> bool {
    let Some(rest) = RECOMMENDATION_OPENINGS
        .iter()
        .find_map(|opening| after_word(answer, opening))
    else {
        return false;
    };
    let first_sentence = sentences(rest).next().unwrap_or_default();
    words(first_sentence).all(goes_beside_an_opening)
        && holds_plain_marks_alone(first_sentence)
        && !answer.contains(QUESTION_MARKS)
        && !sentences(answer).any(holds_a_doubt)
}

fn sentences(text: &str) -> impl Iterator<Item = &str> {
    text.split(['.', '!', '\n'])
}

fn holds_a_doubt(sentence: &str) -> bool {
    let mut without = false;
    for word in words(sentence) {
        let word = word.strip_suffix("'s").unwrap_or(word);
        if word.ends_with("n't") || DOUBTS.contains(&word) || (!without && WAITS.contains(&word)) {
            return true;
        }
        without = without || word == "without";
    }
    false
}
