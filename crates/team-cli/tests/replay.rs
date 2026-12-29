#![cfg(test)]

use std::error::Error;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use serde_json::{Value, json};
use team_model::decider;

const QUESTION: &str = "**Q3** - **Where the retry count lives**: Which file holds it?

A. In the engine's config file
B. In the project registry

Recommended: B";

const JUDGE_PACKET: &str = "Mode: choose
Question: Where the retry count lives: Which file holds it?
Options:
A. In the engine's config file
B. In the project registry

Decisions: none

Preferences: none

Evidence: none
";

type Outcome = Result<(), Box<dyn Error>>;

struct Fixture {
    directory: tempfile::TempDir,
}

impl Fixture {
    fn new() -> Result<Self, Box<dyn Error>> {
        let directory = tempfile::tempdir()?;
        let fixture = Self { directory };
        fs::create_dir_all(fixture.path("home"))?;
        fs::create_dir_all(fixture.path("user/.claude/agents"))?;
        fs::write(fixture.path("home/preferences.md"), "# Preferences\n")?;
        fixture.install("classifier", "Classify it.\n")?;
        fixture.install("consultant", "Judge it.\n")?;
        Ok(fixture)
    }

    fn path(&self, name: &str) -> PathBuf {
        self.directory.path().join(name)
    }

    fn install(&self, agent: &str, content: &str) -> Outcome {
        fs::write(
            self.path(&format!("user/.claude/agents/{agent}.md")),
            content,
        )?;
        Ok(())
    }

    fn cases(&self, cases: &[Value]) -> Result<PathBuf, Box<dyn Error>> {
        let file = self.path("cases.jsonl");
        let lines: Vec<String> = cases.iter().map(Value::to_string).collect();
        fs::write(&file, format!("{}\n", lines.join("\n")))?;
        Ok(file)
    }

    fn replay(&self, words: &[&str]) -> Result<Output, Box<dyn Error>> {
        Ok(Command::new(env!("CARGO_BIN_EXE_team"))
            .args(["decider", "replay"])
            .args(words)
            .env_clear()
            .env("HOME", self.path("user"))
            .env("TEAM_HOME", self.path("home"))
            .env("TEAM_RUNTIME_DIR", self.path("run"))
            .output()?)
    }
}

fn a_case(id: &str, path: &str) -> Value {
    json!({
        "id": id,
        "ask": {
            "id": "question-1", "path": path,
            "script": false, "ops": false, "held": false
        },
        "task": "T7",
        "project": "proj",
        "asked": "2026-11-20T10:00:00Z",
        "question": QUESTION,
        "recommended": "B",
        "answered": "2026-11-20T12:00:00Z",
        "daniel": "B",
        "must": "none",
        "undo": "later",
        "seen": false,
        "turned": false,
        "group": "none",
        "judge_packet": JUDGE_PACKET,
    })
}

fn text(path: &Path) -> Result<&str, Box<dyn Error>> {
    Ok(path.to_str().ok_or("not UTF-8")?)
}

#[test]
fn packets_writes_both_packets_and_says_which_cases_rule_1_stops() -> Outcome {
    let fixture = Fixture::new()?;
    let cases = fixture.cases(&[a_case("c1", "feature"), a_case("c2", "architecture")])?;
    let packets = fixture.path("packets");
    let words = [
        "--cases",
        text(&cases)?,
        "--packets",
        text(&packets)?,
        "--task",
        "T830",
    ];

    let first = fixture.replay(&words)?;
    let printed = String::from_utf8(first.stdout)?;
    assert!(
        first.status.success(),
        "{}",
        String::from_utf8_lossy(&first.stderr)
    );
    let fingerprint = decider::fingerprint(
        &decider::installed_mark("Classify it.\n", "/nowhere"),
        &decider::installed_mark("Judge it.\n", "/nowhere"),
        decider::SOURCE,
    );
    assert_eq!(
        printed,
        format!(
            "c2: rule 1 stops it: its task's path is architecture\n\
             wrote the packets of 2 cases to {}\n\
             fingerprint: {fingerprint}\n",
            packets.display()
        )
    );
    let judge = fs::read_to_string(packets.join("c1.judge.md"))?;
    assert!(judge.starts_with("Mode: choose\nTask: T830\n"), "{judge}");
    let classifier = fs::read_to_string(packets.join("c2.classify.md"))?;
    assert!(
        classifier.starts_with("Mode: classify\nTask: T830\nProject: proj\n"),
        "{classifier}"
    );

    fs::write(packets.join("c1.judge.md"), "an older packet\n")?;
    let again = String::from_utf8(fixture.replay(&words)?.stdout)?;
    for line in [
        "c1.classify.md: the same as the one there",
        "c1.judge.md: differs from the one there",
        "c2.judge.md: the same as the one there",
    ] {
        assert!(again.lines().any(|printed| printed == line), "{again}");
    }
    Ok(())
}

#[test]
fn a_refused_case_writes_no_packet() -> Outcome {
    let fixture = Fixture::new()?;
    let mut extra = a_case("c2", "feature");
    extra["from"] = json!("ops");
    let cases = fixture.cases(&[a_case("c1", "feature"), extra])?;
    let packets = fixture.path("packets");

    let refused = fixture.replay(&[
        "--cases",
        text(&cases)?,
        "--packets",
        text(&packets)?,
        "--task",
        "T830",
    ])?;

    assert_eq!(refused.status.code(), Some(1));
    let said = String::from_utf8(refused.stderr)?;
    assert!(said.contains("line 2: unknown field `from`"), "{said}");
    assert!(!packets.exists());
    Ok(())
}

#[test]
fn score_excludes_packets_and_its_two_files_need_it() -> Outcome {
    let fixture = Fixture::new()?;
    for words in [
        &["--cases", "c.jsonl", "--packets", "p", "--score"][..],
        &["--cases", "c.jsonl", "--packets", "p", "--tokens", "t"],
        &["--cases", "c.jsonl", "--packets", "p", "--against", "a"],
        &["--cases", "c.jsonl"],
    ] {
        let ran = fixture.replay(words)?;
        assert_eq!(ran.status.code(), Some(2), "{words:?}");
    }
    Ok(())
}
