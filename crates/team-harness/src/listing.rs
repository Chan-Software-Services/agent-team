use serde::Serialize;
use serde_json::Value;

const SHOWN_CHARACTERS: usize = 100;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionListing {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub state: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub session_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub started_at: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pid: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
}

impl SessionListing {
    #[must_use]
    pub fn from_value(value: &Value) -> Option<Self> {
        let object = value.as_object()?;
        let text = |key: &str| object.get(key).and_then(Value::as_str).map(str::to_owned);
        Some(Self {
            id: text("id"),
            name: text("name"),
            state: text("state"),
            session_id: text("sessionId"),
            started_at: object.get("startedAt").and_then(whole_number),
            pid: object
                .get("pid")
                .and_then(Value::as_u64)
                .and_then(|pid| u32::try_from(pid).ok()),
            cwd: text("cwd"),
            kind: text("kind"),
            status: text("status"),
        })
    }

    #[must_use]
    pub fn is_live(&self) -> bool {
        self.state.as_deref() != Some("stopped")
    }

    #[must_use]
    pub fn named(&self) -> &str {
        self.name
            .as_deref()
            .filter(|name| !name.is_empty())
            .or(self.id.as_deref())
            .unwrap_or("the session")
    }
}

fn whole_number(value: &Value) -> Option<u64> {
    let Value::Number(number) = value else {
        return None;
    };
    let written = number.to_string();
    let (negative, digits) = match written.strip_prefix('-') {
        Some(digits) => (true, digits),
        None => (false, written.as_str()),
    };
    if digits.is_empty() || !digits.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    if negative {
        return digits.bytes().all(|byte| byte == b'0').then_some(0);
    }
    digits.parse().ok()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum StallLimit {
    Interview,
    CiRun,
    Gate,
    CiWait,
}

impl StallLimit {
    #[must_use]
    pub fn of(command: &str) -> Option<Self> {
        if runs_after_space_or_slash(command, &["team-thread", "wait"]) {
            Some(Self::Interview)
        } else if runs_after_space_or_slash(command, &["team-ci-run"]) {
            Some(Self::CiRun)
        } else if has_word(command, "no-mistakes") {
            Some(Self::Gate)
        } else if runs_after_space_or_slash(command, &["team-ci-wait"]) {
            Some(Self::CiWait)
        } else {
            None
        }
    }
}

#[must_use]
pub fn is_space(character: char) -> bool {
    character.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&character)
}

fn ends_line(character: char) -> bool {
    matches!(
        character,
        '\n' | '\r'
            | '\u{0b}'
            | '\u{0c}'
            | '\u{1c}'
            | '\u{1d}'
            | '\u{1e}'
            | '\u{85}'
            | '\u{2028}'
            | '\u{2029}'
    )
}

fn runs_after_space_or_slash(command: &str, words: &[&str]) -> bool {
    let Some((first, rest)) = words.split_first() else {
        return false;
    };
    command.match_indices(first).any(|(start, _)| {
        let Some((before, after)) = command.split_at_checked(start) else {
            return false;
        };
        let opens = before
            .chars()
            .next_back()
            .is_none_or(|before| is_space(before) || before == '/');
        let Some(mut tail) = after.strip_prefix(first) else {
            return false;
        };
        for word in rest {
            let spaced = tail.trim_start_matches(is_space);
            if spaced.len() == tail.len() {
                return false;
            }
            let Some(after) = spaced.strip_prefix(word) else {
                return false;
            };
            tail = after;
        }
        opens && tail.chars().next().is_none_or(is_space)
    })
}

fn has_word(command: &str, word: &str) -> bool {
    let inside =
        |character: char| character.is_ascii_alphanumeric() || matches!(character, '_' | '-');
    command.match_indices(word).any(|(start, _)| {
        command
            .split_at_checked(start)
            .is_some_and(|(before, after)| {
                before
                    .chars()
                    .next_back()
                    .is_none_or(|before| !inside(before))
                    && after.strip_prefix(word).is_some_and(|after| {
                        after.chars().next().is_none_or(|after| !inside(after))
                    })
            })
    })
}

#[must_use]
pub fn shown_command(command: &str) -> String {
    let stripped = command.trim_matches(is_space);
    let first = stripped.split(ends_line).next().unwrap_or("");
    let rest = without_leading_cd(first).unwrap_or(first);
    rest.chars().take(SHOWN_CHARACTERS).collect()
}

fn without_leading_cd(line: &str) -> Option<&str> {
    let after_cd = line.trim_start_matches(is_space).strip_prefix("cd")?;
    let directory = after_cd.trim_start_matches(is_space);
    if directory.len() == after_cd.len() {
        return None;
    }
    let quoted = |quote: char| {
        directory
            .strip_prefix(quote)
            .and_then(|inner| inner.split_once(quote).map(|(_, after)| after))
    };
    let bare = {
        let end = directory
            .find(|character: char| is_space(character) || matches!(character, ';' | '&'))
            .unwrap_or(directory.len());
        directory
            .split_at_checked(end)
            .and_then(|(name, after)| (!name.is_empty()).then_some(after))
    };
    [quoted('"'), quoted('\''), bare]
        .into_iter()
        .flatten()
        .find_map(separated)
}

fn separated(after_directory: &str) -> Option<&str> {
    let spaced = after_directory.trim_start_matches(is_space);
    let rest = spaced
        .strip_prefix(';')
        .or_else(|| spaced.strip_prefix("&&"))?;
    Some(rest.trim_start_matches(is_space))
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct RunningCall {
    pub tool: String,
    pub command: Option<String>,
    pub limit: Option<StallLimit>,
    pub background: bool,
    pub since: String,
    pub seconds: u64,
    pub subagent: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Activity {
    pub quiet: u64,
    pub running: Option<Vec<RunningCall>>,
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::string_slice,
        reason = "a failed expectation is the test's report"
    )]

    use serde_json::json;

    use super::{SessionListing, StallLimit, shown_command};

    #[test]
    fn a_listing_takes_each_field_of_its_type_and_leaves_the_rest() {
        let listing = SessionListing::from_value(&json!({
            "id": "4d5e6f70", "name": "T7-builder", "state": "running",
            "sessionId": "4d5e6f70-aaaa", "startedAt": 1_700_000_000_000_u64, "pid": 4242,
            "cwd": "/w", "kind": "bg", "status": "busy", "extra": 1
        }));
        assert_eq!(
            listing,
            Some(SessionListing {
                id: Some("4d5e6f70".to_owned()),
                name: Some("T7-builder".to_owned()),
                state: Some("running".to_owned()),
                session_id: Some("4d5e6f70-aaaa".to_owned()),
                started_at: Some(1_700_000_000_000),
                pid: Some(4242),
                cwd: Some("/w".to_owned()),
                kind: Some("bg".to_owned()),
                status: Some("busy".to_owned()),
            })
        );
        let wrong = SessionListing::from_value(&json!({"id": 7, "startedAt": "1", "pid": -1}));
        assert_eq!(wrong, Some(SessionListing::default()));
        assert_eq!(SessionListing::from_value(&json!([1])), None);
    }

    #[test]
    fn started_at_is_a_whole_number_of_zero_or_more_as_python_reads_one() {
        let cases: [(&str, Option<u64>); 7] = [
            ("1700000000000", Some(1_700_000_000_000)),
            ("0", Some(0)),
            ("-0", Some(0)),
            ("-1", None),
            ("1.0", None),
            ("1e3", None),
            ("true", None),
        ];
        for (written, started) in cases {
            let value = serde_json::from_str(&format!("{{\"startedAt\":{written}}}"))
                .ok()
                .and_then(|value| SessionListing::from_value(&value))
                .and_then(|listing| listing.started_at);
            assert_eq!(value, started, "{written}");
        }
    }

    #[test]
    fn a_session_is_live_unless_stopped() {
        let state = |state: Option<&str>| SessionListing {
            state: state.map(str::to_owned),
            ..SessionListing::default()
        };
        assert!(state(None).is_live());
        assert!(state(Some("idle")).is_live());
        assert!(!state(Some("stopped")).is_live());
    }

    #[test]
    fn a_listing_prints_its_fields_in_camel_case_and_drops_the_absent() {
        let listing = SessionListing {
            id: Some("4d5e6f70".to_owned()),
            session_id: Some("s".to_owned()),
            started_at: Some(5),
            ..SessionListing::default()
        };
        assert_eq!(
            serde_json::to_string(&listing).ok().as_deref(),
            Some(r#"{"id":"4d5e6f70","sessionId":"s","startedAt":5}"#)
        );
    }

    #[test]
    fn a_command_is_named_by_its_first_line_with_a_leading_cd_dropped_and_clipped() {
        let long = "x".repeat(150);
        let cases = [
            ("ls -la", "ls -la"),
            ("  \n cd /w && make\nnext", "make"),
            ("cd /w; make", "make"),
            ("cd \"/a b\" ; make", "make"),
            ("cd '/a b'&&make", "make"),
            ("cd \"a\"b; make", "make"),
            ("cd /w || make", "cd /w || make"),
            ("cd; make", "cd; make"),
            ("cd ; make", "cd ; make"),
            ("cdx /w; make", "cdx /w; make"),
            ("cd /w & make", "cd /w & make"),
            ("cd /w ;", ""),
            ("echo a\r\nb", "echo a"),
            ("echo a\u{2028}b", "echo a"),
            ("\u{1c}echo", "echo"),
            ("", ""),
            (long.as_str(), &long[..100]),
        ];
        for (command, shown) in cases {
            assert_eq!(shown_command(command), shown, "{command:?}");
        }
        assert_eq!(shown_command(&"é".repeat(120)).chars().count(), 100);
    }

    #[test]
    fn a_command_s_stall_limit_is_the_first_of_four_it_runs() {
        let cases = [
            ("team-thread wait T1", Some(StallLimit::Interview)),
            (
                "~/agent-team/bin/team-thread   wait",
                Some(StallLimit::Interview),
            ),
            ("x; team-thread\twait\n", Some(StallLimit::Interview)),
            ("team-thread waits", None),
            ("xteam-thread wait", None),
            ("team-threadwait", None),
            ("team-ci-run a b", Some(StallLimit::CiRun)),
            ("bin/team-ci-run", Some(StallLimit::CiRun)),
            ("team-ci-runs", None),
            ("no-mistakes", Some(StallLimit::Gate)),
            ("git push no-mistakes HEAD", Some(StallLimit::Gate)),
            ("(no-mistakes)", Some(StallLimit::Gate)),
            ("x-no-mistakes", None),
            ("no-mistakes_x", None),
            ("team-ci-wait 7", Some(StallLimit::CiWait)),
            ("team-ci-wait 7 && team-ci-run x", Some(StallLimit::CiRun)),
            ("no-mistakes; team-thread wait", Some(StallLimit::Interview)),
            ("team-ci-wait-x", None),
            ("ls", None),
        ];
        for (command, limit) in cases {
            assert_eq!(StallLimit::of(command), limit, "{command:?}");
        }
    }
}
