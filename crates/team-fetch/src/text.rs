use std::fmt;

use serde::Serialize;

pub const MOST_CHARACTERS: usize = 400_000;
pub const MOST_IN_A_LINE: usize = 300;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Text {
    words: String,
    cut: bool,
}

impl Text {
    #[must_use]
    pub fn read(raw: &str) -> Option<Self> {
        let mut words = with_few_blank_lines(&plain(raw));
        let end = words.char_indices().nth(MOST_CHARACTERS).map(|(at, _)| at);
        if let Some(end) = end {
            words.truncate(end);
            words.truncate(words.trim_end().len());
        }
        (!words.is_empty()).then_some(Self {
            words,
            cut: end.is_some(),
        })
    }

    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.words
    }

    #[must_use]
    pub fn characters(&self) -> usize {
        self.words.chars().count()
    }

    #[must_use]
    pub fn was_cut(&self) -> bool {
        self.cut
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Line(String);

impl Line {
    #[must_use]
    pub fn read(raw: &str) -> Option<Self> {
        let words = plain(raw).split_whitespace().collect::<Vec<_>>().join(" ");
        let cut = words.chars().take(MOST_IN_A_LINE).collect::<String>();
        (!cut.is_empty()).then(|| Self(cut.trim_end().to_owned()))
    }

    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for Line {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

fn with_few_blank_lines(plain: &str) -> String {
    let mut text = String::with_capacity(plain.len());
    let mut blank = 0;
    for line in plain.lines().map(str::trim_end) {
        if line.is_empty() {
            blank += 1;
            continue;
        }
        if !text.is_empty() {
            let kept = if blank >= 3 { 1 } else { blank };
            text.extend(std::iter::repeat_n('\n', kept + 1));
        }
        text.push_str(line);
        blank = 0;
    }
    text
}

fn plain(raw: &str) -> String {
    let mut text = String::with_capacity(raw.len());
    let mut chars = raw.chars();
    while let Some(one) = chars.next() {
        let rest = chars.as_str();
        match one {
            '\u{1b}' => chars = after_escape(rest).chars(),
            '\u{9b}' => chars = after_control_sequence(rest).chars(),
            '\u{90}' | '\u{98}' | '\u{9d}'..='\u{9f}' => chars = after_string(rest).chars(),
            '\u{2028}' | '\u{2029}' => text.push('\n'),
            _ if is_dropped(one) => {}
            _ => text.push(one),
        }
    }
    text
}

fn after_escape(rest: &str) -> &str {
    if let Some(sequence) = rest.strip_prefix('[') {
        return after_control_sequence(sequence);
    }
    if let Some(string) = rest.strip_prefix([']', 'P', 'X', '^', '_']) {
        return after_string(string);
    }
    let last = rest.trim_start_matches(|one| matches!(one, ' '..='/'));
    last.strip_prefix(|one| matches!(one, '0'..='~'))
        .unwrap_or(last)
}

fn after_control_sequence(rest: &str) -> &str {
    let last = rest.trim_start_matches(|one| matches!(one, ' '..='?'));
    last.strip_prefix(|one| matches!(one, '@'..='~'))
        .unwrap_or(last)
}

fn after_string(rest: &str) -> &str {
    let end = rest.trim_start_matches(|one: char| !one.is_control());
    end.strip_prefix(['\u{7}', '\u{9c}'])
        .or_else(|| end.strip_prefix("\u{1b}\\"))
        .unwrap_or(rest)
}

pub(crate) fn is_dropped(one: char) -> bool {
    match one {
        '\n' | '\t' => false,
        '\u{ad}'
        | '\u{34f}'
        | '\u{61c}'
        | '\u{115f}'..='\u{1160}'
        | '\u{17b4}'..='\u{17b5}'
        | '\u{180b}'..='\u{180f}'
        | '\u{200b}'..='\u{200f}'
        | '\u{202a}'..='\u{202e}'
        | '\u{2060}'..='\u{206f}'
        | '\u{3164}'
        | '\u{fe00}'..='\u{fe0f}'
        | '\u{feff}'
        | '\u{ffa0}'
        | '\u{fff0}'..='\u{fffb}'
        | '\u{1bca0}'..='\u{1bca3}'
        | '\u{1d173}'..='\u{1d17a}'
        | '\u{e0000}'..='\u{e0fff}' => true,
        _ => one.is_control(),
    }
}
