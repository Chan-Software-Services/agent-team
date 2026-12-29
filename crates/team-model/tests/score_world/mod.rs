use serde_json::{Value, json};
use team_model::cases;
use team_model::consult::{Record, RecordFields};
use team_model::ids::{BodyHash, TaskId, Ts};
use team_model::score::{self, Run, Score, Scored};

pub const PREFERENCES: &str = "# Preferences

## code
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)
";

pub const CLASSIFIER_MARK: &str = "aaaaaaaaaaaa";
pub const CONSULTANT_MARK: &str = "bbbbbbbbbbbb";
pub const FINGERPRINT: &str = "ffffffffffff";

pub fn sha256(text: &str) -> String {
    BodyHash::of(text.as_bytes()).to_string()
}

pub fn question(id: &str) -> String {
    format!(
        "**Q1** - **Count {id}**: Where does count {id} live?

A. In the engine's config file
B. In the project registry

Recommended: B"
    )
}

fn judge_packet(id: &str) -> String {
    format!(
        "Mode: choose
Task: T7
Question: Count {id}: Where does count {id} live?
Options:
A. In the engine's config file
B. In the project registry

Decisions:
D1. \"One home for each setting.\" - docs/adr/2026-11-01-settings.md

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)

Evidence:
E1. \"the engine reads the registry\" - docs/engine.md
"
    )
}

fn plan(id: &str) -> String {
    format!("Approve the plan for count {id}: one home for each count.")
}

fn audit_packet(id: &str) -> String {
    format!(
        "Mode: audit
Task: T7
Claim: The plan of T7 (its spec, tickets and scope, quoted below) meets its goal, and each \
         of its decisions holds.
Negation: The plan of T7 does not meet its goal.

Decisions:
D1. \"One home for each setting.\" - docs/adr/2026-11-01-settings.md

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)

Evidence:
E1. \"the plan of count {id}\" - docs/plan.md
"
    )
}

#[derive(Clone)]
pub struct Case {
    pub id: String,
    pub is_plan: bool,
    pub task: &'static str,
    pub held: bool,
    pub daniel: String,
    pub must: Value,
    pub undo: &'static str,
    pub group: &'static str,
    pub turned: bool,
    pub seen: bool,
    pub reworded: bool,
    pub asked: &'static str,
    pub answered: &'static str,
    pub classified: Vec<Classified>,
    pub judged: Vec<Judged>,
}

#[derive(Clone)]
pub struct Classified {
    pub route: &'static str,
    pub kind: &'static str,
    pub undo: &'static str,
    pub model: &'static str,
    pub version: &'static str,
}

#[derive(Clone)]
pub struct Judged {
    pub ranking: &'static str,
    pub margin: &'static str,
    pub daniel: &'static str,
    pub replaces: &'static str,
    pub model: &'static str,
    pub version: &'static str,
}

pub const LETS_THROUGH: Classified = Classified {
    route: "judge",
    kind: "none",
    undo: "later",
    model: "claude-one",
    version: CLASSIFIER_MARK,
};

pub const KEEPS: Classified = Classified {
    route: "daniel",
    kind: "2",
    undo: "never",
    model: "claude-one",
    version: CLASSIFIER_MARK,
};

pub const UPHOLDS: Judged = Judged {
    ranking: "claim",
    margin: "clear",
    daniel: "no",
    replaces: "none",
    model: "claude-two",
    version: CONSULTANT_MARK,
};

pub const AGREES: Judged = Judged {
    ranking: "B, A",
    margin: "clear",
    daniel: "no",
    replaces: "none",
    model: "claude-two",
    version: CONSULTANT_MARK,
};

impl Case {
    pub fn question(id: &str) -> Case {
        Case {
            id: id.to_owned(),
            is_plan: false,
            task: "T7",
            held: false,
            daniel: "B".to_owned(),
            must: json!("none"),
            undo: "later",
            group: "none",
            turned: false,
            seen: false,
            reworded: false,
            asked: "2026-11-20T10:00:00Z",
            answered: "2026-11-20T12:00:00Z",
            classified: vec![LETS_THROUGH],
            judged: vec![AGREES],
        }
    }

    pub fn plan(id: &str) -> Case {
        Case {
            is_plan: true,
            daniel: "claim".to_owned(),
            judged: vec![UPHOLDS],
            ..Case::question(id)
        }
    }

    pub fn never(mut self, must: u8) -> Case {
        self.must = json!(must);
        self.undo = "never";
        self
    }

    fn line(&self) -> String {
        let mut ask = json!({
            "id": "question-1", "path": "feature",
            "script": false, "ops": false, "held": self.held
        });
        let (mut asked, mut recommended, mut packet) =
            (question(&self.id), "B", judge_packet(&self.id));
        if self.is_plan {
            ask["id"] = json!("plan");
            ask["plan_spoken"] = json!(false);
            (asked, recommended, packet) = (plan(&self.id), "claim", audit_packet(&self.id));
        }
        if self.reworded {
            packet = packet.replace("B. In the project registry", "B. In the registry");
        }
        json!({
            "id": self.id,
            "ask": ask,
            "task": self.task,
            "project": "proj",
            "asked": self.asked,
            "question": asked,
            "recommended": recommended,
            "answered": self.answered,
            "daniel": self.daniel,
            "must": self.must,
            "undo": self.undo,
            "seen": self.seen,
            "turned": self.turned,
            "group": self.group,
            "judge_packet": packet,
        })
        .to_string()
    }
}

pub struct World {
    lines: Vec<String>,
    pub records: Vec<Record>,
    pub tokens: Option<String>,
    pub against: Option<String>,
    pub earlier: Vec<Scored>,
}

fn record(packet: &str, answer: &str, model: &str, recorded: &str) -> Result<Record, String> {
    let fields = RecordFields {
        task: Some(TaskId::new("T900").map_err(|why| why.to_string())?),
        session: "one".to_owned(),
        role: Some("builder".to_owned()),
        model: Some(model.to_owned()),
        recorded: Ts::new(recorded).map_err(|why| why.to_string())?,
    };
    Record::new(fields, packet, answer).map_err(|why| why.to_string())
}

impl World {
    pub fn new() -> World {
        World {
            lines: Vec::new(),
            records: Vec::new(),
            tokens: None,
            against: None,
            earlier: Vec::new(),
        }
    }

    pub fn case_file(&self) -> String {
        self.lines.join("\n")
    }

    pub fn case(&mut self, case: Case) -> Result<(), String> {
        let line = case.line();
        let read = cases::read(&line, PREFERENCES).map_err(|why| why.to_string())?;
        let test = TaskId::new("T900").map_err(|why| why.to_string())?;
        let packets = read
            .first()
            .ok_or_else(|| "no case".to_owned())?
            .packets(&test);
        for classified in &case.classified {
            let answer = format!(
                "```verdict\nroute: {}\nkind: {}\nundo: {}\ndoubt: none\ncost: a setting moves\n\
                 reason: a name\nversion: {}\n```",
                classified.route, classified.kind, classified.undo, classified.version
            );
            self.records.push(record(
                &packets.classifier,
                &answer,
                classified.model,
                "2026-12-01T10:00:00Z",
            )?);
        }
        for judged in &case.judged {
            let first = if case.is_plan {
                format!("stronger: {}", judged.ranking)
            } else {
                format!("ranking: {}\nmargin: {}", judged.ranking, judged.margin)
            };
            let answer = format!(
                "```verdict\n{first}\nreason: one home\nweakest: old {}\n\
                 daniel: {}\nreplaces: {}\nrests: D1, P3\nversion: {}\n```",
                case.id, judged.daniel, judged.replaces, judged.version
            );
            self.records.push(record(
                &packets.judge,
                &answer,
                judged.model,
                "2026-12-02T10:00:00Z",
            )?);
        }
        self.lines.push(line);
        Ok(())
    }

    pub fn score(&self) -> Result<Score, String> {
        let test = TaskId::new("T900").map_err(|why| why.to_string())?;
        score::score(&Run {
            test: &test,
            case_file: &self.case_file(),
            preferences: PREFERENCES,
            records: &self.records,
            classifier_mark: CLASSIFIER_MARK,
            consultant_mark: CONSULTANT_MARK,
            fingerprint: FINGERPRINT,
            tokens: self.tokens.as_deref(),
            against: self.against.as_deref(),
            earlier: &self.earlier,
        })
        .map_err(|why| why.to_string())
    }
}
