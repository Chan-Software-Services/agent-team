use serde_json::{Map, Value};
use toml::{Table, Value as Toml};

use crate::error::ConfigReason;
use crate::lifecycle::TABLE;
use crate::registry::{locate, python_json};

pub const FILE: &str = "models.toml";

pub const CATEGORIES: &[&str] = &[
    "default",
    "coordinator",
    "coordinator.compaction-drill",
    "assistant",
    "assistant.load-check",
    "planner",
    "planner.feature",
    "planner.research",
    "planner.interview",
    "planner.walk",
    "planner.retro",
    "planner.architecture",
    "planner.queue-audit",
    "planner.notes-look",
    "planner.load-check",
    "builder",
    "builder.ticket",
    "builder.deliver",
    "builder.fix",
    "builder.round",
    "builder.merge-base",
    "builder.load-check",
    "reviewer",
    "reviewer.review",
    "reviewer.rereview",
    "reviewer.verify",
    "reviewer.load-check",
    "ops",
    "ops.load-check",
    "topic",
    "topic.load-check",
    "consultant",
];

pub const TEMPLATES: &[(&str, &str)] = &[
    ("planner-feature", "planner.feature"),
    ("planner-research", "planner.research"),
    ("planner-interview", "planner.interview"),
    ("planner-walk", "planner.walk"),
    ("retro", "planner.retro"),
    ("architecture", "planner.architecture"),
    ("queue-audit", "planner.queue-audit"),
    ("notes-look", "planner.notes-look"),
    ("memory-review", "planner"),
    ("guide", "builder"),
    ("builder-ticket", "builder.ticket"),
    ("builder-deliver", "builder.deliver"),
    ("builder-fix", "builder.fix"),
    ("builder-round", "builder.round"),
    ("builder-merge-base", "builder.merge-base"),
    ("reviewer", "reviewer.review"),
    ("guard-review", "reviewer.review"),
    ("rereview", "reviewer.rereview"),
    ("verify", "reviewer.verify"),
    ("ops", "ops"),
    ("topic", "topic"),
];

pub const RESUMES: &[&str] = &["resume", "resume-crash"];

#[must_use]
pub fn paths() -> Vec<&'static str> {
    TABLE.path_names()
}

pub const EFFORTS: &[&str] = &["low", "medium", "high", "xhigh", "max", "default"];

pub const MODEL_FORM: &str =
    "opus, sonnet, haiku, fable or claude-<name>, each optionally with [1m], or default";

const UNQUALIFIED_ROOTS: &[&str] = &["coordinator", "assistant", "consultant"];

const UNLAUNCHED: &[&str] = &["consultant"];

const QUALIFIERS: &[&str] = &["project", "path"];

const MODELS: &[&str] = &["opus", "sonnet", "haiku", "fable"];

pub fn roles() -> impl Iterator<Item = &'static str> {
    CATEGORIES.iter().copied().filter(|category| {
        *category != "default" && !category.contains('.') && !UNLAUNCHED.contains(category)
    })
}

#[must_use]
pub fn is_category(name: &str) -> bool {
    CATEGORIES.contains(&name)
}

#[must_use]
pub fn template_category(template: &str) -> Option<&'static str> {
    TEMPLATES
        .iter()
        .find(|(name, _)| *name == template)
        .map(|(_, category)| *category)
}

#[must_use]
pub fn is_project_name(name: &str) -> bool {
    let mut letters = name.chars();
    letters
        .next()
        .is_some_and(|first| first.is_ascii_lowercase() || first.is_ascii_digit())
        && letters
            .all(|letter| letter.is_ascii_lowercase() || letter.is_ascii_digit() || letter == '-')
}

fn parent(category: &str) -> &str {
    category
        .rsplit_once('.')
        .map_or("default", |(parent, _)| parent)
}

fn chain(category: &str) -> Vec<&str> {
    let mut found = vec![category];
    while let Some(last) = found.last().copied() {
        if last == "default" {
            break;
        }
        found.push(parent(last));
    }
    found
}

fn depth(category: &str) -> usize {
    chain(category).len() - 1
}

fn unqualified(category: &str) -> bool {
    category
        .split('.')
        .next()
        .is_some_and(|root| UNQUALIFIED_ROOTS.contains(&root))
        || category.ends_with(".load-check")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Axis {
    Model,
    Effort,
    SubagentModel,
    SubagentEffort,
}

impl Axis {
    pub const ALL: [Axis; 4] = [
        Axis::Model,
        Axis::Effort,
        Axis::SubagentModel,
        Axis::SubagentEffort,
    ];

    #[must_use]
    pub fn field(self) -> &'static str {
        match self {
            Axis::Model => "model",
            Axis::Effort => "effort",
            Axis::SubagentModel => "subagent_model",
            Axis::SubagentEffort => "subagent_effort",
        }
    }

    #[must_use]
    pub fn line_key(self) -> &'static str {
        match self {
            Axis::Model => "model_line",
            Axis::Effort => "effort_line",
            Axis::SubagentModel => "subagent_line",
            Axis::SubagentEffort => "subagent_effort_line",
        }
    }

    fn of(field: &str) -> Option<Axis> {
        Axis::ALL.into_iter().find(|axis| axis.field() == field)
    }

    fn is_model(self) -> bool {
        matches!(self, Axis::Model | Axis::SubagentModel)
    }
}

fn field_names() -> String {
    Axis::ALL
        .iter()
        .map(|axis| axis.field())
        .collect::<Vec<_>>()
        .join(", ")
}

fn model_ok(held: &str) -> bool {
    if held == "default" {
        return true;
    }
    let base = held.strip_suffix("[1m]").unwrap_or(held);
    MODELS.contains(&base)
        || base.strip_prefix("claude-").is_some_and(|name| {
            !name.is_empty()
                && name.chars().all(|letter| {
                    letter.is_ascii_lowercase()
                        || letter.is_ascii_digit()
                        || letter == '.'
                        || letter == '-'
                })
        })
}

fn py_space(letter: char) -> bool {
    letter.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&letter)
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct PerAxis<T> {
    model: T,
    effort: T,
    subagent_model: T,
    subagent_effort: T,
}

impl<T> PerAxis<T> {
    fn from_fn(mut each: impl FnMut(Axis) -> T) -> Self {
        Self {
            model: each(Axis::Model),
            effort: each(Axis::Effort),
            subagent_model: each(Axis::SubagentModel),
            subagent_effort: each(Axis::SubagentEffort),
        }
    }

    fn get(&self, axis: Axis) -> &T {
        match axis {
            Axis::Model => &self.model,
            Axis::Effort => &self.effort,
            Axis::SubagentModel => &self.subagent_model,
            Axis::SubagentEffort => &self.subagent_effort,
        }
    }

    fn get_mut(&mut self, axis: Axis) -> &mut T {
        match axis {
            Axis::Model => &mut self.model,
            Axis::Effort => &mut self.effort,
            Axis::SubagentModel => &mut self.subagent_model,
            Axis::SubagentEffort => &mut self.subagent_effort,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Line {
    pub key: String,
    pub category: String,
    pub project: Option<String>,
    pub path: Option<String>,
    values: PerAxis<Option<String>>,
}

impl Line {
    #[must_use]
    pub fn value(&self, axis: Axis) -> Option<&str> {
        self.values.get(axis).as_deref()
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Picked {
    pub value: String,
    pub line: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Resolved {
    pub category: String,
    pub present: bool,
    picks: PerAxis<Option<Picked>>,
}

impl Resolved {
    #[must_use]
    pub fn pick(&self, axis: Axis) -> Option<&Picked> {
        self.picks.get(axis).as_ref()
    }

    #[must_use]
    pub fn json(&self) -> Value {
        let mut found = Map::new();
        found.insert("category".to_owned(), Value::String(self.category.clone()));
        found.insert("present".to_owned(), Value::Bool(self.present));
        for axis in Axis::ALL {
            let (value, line) = self.pick(axis).map_or((Value::Null, Value::Null), |pick| {
                (
                    Value::String(pick.value.clone()),
                    Value::String(pick.line.clone()),
                )
            });
            found.insert(axis.field().to_owned(), value);
            found.insert(axis.line_key().to_owned(), line);
        }
        Value::Object(found)
    }
}

#[must_use]
pub fn table(rows: &[Resolved]) -> String {
    let shown = |pick: Option<&str>| pick.unwrap_or("-").to_owned();
    let mut cells: Vec<[String; 5]> =
        vec![["category", "model", "from", "effort", "from"].map(str::to_owned)];
    for row in rows {
        let model = row.pick(Axis::Model);
        let effort = row.pick(Axis::Effort);
        cells.push([
            row.category.clone(),
            shown(model.map(|pick| pick.value.as_str())),
            shown(model.map(|pick| pick.line.as_str())),
            shown(effort.map(|pick| pick.value.as_str())),
            shown(effort.map(|pick| pick.line.as_str())),
        ]);
    }
    let mut widths = [0; 5];
    for cell in &cells {
        for (width, value) in widths.iter_mut().zip(cell) {
            *width = (*width).max(value.chars().count());
        }
    }
    let mut out = Vec::new();
    for (index, cell) in cells.iter().enumerate() {
        let mut text = cell
            .iter()
            .zip(&widths)
            .map(|(value, width)| format!("{value:<width$}"))
            .collect::<Vec<_>>()
            .join("  ");
        if let Some(row) = index.checked_sub(1).and_then(|at| rows.get(at)) {
            let extra: Vec<String> = [Axis::SubagentModel, Axis::SubagentEffort]
                .into_iter()
                .filter_map(|axis| {
                    row.pick(axis)
                        .map(|pick| format!("{} {} from {}", axis.field(), pick.value, pick.line))
                })
                .collect();
            if !extra.is_empty() {
                text.push_str("  ");
                text.push_str(&extra.join(", "));
            }
        }
        out.push(text.trim_end().to_owned());
    }
    out.join("\n")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Check,
    Read,
}

struct Problem {
    text: String,
    soft: bool,
}

fn hard(text: String) -> Problem {
    Problem { text, soft: false }
}

struct Names<'a> {
    ask: &'a mut dyn FnMut() -> Result<Vec<String>, String>,
    got: Option<Result<Vec<String>, String>>,
}

impl Names<'_> {
    fn get(&mut self) -> &Result<Vec<String>, String> {
        let ask = &mut self.ask;
        self.got.get_or_insert_with(ask)
    }
}

type Parsed = (String, Option<String>, Option<String>);

fn parse_key(key: &str, names: &mut Names<'_>) -> Result<Parsed, String> {
    let words: Vec<&str> = key.split(' ').collect();
    if key.trim_matches(py_space) != key || words.contains(&"") {
        return Err(
            "single spaces between the category and each qualifier, none around them".to_owned(),
        );
    }
    let category = words.first().copied().unwrap_or_default();
    if !is_category(category) {
        return Err(format!(
            "unknown category '{category}'; known: {}",
            CATEGORIES.join(", ")
        ));
    }
    let mut order: Vec<&str> = Vec::new();
    let mut project = None;
    let mut path = None;
    for word in words.iter().skip(1) {
        let Some((name, value)) = word.split_once('=') else {
            return Err(format!(
                "'{word}' is not a qualifier, project=<name> or path=<path>"
            ));
        };
        if !QUALIFIERS.contains(&name) {
            return Err(format!(
                "unknown qualifier '{name}'; one of {}",
                QUALIFIERS.join(", ")
            ));
        }
        order.push(name);
        match name {
            "project" => project = Some(value.to_owned()),
            _ => path = Some(value.to_owned()),
        }
    }
    let sorted: Vec<&str> = QUALIFIERS
        .iter()
        .copied()
        .filter(|name| order.contains(name))
        .collect();
    if order != sorted {
        return Err("the qualifiers go project= first, then path=, each at most once".to_owned());
    }
    if !order.is_empty() && unqualified(category) {
        return Err(format!(
            "a {category} launch has no project and no path, so this line would never match"
        ));
    }
    if let Some(project) = &project {
        match names.get() {
            Err(problem) => {
                return Err(format!("cannot check project '{project}': {problem}"));
            }
            Ok(known) if !known.contains(project) => {
                return Err(format!(
                    "project '{project}' is not in the registry; known: {}",
                    known.join(", ")
                ));
            }
            Ok(_) => {}
        }
    }
    if let Some(path) = &path
        && TABLE.path(path).is_none()
    {
        return Err(format!(
            "unknown path '{path}'; one of {}",
            paths().join(", ")
        ));
    }
    Ok((category.to_owned(), project, path))
}

fn value_problems(value: &Toml) -> (Vec<Problem>, PerAxis<Option<String>>) {
    let mut values = PerAxis::default();
    let Toml::Table(held) = value else {
        return (
            vec![hard(
                "must be an inline table, such as { model = \"opus\", effort = \"high\" }"
                    .to_owned(),
            )],
            values,
        );
    };
    let mut problems = Vec::new();
    for (field, held) in held {
        let Some(axis) = Axis::of(field) else {
            problems.push(Problem {
                text: format!("unknown field '{field}'; one of {}", field_names()),
                soft: true,
            });
            continue;
        };
        let Toml::String(text) = held else {
            problems.push(hard(format!("{field}: must be a string")));
            continue;
        };
        if axis.is_model() && !model_ok(text) {
            problems.push(hard(format!("{field}: '{text}' is not {MODEL_FORM}")));
        } else if !axis.is_model() && !EFFORTS.contains(&text.as_str()) {
            problems.push(hard(format!(
                "{field}: '{text}' is not one of {}",
                EFFORTS.join(", ")
            )));
        } else {
            *values.get_mut(axis) = Some(text.clone());
        }
    }
    if held.is_empty() {
        problems.push(hard(format!("names no field; one of {}", field_names())));
    }
    (problems, values)
}

fn quoted(key: &str) -> String {
    python_json(&Value::String(key.to_owned()), false)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Models {
    pub present: bool,
    lines: Vec<Line>,
}

impl Models {
    #[must_use]
    pub fn absent() -> Self {
        Self {
            present: false,
            lines: Vec::new(),
        }
    }

    #[must_use]
    pub fn lines(&self) -> &[Line] {
        &self.lines
    }

    pub fn parse(
        text: &str,
        mode: Mode,
        names: &mut dyn FnMut() -> Result<Vec<String>, String>,
    ) -> Result<Self, ConfigReason> {
        let table: Table = text.parse().map_err(|error: toml::de::Error| {
            let (line, column) = locate(text, &error);
            ConfigReason::ModelsNotToml {
                line,
                column,
                why: error.message().to_owned(),
            }
        })?;
        let mut names = Names {
            ask: names,
            got: None,
        };
        let mut lines = Vec::new();
        let mut refused = Vec::new();
        for (key, value) in &table {
            if let Toml::Table(held) = value {
                let nested: Vec<&String> = held
                    .iter()
                    .filter(|(_, field)| field.is_table())
                    .map(|(field, _)| field)
                    .collect();
                if !nested.is_empty() {
                    refused.extend(
                        nested.into_iter().map(|field| {
                            format!("{key}.{field}: quote the key: \"{key}.{field}\"")
                        }),
                    );
                    continue;
                }
            }
            let at = quoted(key);
            let parsed = parse_key(key, &mut names);
            let mut kept = true;
            if let Err(problem) = &parsed {
                refused.push(format!("{at}: {problem}"));
            }
            let (problems, values) = value_problems(value);
            for problem in problems {
                if problem.soft && mode == Mode::Read {
                    continue;
                }
                kept = false;
                refused.push(format!("{at}: {}", problem.text));
            }
            if let (Ok((category, project, path)), true) = (parsed, kept) {
                lines.push(Line {
                    key: key.clone(),
                    category,
                    project,
                    path,
                    values,
                });
            }
        }
        if refused.is_empty() {
            Ok(Self {
                present: true,
                lines,
            })
        } else {
            Err(ConfigReason::ModelsProblems(refused))
        }
    }

    #[must_use]
    pub fn resolve(&self, category: &str, project: Option<&str>, path: Option<&str>) -> Resolved {
        let ancestors = chain(category);
        let mut matching: Vec<&Line> = self
            .lines
            .iter()
            .filter(|line| {
                ancestors.contains(&line.category.as_str())
                    && line
                        .project
                        .as_deref()
                        .is_none_or(|held| Some(held) == project)
                    && line.path.as_deref().is_none_or(|held| Some(held) == path)
            })
            .collect();
        let rank = |line: &Line| {
            (
                depth(&line.category),
                line.project.is_some(),
                line.path.is_some(),
            )
        };
        matching.sort_by_key(|line| std::cmp::Reverse(rank(line)));
        let picks = PerAxis::from_fn(|axis| {
            matching.iter().find_map(|line| {
                line.value(axis).map(|value| Picked {
                    value: value.to_owned(),
                    line: line.key.clone(),
                })
            })
        });
        Resolved {
            category: category.to_owned(),
            present: self.present,
            picks,
        }
    }

    #[must_use]
    pub fn list(&self, project: Option<&str>, path: Option<&str>) -> Vec<Resolved> {
        CATEGORIES
            .iter()
            .map(|category| self.resolve(category, project, path))
            .collect()
    }
}
