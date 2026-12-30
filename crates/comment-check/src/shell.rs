use std::ops::Range;

pub(crate) struct ShellComments {
    pub(crate) code_from: usize,
    pub(crate) comments: Vec<Range<usize>>,
    pub(crate) unreadable: Option<String>,
}

pub(crate) fn comments(text: &str) -> ShellComments {
    let mut reader = Reader::new(text);
    let code_from = reader.at;
    let unreadable = reader.read().err();
    ShellComments {
        code_from,
        comments: reader.comments,
        unreadable,
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Opener {
    File,
    Subshell,
    Substitution,
    Array,
    Backtick,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Case {
    Subject,
    In,
    Pattern,
    Body,
}

struct Commands {
    opener: Opener,
    takes_keyword: bool,
    test_from: Option<usize>,
    cases: Vec<OpenCase>,
}

struct OpenCase {
    awaits: Case,
    opened_at: usize,
}

impl Commands {
    fn new(opener: Opener) -> Self {
        Self {
            opener,
            takes_keyword: opener != Opener::Array,
            test_from: None,
            cases: Vec::new(),
        }
    }

    fn expects_a_command(&self) -> bool {
        self.takes_keyword
            && self.test_from.is_none()
            && self
                .cases
                .last()
                .is_none_or(|case| case.awaits == Case::Body)
    }
}

enum Inside {
    Commands(Commands),
    DoubleQuotes,
    Parameter { quotes: bool },
    Arithmetic { depth: usize, is_command: bool },
    Subscript { depth: usize },
    Glob { depth: usize },
    Regex { depth: usize },
}

struct Frame {
    opened_at: usize,
    inside: Inside,
}

struct Heredoc {
    word: Vec<u8>,
    joins_continued_lines: bool,
    strips_tabs: bool,
    opened_at: usize,
}

fn names_no_bash(text: &str) -> bool {
    text.starts_with("#!")
        && text
            .lines()
            .next()
            .is_some_and(|line| !line.contains("bash"))
}

struct Reader<'text> {
    text: &'text str,
    quotes_as_sh: bool,
    at: usize,
    at_word_start: bool,
    frames: Vec<Frame>,
    bottom: Commands,
    heredocs: Vec<Heredoc>,
    comments: Vec<Range<usize>>,
}

impl<'text> Reader<'text> {
    fn new(text: &'text str) -> Self {
        let mut reader = Self {
            text,
            quotes_as_sh: names_no_bash(text),
            at: 0,
            at_word_start: true,
            frames: Vec::new(),
            bottom: Commands::new(Opener::File),
            heredocs: Vec::new(),
            comments: Vec::new(),
        };
        if text.starts_with("#!") {
            reader.at = reader.line_end(0);
        }
        reader
    }

    fn read(&mut self) -> Result<(), String> {
        while let Some(byte) = self.byte(0) {
            self.step(byte)?;
        }
        self.finish()
    }

    fn byte(&self, ahead: usize) -> Option<u8> {
        self.byte_at(self.at + ahead)
    }

    fn byte_at(&self, at: usize) -> Option<u8> {
        self.text.as_bytes().get(at).copied()
    }

    fn previous(&self) -> Option<u8> {
        self.byte_at(self.at.checked_sub(1)?)
    }

    fn line_end(&self, from: usize) -> usize {
        self.text
            .as_bytes()
            .iter()
            .skip(from)
            .position(|byte| *byte == b'\n')
            .map_or(self.text.len(), |length| from + length)
    }

    fn line_of(&self, at: usize) -> usize {
        1 + self
            .text
            .bytes()
            .take(at)
            .filter(|byte| *byte == b'\n')
            .count()
    }

    fn commands(&mut self) -> &mut Commands {
        if let Some(Frame {
            inside: Inside::Commands(commands),
            ..
        }) = self.frames.last_mut()
        {
            commands
        } else {
            &mut self.bottom
        }
    }

    fn push(&mut self, inside: Inside, length: usize) {
        self.frames.push(Frame {
            opened_at: self.at,
            inside,
        });
        self.at += length;
        self.at_word_start = true;
    }

    fn close(&mut self, length: usize, at_word_start: bool) {
        self.frames.pop();
        self.at += length;
        self.at_word_start = at_word_start;
    }

    fn take(&mut self, length: usize) {
        self.at += length;
        self.at_word_start = false;
    }

    fn step(&mut self, byte: u8) -> Result<(), String> {
        let Some(frame) = self.frames.last_mut() else {
            return self.step_in_commands(byte);
        };
        match &mut frame.inside {
            Inside::Commands(_) => return self.step_in_commands(byte),
            Inside::DoubleQuotes => {
                if byte == b'"' {
                    self.close(1, false);
                    return Ok(());
                }
            }
            Inside::Parameter { .. } => {
                if byte == b'}' {
                    self.close(1, false);
                    return Ok(());
                }
            }
            Inside::Arithmetic { depth, is_command } => match (byte, *depth) {
                (b'(', _) => *depth += 1,
                (b')', 0) => {
                    let ends_at_a_word_start = *is_command;
                    self.close(2, ends_at_a_word_start);
                    return Ok(());
                }
                (b')', _) => *depth -= 1,
                _ => {}
            },
            Inside::Subscript { depth } => match (byte, *depth) {
                (b'[', _) => *depth += 1,
                (b']', 0) => {
                    self.close(1, false);
                    return Ok(());
                }
                (b']', _) => *depth -= 1,
                _ => {}
            },
            Inside::Glob { depth } => match (byte, *depth) {
                (b'(', _) => *depth += 1,
                (b')', 0) => {
                    self.close(1, false);
                    return Ok(());
                }
                (b')', _) => *depth -= 1,
                _ => {}
            },
            Inside::Regex { depth } => match (byte, *depth) {
                (b'(', _) => *depth += 1,
                (b' ' | b'\t' | b'\n' | b')', 0) => {
                    self.close(0, true);
                    return Ok(());
                }
                (b')', _) => *depth -= 1,
                _ => {}
            },
        }
        if !self.quote_or_expansion(byte)? {
            self.take(1);
        }
        Ok(())
    }

    fn is_directly_in(&self, inside: fn(&Inside) -> bool) -> bool {
        self.frames
            .last()
            .is_some_and(|frame| inside(&frame.inside))
    }

    fn quotes_are_literal(&self) -> bool {
        self.is_directly_in(|inside| {
            matches!(
                inside,
                Inside::DoubleQuotes | Inside::Parameter { quotes: false }
            )
        })
    }

    fn quote_or_expansion(&mut self, byte: u8) -> Result<bool, String> {
        let next = self.byte(1);
        match (byte, next) {
            (b'\\', Some(b'\n')) => self.at += 2,
            (b'\\', _) | (b'$', Some(b'$')) => self.take(2),
            (b'\'', _) if !self.quotes_are_literal() => self.single_quotes(1)?,
            (b'$', Some(b'\''))
                if !self.is_directly_in(|inside| matches!(inside, Inside::DoubleQuotes)) =>
            {
                self.escaped_quotes()?;
            }
            (b'"', _) => self.push(Inside::DoubleQuotes, 1),
            (b'`', _) => {
                if self.is_in_backticks() {
                    return Err(self.lost("a backtick", self.at, "closes a quote it did not open"));
                }
                self.push(Inside::Commands(Commands::new(Opener::Backtick)), 1);
            }
            (b'$', Some(b'(')) => {
                if self.byte(2) == Some(b'(') && self.is_arithmetic(self.at + 3) {
                    let expansion = Inside::Arithmetic {
                        depth: 0,
                        is_command: false,
                    };
                    self.push(expansion, 3);
                } else {
                    self.push(Inside::Commands(Commands::new(Opener::Substitution)), 2);
                }
            }
            (b'$', Some(b'[')) => self.push(Inside::Subscript { depth: 0 }, 2),
            (b'$', Some(b'{')) => self.parameter()?,
            _ => return Ok(false),
        }
        Ok(true)
    }

    fn is_in_backticks(&self) -> bool {
        self.frames.iter().any(|frame| {
            matches!(&frame.inside, Inside::Commands(commands) if commands.opener == Opener::Backtick)
        })
    }

    fn single_quotes(&mut self, opening: usize) -> Result<(), String> {
        let from = self.at + opening;
        let length = self
            .text
            .bytes()
            .skip(from)
            .position(|byte| byte == b'\'')
            .ok_or_else(|| self.unclosed("a single quote", self.at))?;
        self.take(opening + length + 1);
        Ok(())
    }

    fn escaped_quotes(&mut self) -> Result<(), String> {
        let mut at = self.at + 2;
        loop {
            match self.byte_at(at) {
                Some(b'\\') => at += 2,
                Some(b'\'') => break,
                Some(_) => at += 1,
                None => return Err(self.unclosed("a `$'` quote", self.at)),
            }
        }
        self.take(at + 1 - self.at);
        Ok(())
    }

    fn parameter(&mut self) -> Result<(), String> {
        if matches!(self.byte(2), Some(b' ' | b'\t' | b'\n' | b'|')) {
            return Err(self.lost("the `${ command; }`", self.at, "is a form it does not read"));
        }
        let quotes =
            !self.quotes_as_sh || !self.quotes_are_literal() || self.parameter_takes_a_pattern();
        self.push(Inside::Parameter { quotes }, 2);
        Ok(())
    }

    fn parameter_takes_a_pattern(&self) -> bool {
        let is_name = |byte: u8| byte.is_ascii_alphanumeric() || byte == b'_';
        let mut at = self.at + 2;
        if self.byte_at(at).is_some_and(is_name) {
            while self.byte_at(at).is_some_and(is_name) {
                at += 1;
            }
        } else {
            at += 1;
        }
        matches!(self.byte_at(at), Some(b'#' | b'%' | b'/'))
    }

    fn is_arithmetic(&self, from: usize) -> bool {
        let mut depth = 0_usize;
        let mut quote = None;
        let mut at = from;
        while let Some(byte) = self.byte_at(at) {
            at += 1;
            match (quote, byte) {
                (Some(open), _) if open == byte => quote = None,
                (Some(b'\''), _) => {}
                (_, b'\\') => at += 1,
                (Some(_), _) => {}
                (None, b'\'' | b'"') => quote = Some(byte),
                (None, b'(') => depth += 1,
                (None, b')') if depth == 0 => return self.byte_at(at) == Some(b')'),
                (None, b')') => depth -= 1,
                (None, _) => {}
            }
        }
        false
    }

    fn step_in_commands(&mut self, byte: u8) -> Result<(), String> {
        match byte {
            b'#' if self.at_word_start => {
                self.comment();
                return Ok(());
            }
            b' ' | b'\t' => {
                self.at += 1;
                self.at_word_start = true;
                return Ok(());
            }
            b'\n' => {
                self.separator(1);
                return self.heredoc_bodies();
            }
            b';' => {
                let ends_a_branch = matches!(self.byte(1), Some(b';' | b'&'));
                self.separator(1);
                if ends_a_branch {
                    self.separator(1);
                    if self.byte(0) == Some(b'&') && self.previous() == Some(b';') {
                        self.separator(1);
                    }
                    if let Some(case) = self.commands().cases.last_mut()
                        && case.awaits == Case::Body
                    {
                        case.awaits = Case::Pattern;
                    }
                }
                return Ok(());
            }
            b'&' | b'|' => {
                self.separator(1);
                return Ok(());
            }
            b'<' | b'>' if self.byte(1) == Some(b'(') => {
                self.word_starts();
                self.push(Inside::Commands(Commands::new(Opener::Substitution)), 2);
                return Ok(());
            }
            b'<' => return self.redirection(),
            b'>' => {
                self.at += 1;
                self.at_word_start = true;
                return Ok(());
            }
            b'(' => {
                self.open_parenthesis();
                return Ok(());
            }
            b')' => return self.close_parenthesis(),
            b'`' if self.commands().opener == Opener::Backtick => {
                self.check_ended()?;
                self.close(1, false);
                return Ok(());
            }
            _ => {}
        }
        if self.at_word_start && !(byte == b'\\' && self.byte(1) == Some(b'\n')) {
            let expects_a_command = self.commands().expects_a_command();
            self.word_starts();
            if expects_a_command && let Some(length) = self.subscript_opening() {
                self.push(Inside::Subscript { depth: 0 }, length);
                return Ok(());
            }
        }
        if self.at_regex() {
            self.push(Inside::Regex { depth: 0 }, 2);
            while matches!(self.byte(0), Some(b' ' | b'\t')) {
                self.at += 1;
            }
            return Ok(());
        }
        if !self.quote_or_expansion(byte)? {
            self.take(1);
        }
        Ok(())
    }

    fn subscript_opening(&self) -> Option<usize> {
        let rest = self.text.get(self.at..)?;
        let name = rest.find(|found: char| !(found.is_ascii_alphanumeric() || found == '_'))?;
        let is_a_name = name > 0 && !rest.starts_with(|first: char| first.is_ascii_digit());
        (is_a_name && rest.get(name..)?.starts_with('[')).then_some(name + 1)
    }

    fn at_regex(&mut self) -> bool {
        self.at_word_start
            && self.commands().test_from.is_some()
            && self.byte(0) == Some(b'=')
            && self.byte(1) == Some(b'~')
            && matches!(self.byte(2), Some(b' ' | b'\t'))
    }

    fn separator(&mut self, length: usize) {
        self.at += length;
        self.at_word_start = true;
        let commands = self.commands();
        commands.takes_keyword = commands.opener != Opener::Array;
    }

    fn comment(&mut self) {
        let line_end = self.line_end(self.at);
        let mut end = line_end;
        if self.is_in_backticks() {
            let mut at = self.at;
            while at < line_end {
                match self.byte_at(at) {
                    Some(b'\\') => at += 2,
                    Some(b'`') => {
                        end = at;
                        break;
                    }
                    _ => at += 1,
                }
            }
        }
        self.comments.push(self.at..end);
        self.at = end;
    }

    fn redirection(&mut self) -> Result<(), String> {
        let run = (0..3)
            .take_while(|ahead| self.byte(*ahead) == Some(b'<'))
            .count();
        let opened_at = self.at;
        self.at += run;
        self.at_word_start = true;
        if run != 2 {
            return Ok(());
        }
        let strips_tabs = self.byte(0) == Some(b'-');
        if strips_tabs {
            self.at += 1;
        }
        while matches!(self.byte(0), Some(b' ' | b'\t')) {
            self.at += 1;
        }
        let (word, is_quoted) = self.heredoc_word()?;
        self.at_word_start = false;
        self.heredocs.push(Heredoc {
            word,
            joins_continued_lines: !is_quoted,
            strips_tabs,
            opened_at,
        });
        Ok(())
    }

    fn heredoc_word(&mut self) -> Result<(Vec<u8>, bool), String> {
        let mut word = Vec::new();
        let mut is_quoted = false;
        let mut quote = None;
        let opened_at = self.at;
        while let Some(byte) = self.byte(0) {
            match (quote, byte) {
                (Some(open), _) if open == byte => quote = None,
                (None, b'$') if matches!(self.byte(1), Some(b'\'' | b'"')) => {}
                (None, b'\'' | b'"') => {
                    quote = Some(byte);
                    is_quoted = true;
                }
                (None, b'\\') => {
                    self.at += 1;
                    word.extend(self.byte(0));
                    is_quoted = true;
                }
                (
                    None,
                    b' ' | b'\t' | b'\n' | b';' | b'&' | b'|' | b'(' | b')' | b'<' | b'>' | b'`',
                ) => return Ok((word, is_quoted)),
                (Some(_) | None, _) => word.push(byte),
            }
            self.at += 1;
        }
        if quote.is_some() {
            return Err(self.unclosed("the quote of a here-document's word", opened_at));
        }
        Ok((word, is_quoted))
    }

    fn heredoc_bodies(&mut self) -> Result<(), String> {
        for heredoc in std::mem::take(&mut self.heredocs) {
            loop {
                if self.at >= self.text.len() {
                    return Err(self.unclosed("a here-document", heredoc.opened_at));
                }
                let line = self.body_line(heredoc.joins_continued_lines);
                let tabs = if heredoc.strips_tabs {
                    line.iter().take_while(|byte| **byte == b'\t').count()
                } else {
                    0
                };
                if line.get(tabs..) == Some(heredoc.word.as_slice()) {
                    break;
                }
            }
        }
        Ok(())
    }

    fn body_line(&mut self, joins_continued_lines: bool) -> Vec<u8> {
        let mut line = Vec::new();
        loop {
            let end = self.line_end(self.at);
            let part = self.text.as_bytes().get(self.at..end).unwrap_or_default();
            self.at = (end + 1).min(self.text.len());
            line.extend_from_slice(part);
            let backslashes = part.iter().rev().take_while(|byte| **byte == b'\\').count();
            if !joins_continued_lines || backslashes % 2 == 0 || self.at >= self.text.len() {
                return line;
            }
            line.pop();
        }
    }

    fn open_parenthesis(&mut self) {
        let previous = self.previous().filter(|_| !self.at_word_start);
        let test_from = self.commands().test_from;
        if self.at_word_start
            && test_from.is_none()
            && self.byte(1) == Some(b'(')
            && self.is_arithmetic(self.at + 2)
        {
            let command = Inside::Arithmetic {
                depth: 0,
                is_command: true,
            };
            self.push(command, 2);
            return;
        }
        let at_word_start = self.at_word_start;
        let negates = previous == Some(b'!') && self.commands().expects_a_command();
        let opens_a_pattern = self
            .commands()
            .cases
            .last()
            .is_some_and(|case| case.awaits == Case::Pattern);
        if at_word_start && opens_a_pattern {
            self.at += 1;
        } else if previous == Some(b'=') {
            self.push(Inside::Commands(Commands::new(Opener::Array)), 1);
        } else if !negates && matches!(previous, Some(b'@' | b'?' | b'*' | b'+' | b'!')) {
            self.push(Inside::Glob { depth: 0 }, 1);
        } else {
            let mut commands = Commands::new(Opener::Subshell);
            commands.test_from = test_from;
            self.push(Inside::Commands(commands), 1);
        }
    }

    fn close_parenthesis(&mut self) -> Result<(), String> {
        let commands = self.commands();
        if let Some(case) = commands.cases.last_mut()
            && case.awaits == Case::Pattern
        {
            case.awaits = Case::Body;
            self.separator(1);
            return Ok(());
        }
        match commands.opener {
            Opener::File | Opener::Backtick => Err(self.lost("a `)`", self.at, "closes nothing")),
            Opener::Subshell => {
                self.check_ended()?;
                self.close(1, true);
                let commands = self.commands();
                commands.takes_keyword = commands.opener != Opener::Array;
                Ok(())
            }
            Opener::Substitution | Opener::Array => {
                self.check_ended()?;
                self.close(1, false);
                Ok(())
            }
        }
    }

    fn check_ended(&mut self) -> Result<(), String> {
        let commands = self.commands();
        let test_from = commands
            .test_from
            .filter(|_| commands.opener != Opener::Subshell);
        let case_from = commands.cases.last().map(|case| case.opened_at);
        match (case_from, test_from) {
            (Some(at), _) => Err(self.lost("a `case`", at, "has no `esac`")),
            (None, Some(at)) => Err(self.lost("a `[[`", at, "has no `]]`")),
            (None, None) => Ok(()),
        }
    }

    fn word_starts(&mut self) {
        let opened_at = self.at;
        let word = self.plain_word();
        let word = word.as_deref().unwrap_or_default();
        let commands = self.commands();
        if commands.test_from.is_some() {
            if word == "]]" {
                commands.test_from = None;
            }
            return;
        }
        if let Some(case) = commands.cases.last_mut() {
            match case.awaits {
                Case::Subject => {
                    case.awaits = Case::In;
                    return;
                }
                Case::In => {
                    if word == "in" {
                        case.awaits = Case::Pattern;
                    }
                    return;
                }
                Case::Pattern => {
                    if word == "esac" {
                        commands.cases.pop();
                        commands.takes_keyword = false;
                    }
                    return;
                }
                Case::Body => {}
            }
        }
        if !commands.takes_keyword {
            return;
        }
        match word {
            "case" => commands.cases.push(OpenCase {
                awaits: Case::Subject,
                opened_at,
            }),
            "esac" => {
                commands.cases.pop();
                commands.takes_keyword = false;
            }
            "[[" => {
                commands.test_from = Some(opened_at);
                commands.takes_keyword = false;
            }
            "if" | "then" | "else" | "elif" | "do" | "while" | "until" | "!" | "{" | "}"
            | "time" | "fi" | "done" => {}
            _ => commands.takes_keyword = false,
        }
    }

    fn plain_word(&self) -> Option<String> {
        let rest = self.text.get(self.at..)?;
        let end = rest
            .find(|found: char| " \t\n;&|()<>'\"\\$`".contains(found))
            .unwrap_or(rest.len());
        let ends = rest.get(end..)?.chars().next().is_none_or(|found| {
            !"'\"\\$`".contains(found) || found == '`' && self.is_in_backticks()
        });
        ends.then(|| rest.get(..end).map(str::to_owned)).flatten()
    }

    fn finish(&mut self) -> Result<(), String> {
        if let Some(frame) = self.frames.last() {
            let what = match &frame.inside {
                Inside::Commands(commands) => match commands.opener {
                    Opener::File | Opener::Subshell => "a `(`",
                    Opener::Substitution => "a `$(`",
                    Opener::Array => "an array's `(`",
                    Opener::Backtick => "a backtick",
                },
                Inside::DoubleQuotes => "a double quote",
                Inside::Parameter { .. } => "a `${`",
                Inside::Arithmetic { .. } => "a `((`",
                Inside::Subscript { .. } => "a `[`",
                Inside::Glob { .. } => "a pattern's `(`",
                Inside::Regex { .. } => "a `=~`",
            };
            return Err(self.unclosed(what, frame.opened_at));
        }
        if let Some(heredoc) = self.heredocs.first() {
            return Err(self.unclosed("a here-document", heredoc.opened_at));
        }
        self.check_ended()
    }

    fn unclosed(&self, what: &str, at: usize) -> String {
        self.lost(what, at, "has no end")
    }

    fn lost(&self, what: &str, at: usize, why: &str) -> String {
        format!("{what} on line {} {why}", self.line_of(at))
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;
    use std::io::{Seek, Write};
    use std::process::{Command, Stdio};

    use super::{Reader, comments, names_no_bash};

    fn comments_read(script: &str) -> Vec<&str> {
        comments(script)
            .comments
            .into_iter()
            .map(|range| script.get(range).expect("a comment inside the script"))
            .collect()
    }

    #[test]
    fn a_hash_is_a_comment_exactly_where_bash_reads_one() {
        let cases: &[(&str, &[&str])] = &[
            ("echo hi # a\n", &["# a"]),
            ("echo a#b $# ${#x} ${x#y} ${x##*/} $((16#ff))\n", &[]),
            ("echo '# a' \"# b\" $'# c\\' # d' \"$(echo '#')\"\n", &[]),
            ("x='one\n# two\n'\ny=\"one\n# two\n\"\n", &[]),
            ("echo a;# b\n", &["# b"]),
            ("(echo a)# b\n", &["# b"]),
            ("(# b\necho a)\n", &["# b"]),
            ("true &# b\n", &["# b"]),
            ("true |# b\ncat\n", &["# b"]),
            ("echo a \\\n# b\n", &["# b"]),
            ("echo a\\\n# b\n", &[]),
            ("echo \\# b\n", &[]),
            ("cat <<EOF\n# a\nEOF\n# b\n", &["# b"]),
            ("cat <<'E F'\n# a $(\nE F\n# b\n", &["# b"]),
            ("cat <<-EOF # x\n\t# a\n\tEOF\n# b\n", &["# x", "# b"]),
            ("cat <<A <<B # x\n# a\nA\n# b\nB\n# c\n", &["# x", "# c"]),
            ("cat <<\\EOF\n# a ' \"\nEOF\n# b\n", &["# b"]),
            ("x=$(cat <<EOF\n# a )\nEOF\n) # b\n", &["# b"]),
            ("echo \"<<EOF\"\n# b\n", &["# b"]),
            ("x=\"$(cat <<'EOF'\n# a \"\nEOF\n)\" # b\n", &["# b"]),
            (
                "cat <<EOF | sed s/a/b/ # x\n# a\nEOF\n# b\n",
                &["# x", "# b"],
            ),
            ("cat <<EOF # a ' x\n# a\nEOF\n", &["# a ' x"]),
            ("cat <<EOF\n${x:-# a}\nEOF\n", &[]),
            ("cat <<<EOF # a\n# b\n", &["# a", "# b"]),
            (
                "echo $((1 << 2)) # a\n(( x = 1 << 2 )) # b\n# c\n",
                &["# a", "# b", "# c"],
            ),
            ("x=$(echo a # b )\n) # c\n", &["# b )", "# c"]),
            ("echo $(echo a)#b\n", &[]),
            (
                "x=$(case a in a) echo b ;; # c\n(d) echo e ;; esac) # f\n",
                &["# c", "# f"],
            ),
            (
                "x=$(\ncase a in\n  a | b) echo ;; # c )\n  *) echo ;;\nesac\n) # f\n",
                &["# c )", "# f"],
            ),
            (
                "x=$((echo a) | cat) # b\ny=$( (echo a) ) # c\n",
                &["# b", "# c"],
            ),
            ("x=`echo a` # b\n", &["# b"]),
            ("x=`case a in a) echo;; esac` # b\n", &["# b"]),
            ("echo `echo a # b` c\n", &["# b"]),
            ("x=`\n# a\necho a\n`\n", &["# a"]),
            ("case in in in) echo in ;; esac # a\n", &["# a"]),
            ("echo case # a\nx=$(echo case) # b\n", &["# a", "# b"]),
            (
                "case a in a) echo ;& # x\nb) echo ;;& # y\nc) ;; esac # z\n",
                &["# x", "# y", "# z"],
            ),
            ("case $x in \\#*) echo ;; '#') echo ;; esac # a\n", &["# a"]),
            ("x=$(case a in a) echo b\nesac) # c\n", &["# c"]),
            (
                "x=$(case a in a) case b in b) echo ;; esac ;; esac) # c\n",
                &["# c"],
            ),
            (
                "x=$(if true; then case a in a) echo ;; esac; fi) # c\n",
                &["# c"],
            ),
            (
                "f() case $1 in a) echo ;; esac # c\nx=$(f() { case a in a) echo ;; esac; }; f) # d\n",
                &["# c", "# d"],
            ),
            ("[[ $x =~ ^(#|a b)$ ]] # a\n", &["# a"]),
            ("[[ $x =~ ^\"# a\"[#]$ && $y == *#* ]] # a\n", &["# a"]),
            ("[[ ( $x =~ a ) || -n $y ]] # a\n", &["# a"]),
            (
                "if [[ $x =~ a &&\n  $y == b ]]; then # a\n  :\nfi\n",
                &["# a"],
            ),
            (
                "[[ $x =~ $re ]] # a\n[[ $x =~ ${re#a} ]] # b\n",
                &["# a", "# b"],
            ),
            ("[[ -n $x && # a\n  -n $y ]] # b\n", &["# a", "# b"]),
            (
                "[[ (-n $x && $x =~ ^[0-9]+$) || $x == @(a|#b) ]] # b\n",
                &["# b"],
            ),
            ("shopt -s extglob\n[[ $x == @(# a|b) ]] # c\n", &["# c"]),
            (
                "a=(one # a\n  '# b' two#c\n  # d\n) # e\n",
                &["# a", "# d", "# e"],
            ),
            (
                "a+=(case in) # e\ndeclare -A m=([a]=b [c d]=\"#e\") # f\n",
                &["# e", "# f"],
            ),
            ("a[1]=(b) # c\n", &["# c"]),
            (
                "echo \"${x:-'it' # a}\" # b\necho ${x:-'}'} # c\n",
                &["# b", "# c"],
            ),
            (
                "echo \"${x//\\'/}\" \"${x%'}'}\" \"${x#\\}}\" # c\n",
                &["# c"],
            ),
            (
                "echo \"${x[$i]//'}'/\\\"}\" \"${!x#'}'}\" \"${x[@]%'}'}\" # c\n",
                &["# c"],
            ),
            (
                "echo \"${x:-${y:-'it}'s}}\" \"${x:-\"a b\"}\" # c\n",
                &["# c"],
            ),
            (
                "echo ${#} ${##} ${#?} $#x \"${@: -1}\" ${*#a} # c\n",
                &["# c"],
            ),
            ("echo ${x:-a # b} # c\n", &["# c"]),
            ("echo \"${x:-$'a'}\" \"${x+\"it's\"}\" # c\n", &["# c"]),
            ("cat <(echo a # b\n) >(cat) # c\n", &["# b", "# c"]),
            (
                "echo a >&2 # b\necho a &>/dev/null # c\necho a >|f # d\n",
                &["# b", "# c", "# d"],
            ),
            ("exec {fd}<>\"$f\" # a\nexec {fd}>&- # b\n", &["# a", "# b"]),
            (
                "f() { # a\n  :\n} # b\nfunction g { :; } # c\nfunction h() { :; } # d\n",
                &["# a", "# b", "# c", "# d"],
            ),
            (
                "for ((i = 0; i < 1; i++)); do # a\n  :\ndone # b\n",
                &["# a", "# b"],
            ),
            ("for case in a b; do echo $case; done # b\n", &["# b"]),
            (
                "((x = 10#$y >> 22)) # a\necho $(((10#$y >> 22) / 1000)) # b\n",
                &["# a", "# b"],
            ),
            ("echo $(( 10 # 3 )) # b\n", &["# b"]),
            (
                "if ((n > 1)) || ((10#$x < 1)); then # a\n  :\nfi\n",
                &["# a"],
            ),
            ("echo $[1 << 2] $[a[1]] # b\n", &["# b"]),
            ("echo \"cost $\" a$ # b\n", &["# b"]),
            ("echo $\"# a\" # b\n", &["# b"]),
            ("echo a # b\r\n# c\r\n", &["# b\r", "# c\r"]),
            ("echo a\t# b\n", &["# b"]),
            ("# last", &["# last"]),
            ("", &[]),
            ("echo \u{e9} # \u{e9}\n\u{a0}# not\n", &["# \u{e9}"]),
            ("{ # a\n  echo {a,b}#c\n} # b\n", &["# a", "# b"]),
            (
                "! true # a\nif ! [[ -n $x ]]; then :; fi # b\n",
                &["# a", "# b"],
            ),
            ("coproc { cat; } # a\n", &["# a"]),
            (
                "select x in a b; do case $x in a) break ;; esac; done # a\n",
                &["# a"],
            ),
            ("x=1 echo case $(echo esac) # a\n", &["# a"]),
            ("time case a in a) : ;; esac # a\n", &["# a"]),
            ("x=$(>/dev/null echo a) # b\n", &["# b"]),
            (
                "# it's a \"quote\n# (another `\necho a\n",
                &["# it's a \"quote", "# (another `"],
            ),
            (
                "x=$(\n  # it's (one\n  echo a\n) # b\n",
                &["# it's (one", "# b"],
            ),
            (
                "x=\"$(\n  # it's \"one\"\n  echo a\n)\" # b\n",
                &["# it's \"one\"", "# b"],
            ),
            (
                "echo \"a $(echo \"b # c $(echo \"d\")\") # e\" # f\n",
                &["# f"],
            ),
            ("echo \"${x:+$(echo 'a}')}\" # b\n", &["# b"]),
            ("echo \"${x:$((1 + ${#y})):2}\" # b\n", &["# b"]),
            ("#!/bin/bash\n# a\n", &["# a"]),
            ("\n#!/bin/bash\n", &["#!/bin/bash"]),
            (
                "case x in\n  # a\n  (y) ;; # b\n  # c)\n  z) ;;\nesac # d\n",
                &["# a", "# b", "# c)", "# d"],
            ),
            (
                "(\n  case x in\n    y) ;; # b\n  esac\n) # d\n",
                &["# b", "# d"],
            ),
            (
                "while read -r x; do case $x in a) ;; esac; done < <(echo a) # b\n",
                &["# b"],
            ),
            (
                "x=$([[ -n a ]] && case a in a) echo ;; esac) # b\n",
                &["# b"],
            ),
            ("diff <(a) <(b) # c\nx=$( <f ) # d\n", &["# c", "# d"]),
            ("#!/bin/sh\necho \"${x:-it's}\" # don't\n", &["# don't"]),
            (
                "#!/bin/sh\necho \"${x:-it's}\" # a\necho \"${y:-it's}\" # b\n",
                &["# a", "# b"],
            ),
            (
                "#!/bin/sh\necho \"${x%'}'}\" \"${x##*'\"'}\" ${x:-'}'} # a\n",
                &["# a"],
            ),
            (
                "#!/bin/sh\necho \"${x:-${y:-it's}}\" \"${#x}\" \"${#}\" \"$(echo 'a }')\" # a\n",
                &["# a"],
            ),
            ("echo \"${x:-'a\n# }\" b'}\" # c\n", &["# c"]),
            ("echo !# a\n", &[]),
            ("((x++))# a\n", &["# a"]),
            ("for ((;;))# a\ndo break; done\n", &["# a"]),
            ("echo $((1))# a\n", &[]),
            ("[[ ((1 == 1 # a\n)) ]] # b\n", &["# a", "# b"]),
            ("cat <<EOF\nx \\\nEOF\n# d\nEOF\n# a\n", &["# a"]),
            ("cat <<EOF\nx \\\\\nEOF\n# a\n", &["# a"]),
            ("cat <<'EOF'\nx \\\nEOF\n# a\n", &["# a"]),
            ("cat <<\\EOF\nx \\\nEOF\n# a\n", &["# a"]),
            ("cat <<EOF\nEO\\\nF\n# a\n", &["# a"]),
            ("cat <<-EOF\n\t\\\n\tEOF\n# a\n", &["# a"]),
            ("echo $$'\\' # a\n", &["# a"]),
            ("echo $${ # a\n", &["# a"]),
            ("echo \"$$(\" $$[ # a\n", &["# a"]),
            ("cat <<$'EOF'\n# d\nEOF\n# a\n", &["# a"]),
            ("cat <<$\"EOF\"\n# d\nEOF\n# a\n", &["# a"]),
            ("cat <<E$'O'F\n# d\nEOF\n# a\n", &["# a"]),
            ("cat <<$E\n# d\n$E\n# a\n", &["# a"]),
            ("a[1<<2]=3 # a\n", &["# a"]),
            ("a[ # d ]=1 # a\n", &["# a"]),
            ("if _a9[ # d\n]+=1; then :; fi # a\n", &["# a"]),
            ("echo a[ # a\n", &["# a"]),
            ("9a[ # a\n", &["# a"]),
            ("case a[ in *) ;; esac # a\n", &["# a"]),
            ("if !(# a\ntrue); then :; fi # b\n", &["# a", "# b"]),
            ("!(# a\ntrue) # b\n", &["# a", "# b"]),
            ("case x in !(# d)) ;; esac # a\n", &["# a"]),
            ("echo x!(# d) # a\n", &["# a"]),
        ];

        for (script, expected) in cases {
            let read = comments(script);

            assert_eq!(read.unreadable, None, "{script:?}");
            assert_eq!(comments_read(script), *expected, "{script:?}");
        }
    }

    #[test]
    fn a_script_it_cannot_follow_is_refused_with_what_and_where() {
        let cases = [
            (":\necho 'open\n", "a single quote on line 2 has no end"),
            (":\necho \"open\n", "a double quote on line 2 has no end"),
            ("x=$(echo\n", "a `$(` on line 1 has no end"),
            ("echo ${x\n", "a `${` on line 1 has no end"),
            (
                ":\n:\ncase a in a) echo ;;\n",
                "a `case` on line 3 has no `esac`",
            ),
            ("[[ -n a\n", "a `[[` on line 1 has no `]]`"),
            ("cat <<EOF\nbody\n", "a here-document on line 1 has no end"),
            (":\necho a )\n", "a `)` on line 2 closes nothing"),
            (":\na[1 # b\n", "a `[` on line 2 has no end"),
            (
                "x=${ echo a; } # b\n",
                "the `${ command; }` on line 1 is a form it does not read",
            ),
        ];

        for (script, why) in cases {
            assert_eq!(
                comments(script).unreadable.as_deref(),
                Some(why),
                "{script:?}"
            );
        }
    }

    #[test]
    #[ignore = "compares the scripts listed in the file COMMENT_CHECK_SCRIPTS names with bash's parse, by hand"]
    fn agrees_with_bash_on_named_scripts() {
        let list = std::env::var("COMMENT_CHECK_SCRIPTS")
            .expect("COMMENT_CHECK_SCRIPTS names a file that lists the scripts");
        let list = std::fs::read_to_string(list).expect("read the list");
        let paths: Vec<&str> = list.lines().filter(|line| !line.is_empty()).collect();
        assert!(!paths.is_empty(), "the list names no script");

        let differences: Vec<String> = paths.into_iter().flat_map(differences_from_bash).collect();

        assert!(differences.is_empty(), "{}", differences.join("\n"));
    }

    type Place = (usize, usize);

    fn differences_from_bash(path: &str) -> Vec<String> {
        let text = std::fs::read_to_string(path).expect(path);
        let (marked, candidates) = with_a_marker_after_each_hash(&text);
        let (kept, refusal) = as_bash_prints(&marked, names_no_bash(&text));
        let mut lines_with_a_comment = BTreeSet::new();
        let by_bash: BTreeSet<Place> = candidates
            .iter()
            .enumerate()
            .filter(|(number, _)| !kept.contains(&format!("ZQ{number}QZ")))
            .filter(|(_, (line, _))| lines_with_a_comment.insert(*line))
            .map(|(_, place)| *place)
            .collect();
        let by_reader = comments_outside_backticks(&text);

        let mut differences: Vec<String> = refusal
            .map(|why| format!("{path}: bash refuses it: {why}"))
            .into_iter()
            .collect();
        differences.extend(
            comments(&text)
                .unreadable
                .map(|why| format!("{path}: the reader refuses it: {why}")),
        );
        differences.extend(
            by_bash
                .difference(&by_reader)
                .map(|(line, column)| format!("{path}:{line}:{column}: a comment lost")),
        );
        differences.extend(
            by_reader
                .difference(&by_bash)
                .map(|(line, column)| format!("{path}:{line}:{column}: a comment made up")),
        );
        differences
    }

    fn with_a_marker_after_each_hash(text: &str) -> (String, Vec<Place>) {
        let code_from = comments(text).code_from;
        let mut marked = String::new();
        let mut candidates = Vec::new();
        let mut line_from = 0;
        for (index, line) in text.split_inclusive('\n').enumerate() {
            let mut copied = 0;
            for (column, _) in line.match_indices('#') {
                let opens = line
                    .get(..column)
                    .and_then(|before| before.chars().next_back())
                    .is_none_or(|before| before.is_whitespace() || ";&|()`<>".contains(before));
                if !opens || line_from + column < code_from {
                    continue;
                }
                marked.push_str(line.get(copied..=column).expect("up to the hash"));
                marked.push_str(&format!("ZQ{}QZ", candidates.len()));
                candidates.push((index + 1, column));
                copied = column + 1;
            }
            marked.push_str(line.get(copied..).expect("after the last hash"));
            line_from += line.len();
        }
        (marked, candidates)
    }

    fn as_bash_prints(script: &str, as_sh: bool) -> (String, Option<String>) {
        let mut file = tempfile::tempfile().expect("a temporary file");
        file.write_all(script.as_bytes()).expect("write the script");
        file.rewind().expect("rewind the script");
        let mut bash = Command::new("bash");
        if as_sh {
            bash.arg("--posix");
        }
        let output = bash
            .args(["--norc", "--pretty-print", "/dev/stdin"])
            .stdin(Stdio::from(file))
            .output()
            .expect("run bash");
        let refusal = (!output.status.success())
            .then(|| String::from_utf8_lossy(&output.stderr).trim().to_owned());
        (
            String::from_utf8_lossy(&output.stdout).into_owned(),
            refusal,
        )
    }

    fn comments_outside_backticks(text: &str) -> BTreeSet<Place> {
        let mut reader = Reader::new(text);
        let mut places = BTreeSet::new();
        while let Some(byte) = reader.byte(0) {
            let found = reader.comments.len();
            if reader.step(byte).is_err() {
                break;
            }
            if reader.is_in_backticks() {
                continue;
            }
            for comment in reader.comments.iter().skip(found) {
                let before = text.get(..comment.start).expect("the text before it");
                let line = 1 + before.matches('\n').count();
                let column = comment.start - before.rfind('\n').map_or(0, |newline| newline + 1);
                places.insert((line, column));
            }
        }
        places
    }
}
