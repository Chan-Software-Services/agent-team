use team_model::consult::{Record, RecordFields};
use team_model::decider::{self, Asked, Current, Facts, Inputs, Judged, Reading, Route};
use team_model::ids::{TaskId, Ts};

pub const CLASSIFIER_MARK: &str = "aaaaaaaaaaaa";
pub const CONSULTANT_MARK: &str = "bbbbbbbbbbbb";

const QUESTION: &str = "**Q1** - **Retry count**: Where does the retry count live?

A. In the engine's config file
B. In the project registry

Recommended: B
Consult: {consult} recommends B
";

const CONSULT: &str = "Mode: choose
Task: T7
Question: Retry count: Where does the retry count live?
Options:
A. In the engine's config file
B. In the project registry

Decisions:
D1. \"One home for each setting.\" - docs/adr/2026-11-01-settings.md

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)

Evidence:
E1. \"the engine reads the registry\" - docs/engine.md

Reasoning:
None.
";

const CONSULTED: &str = "```verdict
ranking: B, A
margin: clear
reason: one home
weakest: an old decision
daniel: no
replaces: none
rests: D1, P3
version: bbbbbbbbbbbb
```";

const CLASSIFIED: &str = "```verdict
route: judge
kind: none
undo: later
doubt: none
cost: a setting moves again
reason: a name of a file
version: aaaaaaaaaaaa
```";

const PLAN: &str = "Build the plan of T7 as written.

Consult: {consult} recommends claim
";

const AUDITED: &str = "```verdict
stronger: claim
reason: the tickets cover the spec
weakest: an old decision
daniel: no
replaces: none
rests: D1, P3
version: bbbbbbbbbbbb
```";

pub const PLAN_FILES: [(&str, &str); 4] = [
    ("plan.md", "The plan.\n"),
    ("spec.md", "The spec.\n\n```sh\nteam check\n```\n"),
    ("scope.txt", "crates/\n"),
    ("tickets/01-one.md", "# 01: One\n"),
];

pub fn quoted(name: &str, text: &str) -> String {
    format!("E1. A file of the plan.\nFile: {name}\n````text\n{text}````\n")
}

pub fn audit_packet(files: &[(&str, &str)]) -> String {
    let items: String = files
        .iter()
        .map(|(name, text)| quoted(name, text))
        .collect();
    format!(
        "Mode: audit
Task: T7
Claim: The plan of T7 (its spec, tickets and scope, quoted below) meets its goal, \
and each of its decisions holds.
Negation: The plan of T7 misses its goal, or one of its decisions fails.

Decisions:
D1. \"One home for each setting.\" - docs/adr/2026-11-01-settings.md

Preferences:
- P3 [all] Keep one home for each setting. (2026-11-02, 1001)

Evidence:
{items}
Reasoning:
None.
"
    )
}

pub struct World {
    pub file: String,
    pub facts: Facts,
    pub consult_packet: String,
    pub consult_answer: String,
    pub consult_model: Option<String>,
    pub classified: Option<String>,
    pub second_classified: Option<String>,
    pub classified_on: Option<String>,
    pub classifier_role: Option<String>,
    pub classifier_model: Option<String>,
    pub preferences: Vec<String>,
    pub judged: Vec<(String, String)>,
    pub others: Vec<Record>,
}

pub fn task(name: &str) -> Result<TaskId, String> {
    TaskId::new(name).map_err(|error| error.to_string())
}

pub fn record(
    packet: &str,
    answer: &str,
    task_name: Option<&str>,
    role: Option<&str>,
    model: Option<&str>,
    recorded: &str,
) -> Result<Record, String> {
    let fields = RecordFields {
        task: task_name.map(task).transpose()?,
        session: "one".to_owned(),
        role: role.map(str::to_owned),
        model: model.map(str::to_owned),
        recorded: Ts::new(recorded).map_err(|error| error.to_string())?,
    };
    Record::new(fields, packet, answer).map_err(|error| error.to_string())
}

pub fn question_of_daniels(id: &str, title: &str, options: &[&str]) -> Asked {
    Asked {
        id: id.to_owned(),
        title: title.to_owned(),
        options: decider::options_hash(options.iter().copied()),
    }
}

impl World {
    pub fn question() -> Result<World, String> {
        Ok(World {
            file: QUESTION.to_owned(),
            facts: Facts {
                task: Some(task("T7")?),
                id: "question-1".to_owned(),
                path: Some("feature".to_owned()),
                script: false,
                ops: false,
                held: false,
                plan_spoken: false,
                daniels: Vec::new(),
                unrouted: Vec::new(),
                overturned: Vec::new(),
            },
            consult_packet: CONSULT.to_owned(),
            consult_answer: CONSULTED.to_owned(),
            consult_model: Some("claude-two".to_owned()),
            classified: Some(CLASSIFIED.to_owned()),
            second_classified: None,
            classified_on: None,
            classifier_role: None,
            classifier_model: Some("claude-one".to_owned()),
            preferences: vec![
                "- P3 [all] Keep one home for each setting. (2026-11-02, 1001)".to_owned(),
            ],
            judged: Vec::new(),
            others: Vec::new(),
        })
    }

    pub fn plan() -> Result<World, String> {
        let mut world = World::question()?;
        world.file = PLAN.to_owned();
        world.facts.id = "plan".to_owned();
        world.consult_packet = audit_packet(&PLAN_FILES);
        world.consult_answer = AUDITED.to_owned();
        world.judged = PLAN_FILES
            .iter()
            .map(|(name, text)| ((*name).to_owned(), (*text).to_owned()))
            .collect();
        Ok(world)
    }

    pub fn also(&mut self, packet: &str, answer: &str, task: Option<&str>) -> Result<(), String> {
        self.others.push(record(
            packet,
            answer,
            task,
            None,
            Some("claude-two"),
            "2026-11-01T09:00:00Z",
        )?);
        Ok(())
    }

    pub fn consult_says(&mut self, from: &str, to: &str) {
        self.consult_answer = self.consult_answer.replace(from, to);
    }

    pub fn classifier_answer(&self) -> String {
        CLASSIFIED.to_owned()
    }

    pub fn classifier_says(&mut self, from: &str, to: &str) {
        self.classified = self
            .classified
            .as_ref()
            .map(|answer| answer.replace(from, to));
    }

    pub fn consult(&self) -> Result<Record, String> {
        record(
            &self.consult_packet,
            &self.consult_answer,
            Some("T7"),
            None,
            self.consult_model.as_deref(),
            "2026-11-02T10:00:00Z",
        )
    }

    fn filled(&self) -> Result<String, String> {
        Ok(self.file.replace("{consult}", &self.consult()?.reference()))
    }

    pub fn packet(&self) -> Result<String, String> {
        let file = self.filled()?;
        let question = decider::questions(&file)
            .into_iter()
            .next()
            .ok_or_else(|| "no question".to_owned())?;
        let consult = self.consult()?;
        let packet = decider::classify_packet(
            &task("T7")?,
            "shop",
            &question.id(&self.facts.id),
            &question.text,
            Some(consult.packet.text()),
        );
        Ok(packet)
    }

    pub fn classifiers(&self) -> Result<Record, String> {
        self.classification(self.classified.as_deref().unwrap_or_default())
    }

    fn classification(&self, answer: &str) -> Result<Record, String> {
        let packet = self.packet()?;
        let packet = match &self.classified_on {
            Some(project) => packet.replace("Project: shop", project),
            None => packet,
        };
        record(
            &packet,
            answer,
            Some("T7"),
            self.classifier_role.as_deref(),
            self.classifier_model.as_deref(),
            "2026-11-02T10:01:00Z",
        )
    }

    pub fn route(&self) -> Result<Route, String> {
        let mut records = vec![self.consult()?];
        for answer in self.classified.iter().chain(&self.second_classified) {
            records.push(self.classification(answer)?);
        }
        records.extend(self.others.iter().cloned());
        let file = self.filled()?;
        let question = decider::questions(&file)
            .into_iter()
            .next()
            .ok_or_else(|| "no question".to_owned())?;
        let judged: Vec<Judged> = self
            .judged
            .iter()
            .map(|(name, text)| Judged { name, text })
            .collect();
        let preferences: Vec<&str> = self.preferences.iter().map(String::as_str).collect();
        let packet = self.packet()?;
        Ok(decider::route(&Inputs {
            question: &question,
            facts: &self.facts,
            packet: &packet,
            classifier: Current {
                mark: CLASSIFIER_MARK,
                model: Some("claude-one"),
            },
            consultant: Current {
                mark: CONSULTANT_MARK,
                model: Some("claude-two"),
            },
            records: &records,
            cite: decider::cite_of(&question, &records),
            judged: &judged,
            preferences: &preferences,
            reading: Reading::Live,
        }))
    }
}

pub fn routed_by(world: &World) -> Result<Option<u8>, String> {
    Ok(match world.route()? {
        Route::Judge { .. } => None,
        Route::Daniel { rule, .. } => Some(rule),
    })
}
