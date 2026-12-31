use std::collections::BTreeMap;
use std::ops::Range;

pub(crate) struct ShellComments {
    pub(crate) code_from: usize,
    pub(crate) comments: Vec<Range<usize>>,
    pub(crate) unreadable: Option<String>,
}

pub(crate) fn comments(text: &str) -> ShellComments {
    let mut reader = ShellReader::new(text);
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
    ParenthesizedPattern,
    Body,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Place {
    Command,
    AfterTime,
    Name,
    CoprocName,
    CoprocCommand,
    Assignments,
    Redirections,
    Target,
    Arguments,
}

struct Commands {
    opener: Opener,
    place: Place,
    test_from: Option<usize>,
    cases: Vec<OpenCase>,
}

struct OpenCase {
    awaits: Case,
    opened_at: usize,
}

impl Commands {
    fn new(opener: Opener) -> Self {
        let mut commands = Self {
            opener,
            place: Place::Command,
            test_from: None,
            cases: Vec::new(),
        };
        commands.starts_a_command();
        commands
    }

    fn starts_a_command(&mut self) {
        self.place = if self.opener == Opener::Array {
            Place::Arguments
        } else {
            Place::Command
        };
    }

    fn is_outside_a_test_and_a_pattern(&self) -> bool {
        self.test_from.is_none()
            && self
                .cases
                .last()
                .is_none_or(|case| case.awaits == Case::Body)
    }

    fn expects_a_command(&self) -> bool {
        match self.place {
            Place::Command | Place::AfterTime | Place::CoprocName => {
                self.is_outside_a_test_and_a_pattern()
            }
            Place::Name
            | Place::CoprocCommand
            | Place::Assignments
            | Place::Redirections
            | Place::Target
            | Place::Arguments => false,
        }
    }

    fn takes_an_assignment(&self) -> bool {
        match self.place {
            Place::Command
            | Place::AfterTime
            | Place::CoprocName
            | Place::CoprocCommand
            | Place::Assignments
            | Place::Redirections => self.is_outside_a_test_and_a_pattern(),
            Place::Name | Place::Target | Place::Arguments => false,
        }
    }

    fn redirects(&mut self, takes_the_next_word: bool) {
        if self.test_from.is_some() {
            return;
        }
        self.place = match self.place {
            Place::Command
            | Place::AfterTime
            | Place::CoprocName
            | Place::Redirections
            | Place::Target => {
                if takes_the_next_word {
                    Place::Target
                } else {
                    Place::Redirections
                }
            }
            Place::Name | Place::CoprocCommand | Place::Assignments | Place::Arguments => {
                Place::Arguments
            }
        };
    }
}

enum Inside {
    Commands(Commands),
    DoubleQuotes,
    Parameter {
        quotes: bool,
        takes_a_pattern: bool,
    },
    Arithmetic {
        depth: usize,
        is_command: bool,
    },
    Subscript {
        depth: usize,
        names_a_variable: bool,
    },
    Glob {
        depth: usize,
    },
    Regex {
        depth: usize,
    },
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
    depth: usize,
}

enum BodyEnd {
    Line,
    Parenthesis,
}

fn names_no_bash(text: &str) -> bool {
    text.starts_with("#!")
        && text
            .lines()
            .next()
            .is_some_and(|line| !line.contains("bash"))
}

fn is_of_a_name(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || byte == b'_'
}

fn name_length(text: &str) -> Option<usize> {
    let length = text.bytes().position(|byte| !is_of_a_name(byte))?;
    (length > 0 && !text.starts_with(|first: char| first.is_ascii_digit())).then_some(length)
}

struct ShellReader<'text> {
    text: &'text str,
    quotes_as_sh: bool,
    at: usize,
    at_word_start: bool,
    frames: Vec<Frame>,
    bottom: Commands,
    heredocs: Vec<Heredoc>,
    arithmetic_from: BTreeMap<usize, bool>,
    comments: Vec<Range<usize>>,
}

impl<'text> ShellReader<'text> {
    fn new(text: &'text str) -> Self {
        let mut reader = Self {
            text,
            quotes_as_sh: names_no_bash(text),
            at: 0,
            at_word_start: true,
            frames: Vec::new(),
            bottom: Commands::new(Opener::File),
            heredocs: Vec::new(),
            arithmetic_from: BTreeMap::new(),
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

    fn rest(&self) -> &'text str {
        self.text.get(self.at..).unwrap_or_default()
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

    fn close_substitution(&mut self) -> Result<(), String> {
        self.check_ended()?;
        let depth = self.depth();
        if let Some(heredoc) = self.heredocs.iter().find(|heredoc| heredoc.depth == depth) {
            return Err(self.lost(
                "a here-document",
                heredoc.opened_at,
                "is in a substitution that closes before its body, a form it does not read",
            ));
        }
        self.close(1, false);
        Ok(())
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
            Inside::Subscript {
                depth,
                names_a_variable,
            } => match (byte, *depth) {
                (b'[', _) => *depth += 1,
                (b']', 0) => {
                    let names_a_variable = *names_a_variable;
                    self.close(1, false);
                    let rest = self.rest();
                    if names_a_variable && !(rest.starts_with('=') || rest.starts_with("+=")) {
                        self.commands().place = Place::Arguments;
                    }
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
                Inside::DoubleQuotes | Inside::Parameter { quotes: false, .. }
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
                    return Err(self.lost(
                        "a backtick",
                        self.at,
                        "comes while a quote, a parenthesis or an expansion in its backticks is open: write `$( )` in place of the backticks",
                    ));
                }
                self.refuse_a_backslash_in_backticks()?;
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
            (b'$', Some(b'[')) => {
                let expansion = Inside::Subscript {
                    depth: 0,
                    names_a_variable: false,
                };
                self.push(expansion, 2);
            }
            (b'$', Some(b'{')) => self.parameter()?,
            _ => return Ok(false),
        }
        Ok(true)
    }

    fn refuse_a_backslash_in_backticks(&self) -> Result<(), String> {
        let from = self.at + 1;
        let backslash = self
            .text
            .bytes()
            .skip(from)
            .take_while(|byte| *byte != b'`')
            .position(|byte| byte == b'\\');
        match backslash {
            Some(length) => Err(self.lost(
                "a backslash in backticks",
                from + length,
                "is a form it does not read: write `$( )` in place of the backticks",
            )),
            None => Ok(()),
        }
    }

    fn close_backtick(&mut self) -> Result<(), String> {
        let opened_at = self.frames.last().map_or(0, |frame| frame.opened_at);
        let first_closing = self
            .text
            .bytes()
            .skip(opened_at + 1)
            .position(|byte| byte == b'`')
            .map(|length| opened_at + 1 + length);
        if first_closing != Some(self.at) {
            return Err(self.lost(
                "a backtick",
                opened_at,
                "opens a substitution whose first closing backtick is in a quote or a here-document's body, a form it does not read: write `$( )` in place of the backticks",
            ));
        }
        self.close_substitution()
    }

    fn opened_by(&self, opener: Opener) -> usize {
        self.frames
            .iter()
            .filter(|frame| {
                matches!(&frame.inside, Inside::Commands(commands) if commands.opener == opener)
            })
            .count()
    }

    fn substitutions(&self) -> usize {
        self.opened_by(Opener::Substitution)
    }

    fn is_in_backticks(&self) -> bool {
        self.opened_by(Opener::Backtick) > 0
    }

    fn depth(&self) -> usize {
        self.substitutions() + self.opened_by(Opener::Backtick)
    }

    fn single_quotes(&mut self, opening: usize) -> Result<(), String> {
        let from = self.at + opening;
        let length = self
            .text
            .bytes()
            .skip(from)
            .position(|byte| byte == b'\'')
            .ok_or_else(|| self.unclosed("a single quote", self.at))?;
        self.refuse_a_substitution_in_quotes(from..from + length, false)?;
        self.take(opening + length + 1);
        Ok(())
    }

    fn escaped_quotes(&mut self) -> Result<(), String> {
        let from = self.at + 2;
        let mut at = from;
        let mut may_write_one = false;
        loop {
            match self.byte_at(at) {
                Some(b'\\') => {
                    may_write_one |= self.escape_may_write_a_substitution(at + 1);
                    at += 2;
                }
                Some(b'\'') => break,
                Some(_) => at += 1,
                None => return Err(self.unclosed("a `$'` quote", self.at)),
            }
        }
        self.refuse_a_substitution_in_quotes(from..at, may_write_one)?;
        self.take(at + 1 - self.at);
        Ok(())
    }

    fn escape_may_write_a_substitution(&self, at: usize) -> bool {
        let writes_a_number = matches!(self.byte_at(at), Some(b'x' | b'u' | b'U' | b'0'..=b'7'));
        let writes_a_control_character = matches!(
            (self.byte_at(at), self.byte_at(at + 1)),
            (Some(b'x'), Some(b'0' | b'1')) | (Some(b'0'), Some(b'0'..=b'3'))
        );
        writes_a_number && !writes_a_control_character
    }

    fn refuse_a_substitution_in_quotes(
        &self,
        quoted: Range<usize>,
        may_write_one: bool,
    ) -> Result<(), String> {
        const OPENINGS: [&str; 8] = ["`", "$(", "${ ", "${\t", "${\n", "${|", "${\\", "$\\"];
        let may_run = self.frames.last().is_some_and(|frame| match &frame.inside {
            Inside::Arithmetic { .. } | Inside::Subscript { .. } => true,
            Inside::Parameter {
                takes_a_pattern, ..
            } => !takes_a_pattern,
            Inside::Commands(_)
            | Inside::DoubleQuotes
            | Inside::Glob { .. }
            | Inside::Regex { .. } => false,
        });
        let holds_one = || {
            self.text
                .get(quoted)
                .is_some_and(|quoted| OPENINGS.iter().any(|opening| quoted.contains(opening)))
        };
        if may_run && (may_write_one || holds_one()) {
            return Err(self.lost(
                "a substitution between single quotes, or a `$'` escape that can write one,",
                self.at,
                "is in arithmetic, a subscript or a `${ }` that takes no pattern, where bash may run it, a form it does not read",
            ));
        }
        Ok(())
    }

    fn parameter(&mut self) -> Result<(), String> {
        if matches!(self.byte(2), Some(b' ' | b'\t' | b'\n' | b'|')) {
            return Err(self.lost("the `${ command; }`", self.at, "is a form it does not read"));
        }
        let takes_a_pattern = self.parameter_takes_a_pattern();
        let parameter = Inside::Parameter {
            quotes: !self.quotes_as_sh || !self.quotes_are_literal() || takes_a_pattern,
            takes_a_pattern,
        };
        self.push(parameter, 2);
        Ok(())
    }

    fn parameter_takes_a_pattern(&self) -> bool {
        let mut at = self.at + 2;
        if self.byte_at(at).is_some_and(is_of_a_name) {
            while self.byte_at(at).is_some_and(is_of_a_name) {
                at += 1;
            }
        } else {
            at += 1;
        }
        matches!(self.byte_at(at), Some(b'#' | b'%' | b'/'))
    }

    fn is_arithmetic(&mut self, from: usize) -> bool {
        if let Some(known) = self.arithmetic_from.get(&from) {
            return *known;
        }
        let mut open = vec![from];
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
                (None, b'(') => open.push(at),
                (None, b')') => {
                    let closes_twice = self.byte_at(at) == Some(b')');
                    if let Some(opened) = open.pop() {
                        self.arithmetic_from.insert(opened, closes_twice);
                    }
                    if open.is_empty() {
                        break;
                    }
                }
                (None, _) => {}
            }
        }
        self.arithmetic_from
            .extend(open.into_iter().map(|opened| (opened, false)));
        self.arithmetic_from.get(&from) == Some(&true)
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
            b'&' | b'|' if self.byte(1) == Some(b'&') => {
                self.separator(2);
                return Ok(());
            }
            b'&' if self.byte(1) == Some(b'>') => return self.redirection(),
            b'&' | b'|' => {
                self.separator(1);
                return Ok(());
            }
            b'<' | b'>' if self.byte(1) == Some(b'(') => {
                if self.at_word_start {
                    self.word_starts();
                }
                self.push(Inside::Commands(Commands::new(Opener::Substitution)), 2);
                return Ok(());
            }
            b'<' | b'>' => return self.redirection(),
            b'(' => {
                self.open_parenthesis();
                return Ok(());
            }
            b')' => return self.close_parenthesis(),
            b'`' if self.commands().opener == Opener::Backtick => return self.close_backtick(),
            _ => {}
        }
        if self.at_word_start && !(byte == b'\\' && self.byte(1) == Some(b'\n')) {
            let takes_an_assignment = self.commands().takes_an_assignment();
            let opens_an_element = byte == b'[' && self.commands().opener == Opener::Array;
            self.word_starts();
            if opens_an_element {
                let key = Inside::Subscript {
                    depth: 0,
                    names_a_variable: false,
                };
                self.push(key, 1);
                return Ok(());
            }
            if takes_an_assignment && let Some(length) = self.subscript_opening() {
                let subscript = Inside::Subscript {
                    depth: 0,
                    names_a_variable: true,
                };
                self.push(subscript, length);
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
        let rest = self.rest();
        let name = name_length(rest)?;
        rest.get(name..)?.starts_with('[').then_some(name + 1)
    }

    fn assigns(&self) -> bool {
        let rest = self.rest();
        name_length(rest)
            .and_then(|name| rest.get(name..))
            .is_some_and(|after| {
                after.starts_with('=') || after.starts_with("+=") || after.starts_with('[')
            })
    }

    fn names_a_descriptor(&self, word: &str) -> bool {
        let is_a_number = !word.is_empty() && word.bytes().all(|byte| byte.is_ascii_digit());
        let is_a_variable = word
            .strip_prefix('{')
            .and_then(|opened| opened.strip_suffix('}'))
            .is_some_and(|name| !name.is_empty() && name.bytes().all(is_of_a_name));
        (is_a_number || is_a_variable)
            && self
                .rest()
                .get(word.len()..)
                .is_some_and(|after| after.starts_with(['<', '>']) && after.get(1..2) != Some("("))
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
        self.commands().starts_a_command();
    }

    fn comment(&mut self) {
        let in_backticks = self.is_in_backticks();
        let mut end = self.at;
        while let Some(byte) = self.byte_at(end) {
            match byte {
                b'\n' => break,
                b'`' if in_backticks => break,
                _ => end += 1,
            }
        }
        self.comments.push(self.at..end);
        self.at = end;
    }

    fn redirection(&mut self) -> Result<(), String> {
        const LONGEST_FIRST: [&str; 11] = [
            "<<<", "<<", "<&", "<>", "<", "&>>", "&>", ">>", ">&", ">|", ">",
        ];
        let rest = self.rest();
        let operator = LONGEST_FIRST
            .into_iter()
            .find(|operator| rest.starts_with(operator))
            .unwrap_or("<");
        let is_a_heredoc = operator == "<<";
        let opened_at = self.at;
        self.at += operator.len();
        self.at_word_start = true;
        self.commands().redirects(!is_a_heredoc);
        if !is_a_heredoc {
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
            depth: self.depth(),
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
                (None | Some(b'"'), b'\\') if self.byte(1) == Some(b'\n') => self.at += 1,
                (Some(b'"'), b'\\') if matches!(self.byte(1), Some(b'"' | b'$' | b'`' | b'\\')) => {
                    self.at += 1;
                    word.extend(self.byte(0));
                }
                (None, b'$') if self.opens_a_quote_bash_decodes() => {
                    return Err(self.unread_heredoc_word(opened_at));
                }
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
                (None, b'$') if self.opens_an_expansion_a_word_cannot_hold() => {
                    return Err(self.unread_heredoc_word(opened_at));
                }
                (None, b'`') if !self.is_in_backticks() => {
                    return Err(self.unread_heredoc_word(opened_at));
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

    fn opens_a_quote_bash_decodes(&self) -> bool {
        self.rest().strip_prefix("$'").is_some_and(|quoted| {
            quoted
                .bytes()
                .find(|byte| b"'\\".contains(byte))
                .is_some_and(|byte| byte == b'\\')
        })
    }

    fn opens_an_expansion_a_word_cannot_hold(&self) -> bool {
        match self.byte(1) {
            Some(b'(') => true,
            Some(b'{') => !self
                .rest()
                .bytes()
                .find(|byte| b"} \t\n;&|()<>".contains(byte))
                .is_some_and(|byte| byte == b'}'),
            Some(_) | None => false,
        }
    }

    fn unread_heredoc_word(&self, at: usize) -> String {
        self.lost(
            "a here-document's word with a `${ }` that holds a blank or an operator, a `$(`, a backtick or a `$'` escape",
            at,
            "is a form it does not read",
        )
    }

    fn heredoc_bodies(&mut self) -> Result<(), String> {
        if self.heredocs.is_empty() {
            return Ok(());
        }
        let depth = self.depth();
        let (due, waiting): (Vec<Heredoc>, Vec<Heredoc>) = std::mem::take(&mut self.heredocs)
            .into_iter()
            .partition(|heredoc| heredoc.depth == depth);
        self.heredocs = waiting;
        let mut due = due.into_iter();
        for heredoc in due.by_ref() {
            match self.heredoc_body(&heredoc)? {
                BodyEnd::Line => {}
                BodyEnd::Parenthesis => break,
            }
        }
        self.heredocs.extend(due);
        Ok(())
    }

    fn heredoc_body(&mut self, heredoc: &Heredoc) -> Result<BodyEnd, String> {
        loop {
            if self.at >= self.text.len() {
                return Err(self.unclosed("a here-document", heredoc.opened_at));
            }
            let line_from = self.at;
            let line = self.body_line(heredoc.joins_continued_lines);
            let tabs = if heredoc.strips_tabs {
                line.iter().take_while(|byte| **byte == b'\t').count()
            } else {
                0
            };
            let after_the_tabs = line.get(tabs..).unwrap_or_default();
            if after_the_tabs == heredoc.word.as_slice() {
                return Ok(BodyEnd::Line);
            }
            if self.substitutions() > 0
                && !heredoc.word.is_empty()
                && after_the_tabs
                    .strip_prefix(heredoc.word.as_slice())
                    .is_some_and(|after| after.starts_with(b")"))
            {
                self.at = self.past(line_from, tabs + heredoc.word.len());
                return Ok(BodyEnd::Parenthesis);
            }
        }
    }

    fn past(&self, from: usize, bytes: usize) -> usize {
        let mut at = from;
        let mut left = bytes;
        while left > 0 {
            if self.byte_at(at) == Some(b'\\') && self.byte_at(at + 1) == Some(b'\n') {
                at += 2;
            } else {
                at += 1;
                left -= 1;
            }
        }
        at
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
        if at_word_start
            && let Some(case) = self.commands().cases.last_mut()
            && case.awaits == Case::Pattern
        {
            case.awaits = Case::ParenthesizedPattern;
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
            && (case.awaits == Case::Pattern || case.awaits == Case::ParenthesizedPattern)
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
                self.commands().starts_a_command();
                Ok(())
            }
            Opener::Substitution => self.close_substitution(),
            Opener::Array => {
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
        if self.names_a_descriptor(word) {
            return;
        }
        let assigns = self.assigns();
        let commands = self.commands();
        if commands.test_from.is_some() {
            if word == "]]" {
                commands.test_from = None;
                commands.place = Place::Command;
            }
            return;
        }
        if commands.place == Place::Target {
            commands.place = Place::Redirections;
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
                        commands.place = Place::Command;
                    }
                    return;
                }
                Case::ParenthesizedPattern => return,
                Case::Body => {}
            }
        }
        match commands.place {
            Place::Target | Place::Arguments => return,
            Place::Assignments | Place::Redirections => {
                commands.place = if assigns {
                    Place::Assignments
                } else {
                    Place::Arguments
                };
                return;
            }
            Place::Name => {
                commands.place = Place::Command;
                return;
            }
            Place::AfterTime if word == "-p" || word == "--" => return,
            Place::Command | Place::AfterTime | Place::CoprocName | Place::CoprocCommand => {}
        }
        commands.place = match word {
            "case" => {
                commands.cases.push(OpenCase {
                    awaits: Case::Subject,
                    opened_at,
                });
                Place::Arguments
            }
            "esac" => {
                commands.cases.pop();
                Place::Command
            }
            "[[" => {
                commands.test_from = Some(opened_at);
                Place::Arguments
            }
            "if" | "then" | "else" | "elif" | "do" | "while" | "until" | "!" | "{" | "}" | "fi"
            | "done" => Place::Command,
            "time" => Place::AfterTime,
            "for" | "function" | "select" => Place::Name,
            "coproc" => Place::CoprocName,
            _ if commands.place == Place::CoprocCommand => Place::Arguments,
            _ if assigns => Place::Assignments,
            _ if commands.place == Place::CoprocName => Place::CoprocCommand,
            _ => Place::Arguments,
        };
    }

    fn plain_word(&self) -> Option<String> {
        let mut word = String::new();
        let mut left = self.rest().chars();
        while let Some(found) = left.next() {
            match found {
                '\\' if left.as_str().starts_with('\n') => {
                    left.next();
                }
                '`' if self.is_in_backticks() => break,
                '\'' | '"' | '\\' | '$' | '`' => return None,
                ' ' | '\t' | '\n' | ';' | '&' | '|' | '(' | ')' | '<' | '>' => break,
                _ => word.push(found),
            }
        }
        Some(word)
    }

    fn finish(&mut self) -> Result<(), String> {
        if let Some(frame) = self.frames.last() {
            let what = match &frame.inside {
                Inside::Commands(commands) => match commands.opener {
                    Opener::File | Opener::Subshell => "a `(`",
                    Opener::Substitution => "a `$(`, `<(` or `>(`",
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
    use std::time::{Duration, Instant};

    use super::{ShellReader, comments, names_no_bash};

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
            ("x=`echo 'a # b' \"$y\" # c` # d\n", &["# c", "# d"]),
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
            (
                "declare -A m=(\n  [issue #12]=bug # a\n) # b\n",
                &["# a", "# b"],
            ),
            ("a=([1<<2]=3) # a\n", &["# a"]),
            ("a=([ab]* [c] x[d # a\n) # b\n", &["# a", "# b"]),
            ("a=(x [i #1]=1) # a\n", &["# a"]),
            ("x=1 m[issue #12]=bug # a\n", &["# a"]),
            (">f m[issue #12]=bug # a\n", &["# a"]),
            ("x+=1 y=\"a b\" z=$(a b) m[issue #12]=bug # a\n", &["# a"]),
            ("2>&1 {fd}>f &>>f >|f m[issue #12]=bug # a\n", &["# a"]),
            (
                "<<<w <>f > >(a) x=<(a) m[0]+=1 n[issue #12]=bug # a\n",
                &["# a"],
            ),
            ("<<E m[issue #12]=bug # a\nbody\nE\n", &["# a"]),
            ("coproc x=1 m[issue #12]=bug # a\n", &["# a"]),
            ("x=1 >f m[ # a\n", &["# a"]),
            ("x=1 2>&1 m[ # a\n", &["# a"]),
            (">f x=1 >g m[ # a\n", &["# a"]),
            ("m[0] n[ # a\n", &["# a"]),
            ("<(a) m[ # a\n", &["# a"]),
            ("echo >f m[ # a\n", &["# a"]),
            ("function f { case x in x) ;; esac; } # a\n", &["# a"]),
            ("coproc F { case x in x) ;; esac; } # a\n", &["# a"]),
            ("time -p -- case x in x) ;; esac # a\n", &["# a"]),
            ("time -p case x in x) ;; esac # a\n", &["# a"]),
            ("coproc case x in x) ;; esac # a\n", &["# a"]),
            ("function f case x in x) ;; esac # a\n", &["# a"]),
            ("for x do case $x in x) ;; esac; done # a\n", &["# a"]),
            ("x=$(case x in x) [[ a ]] esac) # a\n", &["# a"]),
            (
                "x=$(case x in x) case y in y) ;; esac esac) # a\n",
                &["# a"],
            ),
            ("x=$(case x in (esac) ;; (a|esac) ;; esac) # a\n", &["# a"]),
            ("ca\\\nse x i\\\nn x) ;; es\\\nac # a\n", &["# a"]),
            ("cat <<EO\\\nF\n# b\nEOF\n# a\n", &["# a"]),
            ("cat <<\"EO\\\nF\"\n# b\nEOF\n# a\n", &["# a"]),
            ("cat <<\"E\\\"F\"\n# b\nE\"F\n# a\n", &["# a"]),
            ("cat <<\"E\\$F\"\n# b\nE$F\n# a\n", &["# a"]),
            ("cat <<\"E\\`F\\\\G\\aH\"\n# b\nE`F\\G\\aH\n# a\n", &["# a"]),
            ("x=$(cat <<EOF\n# b\nEOF) # a\n", &["# a"]),
            ("x=$(\ncat <<-EOF\n\t# b\n\tEOF) # a\n", &["# a"]),
            ("x=$(cat <<EOF\n# b\nEO\\\nF) # a\n", &["# a"]),
            ("diff <(cat <<EOF\n# b\nEOF) f # a\n", &["# a"]),
            (
                "cat <<EOF; x=$(\necho # a\n)\n# b\nEOF\n# c\n",
                &["# a", "# c"],
            ),
            (
                "cat <<A; x=$(cat <<B\n# b\nB\n) # a\n# c\nA\n# d\n",
                &["# a", "# d"],
            ),
            ("cat <<EOF; (\n# b\nEOF\necho) # a\n", &["# a"]),
            ("cat <<EOF <(\n# a\n)\n# b\nEOF\n", &["# a"]),
            ("x=$(>|case echo) # a\n", &["# a"]),
            ("x=$(>&case echo) # a\n", &["# a"]),
            ("x=$(&>case echo) # a\n", &["# a"]),
            ("x=$(>|[[ echo) # a\n", &["# a"]),
            ("x=$(&>>case echo) # a\n", &["# a"]),
            ("select x do m[issue #12]=bug; done # a\n", &["# a"]),
            ("select x do case $x in x) ;; esac; done # a\n", &["# a"]),
            (
                "cat <<EOF; x=`\n# inside\n`\n# body\nEOF\necho a # after\n",
                &["# inside", "# after"],
            ),
            (
                "cat <<EOF; x=`\nEOF\n`\n# body\nEOF\necho a # after\n",
                &["# after"],
            ),
            ("echo \"${y:-'a # b'}\" # a\n", &["# a"]),
            ("echo \"${y:-$'a\\n\\\\x60 # b'}\" # a\n", &["# a"]),
            ("echo $((m['a # b'] + 1)) # a\n", &["# a"]),
            ("m['a # b']=1 # a\n", &["# a"]),
            (
                "echo ${y:+$'\\x04'$y} \"${y:-$'\\033[0m\\e'}\" # a\n",
                &["# a"],
            ),
            ("echo \"${s#'`'}\" \"${s//'$('/b}\" # a\n", &["# a"]),
            ("echo ${s%$'`# b\\x60'} # a\n", &["# a"]),
            (
                "echo '`# b`' $'$(# b)\\x60' \"$(echo '`# b')\" # a\n",
                &["# a"],
            ),
        ];

        for (script, expected) in cases {
            let read = comments(script);

            assert_eq!(read.unreadable, None, "{script:?}");
            assert_eq!(comments_read(script), *expected, "{script:?}");
        }
    }

    #[test]
    fn a_here_document_whose_substitution_closes_before_its_body_is_refused() {
        let cases = [
            "x=$(cat <<EOF) # a\n# b\n",
            "x=$(cat <<EOF) # a",
            "cat <<A; x=$(cat <<B)\n# one\nB\n# two\nA\necho d # d\n",
            "cat <<A; x=$(cat <<B)\n# one\nA\n# two\nB\necho d # d\n",
            "x=\"$(cat <<EOF)\n# one\nEOF\n# two\n\"\necho d # d\n",
            "x=`cat <<EOF`\n# c\necho `true`\ncat <<EOF\nb\nEOF\necho d # d\n",
            "x=$(cat <<EOF) `\n# body\nEOF\necho a # in\n` # c\necho d # d\n",
            "x=$(cat <<EOF) y=$(\n# body\nEOF\necho a # real\n) # c\necho d # d\n",
            "cat <<A; x=$(cat <<B) y=$(\n# b\nB\necho b # real\n) # e\n# a\nA\necho d # d\n",
            "diff <(cat <<EOF) <(\n# body\nEOF\necho a # real\n) # c\necho d # d\n",
            "tee >(cat <<EOF) >(\n# body\nEOF\necho a # real\n) # c\necho d # d\n",
            "echo \"$(cat <<EOF)\" \"$(\n# body\nEOF\necho a # real\n)\" # c\necho d # d\n",
            "x=$(cat <<A; echo $(cat <<B)\nb\nB\na\nA\n)",
            "x=$( (cat <<EOF) )\n# b\nEOF\n",
            "x=$(cat <<A <<B\n# a\nA)\n# b\nB\n",
        ];

        for script in cases {
            assert_eq!(
                comments(script).unreadable.as_deref(),
                Some(
                    "a here-document on line 1 is in a substitution that closes before its body, a form it does not read"
                ),
                "{script:?}"
            );
        }
    }

    #[test]
    fn a_backslash_in_backticks_is_refused() {
        let cases = [
            (
                "x=`echo a # b \\\nc; echo d # e`\n",
                "joins the second line to the first's comment",
            ),
            ("x=`echo \\$${x # y}`\n", "has the comment `# y}`"),
            ("x=`echo \\$\\\n{y:-a # b}`\n", "has no comment"),
            (
                "x=`echo \\`echo a # one\\`; echo b # two`\n",
                "has the comments `# one` and `# two`",
            ),
            ("x=`echo \\\\ # b`\n", "has no comment"),
            ("x=`echo \\${y:-a # b}`\n", "has no comment"),
            ("x=\"`echo \\\"a # b\\\"`\"\n", "has no comment"),
            ("x=`echo \\\"a # b\\\"`\n", "has the comment `# b\\\"`"),
            ("x=`echo \\$y # b`\n", "has the comment `# b`"),
        ];

        for (script, bash) in cases {
            assert_eq!(
                comments(script).unreadable.as_deref(),
                Some(
                    "a backslash in backticks on line 1 is a form it does not read: write `$( )` in place of the backticks"
                ),
                "{script:?}, where bash {bash}"
            );
        }
    }

    #[test]
    fn backticks_read_past_their_first_closing_backtick_are_refused() {
        let cases = [
            "x=`cat <<EOF\nbody`; y=`echo b # c\nEOF\n`\n",
            "x=`echo 'a` # b' `\n",
            "x=`echo $'a` # b' `\n",
            "x=`echo $(echo 'a` # b') `\n",
        ];

        for script in cases {
            assert_eq!(
                comments(script).unreadable.as_deref(),
                Some(
                    "a backtick on line 1 opens a substitution whose first closing backtick is in a quote or a here-document's body, a form it does not read: write `$( )` in place of the backticks"
                ),
                "{script:?}"
            );
        }
    }

    #[test]
    fn a_substitution_between_single_quotes_that_bash_may_run_is_refused() {
        let cases = [
            "echo \"${y:-'`echo k # c`'}\"\n",
            "echo \"${y:-'$(echo k # c\n)'}\"\n",
            "echo \"${y:-'${ echo k # c\n}'}\"\n",
            "echo \"${y:-'${| echo k # c\n}'}\"\n",
            "echo \"${y:-$'`echo k # c`'}\"\n",
            "echo \"${y:-$'$(echo k # c\n)'}\"\n",
            "echo \"${y:-$'${\\necho k # c\n}'}\"\n",
            "echo \"${y:-$'\\x60echo k # c\\x60'}\"\n",
            "echo \"${y:-$'\\140echo k # c\\140'}\"\n",
            "echo \"${y:-$'\\044(echo k # c\\n)'}\"\n",
            "echo \"${y:-$'\\x{60}echo k # c\\x{60}'}\"\n",
            "echo \"${y:-$'$\\x28echo k # c\\n)'}\"\n",
            "echo \"${y:-$'\\u0060echo k # c\\u0060'}\"\n",
            "echo \"${y:-$'\\U00000024(echo k # c\n)'}\"\n",
            "echo \"${y:-\"${z:-'`echo k # c`'}\"}\"\n",
            "echo \"$(echo ${y:-$'`echo k # c`'})\"\n",
            "echo \"${m[$'`echo k # c`']}\"\n",
            "echo \"${s/a/${y:-$'`echo k # c`'}}\"\n",
            "echo $(('`echo k # c`'))\n",
            "echo $(('$(echo k # c\n)'))\n",
            "echo $(($'`echo k # c`'))\n",
            "echo $['`echo k # c`']\n",
            "echo $((m['`echo k # c`'] + 1))\n",
            "echo $((${y:-'`echo k # c`'}))\n",
            "echo ${a['`echo k # c`']}\n",
            "echo ${s:'`echo k # c`'}\n",
            "echo ${s:0:'`echo k # c`'}\n",
            "((x = '`echo k # c`'))\n",
            "for ((i='`echo k # c`'; i<1; i++)); do :; done\n",
            "a['`echo k # c`']=1\n",
            "a['`echo k # c`']+=1\n",
            "a[${y:-'`echo k # c`'}]=1\n",
            "a=(['`echo k # c`']=1)\n",
        ];

        for script in cases {
            assert_eq!(
                comments(script).unreadable.as_deref(),
                Some(
                    "a substitution between single quotes, or a `$'` escape that can write one, on line 1 is in arithmetic, a subscript or a `${ }` that takes no pattern, where bash may run it, a form it does not read"
                ),
                "{script:?}"
            );
        }
    }

    #[test]
    fn a_comment_in_a_substitution_in_a_here_document_body_is_not_counted() {
        let script = "cat <<EOF\n$(echo a # b\n)\n`echo a # c`\nEOF\necho d # d\n";

        assert_eq!(comments(script).unreadable, None);
        assert_eq!(comments_read(script), ["# d"]);
    }

    #[test]
    fn a_script_it_cannot_follow_is_refused_with_what_and_where() {
        let cases = [
            (":\necho 'open\n", "a single quote on line 2 has no end"),
            (":\necho \"open\n", "a double quote on line 2 has no end"),
            ("x=$(echo\n", "a `$(`, `<(` or `>(` on line 1 has no end"),
            ("cat <(echo\n", "a `$(`, `<(` or `>(` on line 1 has no end"),
            (
                "x=`echo \"a`\n",
                "a backtick on line 1 comes while a quote, a parenthesis or an expansion in its backticks is open: write `$( )` in place of the backticks",
            ),
            (
                "x=`(echo a`\n",
                "a backtick on line 1 comes while a quote, a parenthesis or an expansion in its backticks is open: write `$( )` in place of the backticks",
            ),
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
            (
                "x=$(cat <<$(a b))\n# c\n",
                "a here-document's word with a `${ }` that holds a blank or an operator, a `$(`, a backtick or a `$'` escape on line 1 is a form it does not read",
            ),
            (
                "cat <<${x y}\n",
                "a here-document's word with a `${ }` that holds a blank or an operator, a `$(`, a backtick or a `$'` escape on line 1 is a form it does not read",
            ),
            (
                ":\ncat <<`a b`\n",
                "a here-document's word with a `${ }` that holds a blank or an operator, a `$(`, a backtick or a `$'` escape on line 2 is a form it does not read",
            ),
            ("a=([ x)\n", "a `[` on line 1 has no end"),
            (
                "cat <<$'E\\tF'\n# b\nE\\tF\n# a\n",
                "a here-document's word with a `${ }` that holds a blank or an operator, a `$(`, a backtick or a `$'` escape on line 1 is a form it does not read",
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
    fn what_nothing_closes_is_read_in_time_that_grows_with_its_length() {
        let scripts = [
            "(".repeat(40_000),
            "$((".repeat(40_000),
            format!("echo {}", "`#`".repeat(60_000)),
        ];

        for script in scripts {
            let started = Instant::now();

            comments(&script);

            let took = started.elapsed();
            assert!(
                took < Duration::from_secs(10),
                "{took:?} for {:?}",
                script.get(..12)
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
        let mut reader = ShellReader::new(text);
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
