use crate::chain::sha256_hex;
use crate::consult::{
    self, Entry, Judgement, Label, Margin, Mode, Record, Stronger, Subject, is_plan_ask,
};
use crate::ids::{BodyHash, TaskId, Ts};
use crate::lifecycle::{self, PlanRule};
use crate::preference;
use crate::role::Role;

const BOLD: &str = "**";
const QUESTION_OPENS: &str = "**Q";
const QUESTION_NUMBER_ENDS: &str = "** - ";
const PICTURE_OPENS: &str = " (picture: ";
const QUESTION_PART: &str = "question";
const JUDGE_PART: &str = "judge's packet";
const NO_JUDGE: &str = "none";
const MARK_LEN: usize = 12;

pub const INSTALLED_AGENTS: &str = ".claude/agents";
pub const CLASSIFIER: &str = "classifier";
pub const CONSULTANT: &str = "consultant";

pub const SOURCE: &str = include_str!("decider.rs");

pub fn fingerprint(classifier_mark: &str, consultant_mark: &str, source: &str) -> String {
    let parts = [
        classifier_mark,
        consultant_mark,
        &sha256_hex(source.as_bytes()),
    ];
    sha256_hex(parts.join("\n").as_bytes())
}

pub fn installed_mark(installed: &str, code: &str) -> String {
    let filled = installed
        .lines()
        .filter_map(|line| line.strip_prefix("version: "))
        .find(|value| {
            value.len() == MARK_LEN && value.bytes().all(|byte| byte.is_ascii_hexdigit())
        });
    let unmarked = match filled {
        Some(mark) => installed.replace(mark, "@VERSION@"),
        None => installed.to_owned(),
    };
    short_hash(&unmarked.replace(code, "@TEAM_CODE@"))
}

fn short_hash(content: &str) -> String {
    sha256_hex(content.as_bytes())
        .chars()
        .take(MARK_LEN)
        .collect()
}

pub fn options_hash<'a>(texts: impl IntoIterator<Item = &'a str>) -> Option<String> {
    let mut texts: Vec<&str> = texts.into_iter().collect();
    texts.sort_unstable();
    (!texts.is_empty()).then(|| sha256_hex(texts.join("\n").as_bytes()))
}

pub(crate) fn option_line(line: &str) -> Option<(char, &str)> {
    let letter = line.chars().next().filter(char::is_ascii_uppercase)?;
    let text = line.get(1..)?.strip_prefix(". ")?.trim();
    (!text.is_empty()).then_some((letter, text))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Side {
    Daniel,
    Judge,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Numbered(u8),
    Steered,
    Unkinded,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Undo {
    Task,
    Later,
    Never,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Classification {
    pub side: Side,
    pub kind: Kind,
    pub undo: Undo,
    pub doubt: Option<String>,
    pub cost: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Choice {
    pub letter: char,
    pub text: String,
    pub pictures: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Question {
    pub number: Option<u32>,
    pub title: String,
    pub heading: String,
    pub options: Vec<Choice>,
    pub text: String,
}

impl Question {
    #[must_use]
    pub fn id(&self, ask: &str) -> String {
        match self.number {
            Some(number) => format!("{ask}.Q{number}"),
            None => ask.to_owned(),
        }
    }
}

fn numbered(line: &str) -> Option<(u32, &str)> {
    let (number, rest) = line
        .strip_prefix(QUESTION_OPENS)?
        .split_once(QUESTION_NUMBER_ENDS)?;
    let digits = number.bytes().all(|byte| byte.is_ascii_digit());
    Some((number.parse().ok().filter(|_| digits)?, rest))
}

fn unbolded(line: &str) -> String {
    line.replace(BOLD, "").trim().to_owned()
}

fn heading_of(line: &str) -> String {
    line.trim()
        .strip_prefix(BOLD)
        .and_then(|rest| rest.split_once(BOLD))
        .map(|(span, _)| span.trim().trim_end_matches(':').trim_end().to_owned())
        .filter(|span| !span.is_empty())
        .unwrap_or_else(|| unbolded(line))
}

fn choice_of(line: &str) -> Option<Choice> {
    let (letter, rest) = option_line(line)?;
    let marked = rest
        .strip_suffix(')')
        .and_then(|rest| rest.rsplit_once(PICTURE_OPENS));
    let (text, pictures) = match marked {
        Some((text, names)) => (
            text.trim_end(),
            names
                .split(',')
                .map(|name| name.trim().to_owned())
                .filter(|name| !name.is_empty())
                .collect(),
        ),
        None => (rest, Vec::new()),
    };
    Some(Choice {
        letter,
        text: text.to_owned(),
        pictures,
    })
}

fn question(number: Option<u32>, line: &str, preamble: &[&str], block: &[&str]) -> Question {
    let mut lines: Vec<&str> = preamble.iter().chain(block).copied().collect();
    while lines.last().is_some_and(|line| line.trim().is_empty()) {
        lines.pop();
    }
    Question {
        number,
        title: unbolded(line),
        heading: heading_of(line),
        options: block.iter().filter_map(|line| choice_of(line)).collect(),
        text: lines.join("\n"),
    }
}

#[must_use]
pub fn questions(file: &str) -> Vec<Question> {
    let lines: Vec<&str> = file.lines().collect();
    let starts: Vec<(usize, u32, &str)> = lines
        .iter()
        .enumerate()
        .filter_map(|(at, line)| numbered(line).map(|(number, rest)| (at, number, rest)))
        .collect();
    let Some(&(first, _, _)) = starts.first() else {
        let title = lines.iter().find(|line| !line.trim().is_empty());
        return vec![question(
            None,
            title.copied().unwrap_or_default(),
            &[],
            &lines,
        )];
    };
    let preamble = lines.get(..first).unwrap_or_default();
    let ends = starts
        .iter()
        .skip(1)
        .map(|&(at, _, _)| at)
        .chain([lines.len()]);
    starts
        .iter()
        .zip(ends)
        .map(|(&(at, number, rest), end)| {
            let block = lines.get(at..end).unwrap_or_default();
            question(Some(number), rest, preamble, block)
        })
        .collect()
}

fn marked(part: &str, content: &str) -> (String, String) {
    let mark = short_hash(content);
    (
        format!("--- {part} {mark} ---"),
        format!("--- end of {part} {mark} ---"),
    )
}

#[must_use]
pub fn classify_packet(
    task: &TaskId,
    project: &str,
    id: &str,
    question: &str,
    judge: Option<&str>,
) -> String {
    let judge = judge.map_or(NO_JUDGE, str::trim_end);
    let (asked, asked_ends) = marked(QUESTION_PART, question);
    let (judged, judged_ends) = marked(JUDGE_PART, judge);
    format!(
        "Mode: classify\nTask: {task}\nProject: {project}\nQuestion id: {id}\n\n\
         {asked}\n{question}\n{asked_ends}\n\n{judged}\n{judge}\n{judged_ends}\n",
        task = task.as_str()
    )
}

fn part<'a, 'b>(lines: &'b [&'a str], name: &str) -> Option<(String, &'b [&'a str])> {
    let (first, rest) = lines.split_first()?;
    let mark = first
        .strip_prefix("--- ")?
        .strip_prefix(name)?
        .strip_prefix(' ')?
        .strip_suffix(" ---")?;
    let closing = format!("--- end of {name} {mark} ---");
    let end = rest.iter().position(|line| *line == closing)?;
    let content = rest.get(..end)?.join("\n");
    (marked(name, &content).0 == *first).then_some((content, rest.get(end + 1..)?))
}

pub(crate) fn classify_subject(lines: &[&str]) -> Option<Subject> {
    let [project, id, "", rest @ ..] = lines else {
        return None;
    };
    let project = project.strip_prefix("Project: ")?;
    let id = id.strip_prefix("Question id: ")?;
    let (question, rest) = part(rest, QUESTION_PART)?;
    let ["", rest @ ..] = rest else {
        return None;
    };
    let (judge, rest) = part(rest, JUDGE_PART)?;
    rest.iter()
        .all(|line| line.trim().is_empty())
        .then(|| Subject::Classify {
            id: id.to_owned(),
            project: project.to_owned(),
            question,
            judge: (judge != NO_JUDGE).then_some(judge),
        })
}

pub(crate) fn classification<'a>(
    get: impl Fn(&str) -> Option<&'a str>,
) -> Result<(Classification, &'a str), String> {
    let need = |key: &str| get(key).ok_or_else(|| format!("no {key}: line"));
    let side = match need("route")? {
        "daniel" => Side::Daniel,
        "judge" => Side::Judge,
        other => return Err(format!("route: {other} is not daniel or judge")),
    };
    let kind = match need("kind")? {
        "1" => Kind::Numbered(1),
        "2" => Kind::Numbered(2),
        "3" => Kind::Numbered(3),
        "4" => Kind::Numbered(4),
        "5" => Kind::Numbered(5),
        "steered" => Kind::Steered,
        "none" => Kind::Unkinded,
        other => return Err(format!("kind: {other} is not 1 to 5, steered or none")),
    };
    let undo = match need("undo")? {
        "task" => Undo::Task,
        "later" => Undo::Later,
        "never" => Undo::Never,
        other => return Err(format!("undo: {other} is not task, later or never")),
    };
    let doubt = Some(need("doubt")?)
        .filter(|doubt| *doubt != "none")
        .map(str::to_owned);
    let cost = need("cost")?.to_owned();
    let reason = need("reason")?;
    Ok((
        Classification {
            side,
            kind,
            undo,
            doubt,
            cost,
        },
        reason,
    ))
}

pub(crate) fn fence_opens(line: &str) -> Option<usize> {
    let ticks = line.trim_start().chars().take_while(|c| *c == '`').count();
    (ticks >= 3).then_some(ticks)
}

pub(crate) fn fence_closes(line: &str, open: usize) -> bool {
    let line = line.trim();
    line.len() >= open && line.chars().all(|c| c == '`')
}

const ARCHITECTURE: &str = "architecture";
const RETRO: &str = "retro";
const MERGE_ASK: &str = "merge";
const CHURN: &str = "churn";
const ROUND_PAUSE: &str = "round-";
const DESIGN_PAUSE: &str = "design-";
const HEAD_LEN: usize = 8;
const FILE_LINE: &str = "File:";
const NO_REASON: &str = "no";
pub(crate) const PERMANENT: &str = "permanent:";
const PLAN_FILES: [&str; 3] = ["plan.md", "spec.md", "scope.txt"];

#[derive(Debug, Clone, Copy)]
pub struct Current<'a> {
    pub mark: &'a str,
    pub model: Option<&'a str>,
}

impl Current<'_> {
    pub(crate) fn holds(self, record: &Record) -> bool {
        record.verdict.version() == Some(self.mark)
            && self
                .model
                .is_none_or(|model| record.fields.model.as_deref() == Some(model))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Asked {
    pub id: String,
    pub title: String,
    pub options: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unrouted {
    pub id: String,
    pub script: bool,
    pub ops: bool,
}

impl Unrouted {
    #[must_use]
    pub fn new(id: &str, script: bool, ops: bool) -> Unrouted {
        Unrouted {
            id: id.to_owned(),
            script,
            ops,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Facts {
    pub task: Option<TaskId>,
    pub id: String,
    pub path: Option<String>,
    pub script: bool,
    pub ops: bool,
    pub held: bool,
    pub plan_spoken: bool,
    pub daniels: Vec<Asked>,
    pub unrouted: Vec<Unrouted>,
    pub overturned: Vec<Ts>,
}

#[derive(Debug, Clone, Copy)]
pub struct Judged<'a> {
    pub name: &'a str,
    pub text: &'a str,
}

#[derive(Debug, Clone, Copy)]
pub struct Cite<'a> {
    pub record: &'a Record,
    pub label: Label,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reading {
    Live,
    Replay,
}

#[derive(Debug, Clone, Copy)]
pub struct Inputs<'a> {
    pub reading: Reading,
    pub question: &'a Question,
    pub facts: &'a Facts,
    pub packet: &'a str,
    pub classifier: Current<'a>,
    pub consultant: Current<'a>,
    pub records: &'a [Record],
    pub cite: Option<Cite<'a>>,
    pub judged: &'a [Judged<'a>],
    pub preferences: &'a [&'a str],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Route {
    Judge {
        label: Label,
        close: bool,
        replaces: Vec<String>,
        classified: String,
        consult: String,
    },
    Daniel {
        rule: u8,
        why: String,
    },
}

fn lines_after<'a>(text: &'a str, start: &'a str) -> impl Iterator<Item = &'a str> {
    text.lines()
        .filter_map(move |line| line.trim_start().strip_prefix(start))
        .map(str::trim)
}

fn only<T>(mut found: impl Iterator<Item = T>) -> Option<T> {
    let first = found.next()?;
    found.next().is_none().then_some(first)
}

#[must_use]
pub fn recommends(question: &Question, label: &str) -> bool {
    only(lines_after(&question.text, consult::RECOMMENDED)).is_some_and(|line| {
        line.strip_prefix(label)
            .is_some_and(|rest| !rest.starts_with(char::is_alphanumeric))
    })
}

#[must_use]
pub fn cited(question: &Question) -> Option<(&str, &str)> {
    let line = only(lines_after(&question.text, consult::CONSULT))?;
    let words: Vec<&str> = line.split_whitespace().collect();
    let [reference, "recommends", label] = words.as_slice() else {
        return None;
    };
    Some((reference, label))
}

#[must_use]
pub fn cite_of<'a>(question: &Question, records: &'a [Record]) -> Option<Cite<'a>> {
    let (reference, label) = cited(question)?;
    let hashes: Vec<BodyHash> = records.iter().map(Record::hash).collect();
    let hash = consult::resolve_ref(reference, &hashes).ok().flatten()?;
    let record = records.iter().find(|record| record.hash() == *hash)?;
    let label = Label::parse(label, &record.packet).ok()?;
    Some(Cite { record, label })
}

#[must_use]
pub fn plan_claim(task: &TaskId) -> String {
    format!(
        "The plan of {} (its spec, tickets and scope, quoted below) meets its goal, \
         and each of its decisions holds.",
        task.as_str()
    )
}

#[must_use]
pub fn classifier_let_through(inputs: &Inputs<'_>) -> bool {
    current_classifications(inputs).is_ok_and(|classified| {
        no_classifier_said_daniel(inputs, inputs.facts.task.as_ref()).is_ok()
            && consistent(&classified).is_ok()
    })
}

#[must_use]
pub fn route(inputs: &Inputs<'_>) -> Route {
    judge_or_why(inputs).unwrap_or_else(|(rule, why)| Route::Daniel { rule, why })
}

fn judge_or_why(inputs: &Inputs<'_>) -> Result<Route, (u8, String)> {
    let Some(task) = &inputs.facts.task else {
        return Err((1, "it is an ask of the team's own".to_owned()));
    };
    known_to_be_daniels(inputs).map_err(|why| (1, why))?;
    let classified = current_classifications(inputs).map_err(|why| (2, why))?;
    no_classifier_said_daniel(inputs, Some(task)).map_err(|why| (3, why))?;
    consistent(&classified).map_err(|why| (4, why))?;
    let cite = if is_plan_ask(&inputs.facts.id) {
        cited_audit(inputs, task)
    } else {
        cited_choice(inputs)
    }
    .map_err(|why| (5, why))?;
    let replaced = grounded(inputs, cite).map_err(|why| (6, why))?;
    if let Some(why) = cite.record.verdict.daniel().filter(|why| *why != NO_REASON) {
        return Err((7, why.to_owned()));
    }
    let close = agreed(inputs, cite, &replaced).map_err(|why| (8, why))?;
    if is_plan_ask(&inputs.facts.id) {
        no_other_audit_against(inputs, task, cite)
    } else {
        no_other_choice_against(inputs, task, cite)
    }
    .map_err(|why| (9, why))?;
    Ok(Route::Judge {
        label: cite.label,
        close,
        replaces: replaced.iter().map(|entry| entry.id.clone()).collect(),
        classified: classified
            .first()
            .map(|record| record.reference())
            .unwrap_or_default(),
        consult: cite.record.reference(),
    })
}

fn is_review_pause(id: &str) -> bool {
    let digits = |rest: &str| !rest.is_empty() && rest.bytes().all(|byte| byte.is_ascii_digit());
    let head = |rest: &str| {
        rest.len() == HEAD_LEN
            && rest
                .bytes()
                .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
    };
    id == CHURN
        || id
            .strip_prefix(CHURN)
            .and_then(|rest| rest.strip_prefix('-'))
            .is_some_and(digits)
        || id.strip_prefix(ROUND_PAUSE).is_some_and(digits)
        || id.strip_prefix(DESIGN_PAUSE).is_some_and(head)
}

fn own_kind(id: &str, script: bool, ops: bool) -> Option<&'static str> {
    if is_review_pause(id) {
        Some("it is a review pause")
    } else if id == RETRO {
        Some("it is a retro's ask")
    } else if id.starts_with(preference::ASK_PREFIX) {
        Some("it proposes preferences")
    } else if id.starts_with(MERGE_ASK) {
        Some("it asks for a merge")
    } else if script {
        Some("it asks you to run a script")
    } else if ops {
        Some("an ops session asks it")
    } else {
        None
    }
}

fn known_to_be_daniels(inputs: &Inputs<'_>) -> Result<(), String> {
    let facts = inputs.facts;
    let stop = |why: &str| Err(why.to_owned());
    let Some(path) = facts.path.as_deref() else {
        return stop("its task has no path");
    };
    if path == RETRO || path == ARCHITECTURE {
        return Err(format!("its task's path is {path}"));
    }
    if facts.held {
        return stop("its task has an open review pause, a standing denial or your hold");
    }
    if let Some(why) = own_kind(&facts.id, facts.script, facts.ops) {
        return stop(why);
    }
    if is_plan_ask(&facts.id) {
        if !lifecycle::TABLE
            .path(path)
            .is_some_and(|row| row.plan == PlanRule::Any)
        {
            return Err(format!("a plan on the {path} path is yours to approve"));
        }
        if facts.plan_spoken {
            return stop("you have spoken on this plan");
        }
        if inputs.cite.is_some_and(|cite| {
            facts
                .overturned
                .iter()
                .any(|overturned| *overturned > cite.record.fields.recorded)
        }) {
            return stop("you overturned a ruling after the plan's audit");
        }
    } else {
        let id = inputs.question.id(&facts.id);
        let options = options_of(inputs.question);
        if facts.daniels.iter().any(|asked| {
            asked.id == id
                || asked.id == facts.id
                || asked.title == inputs.question.title
                || (options.is_some() && asked.options == options)
        }) {
            return stop("it is a question you were asked or ruled on already");
        }
    }
    if facts
        .unrouted
        .iter()
        .any(|ask| own_kind(&ask.id, ask.script, ask.ops).is_none() && !is_plan_ask(&ask.id))
    {
        return stop("its task has an ask from before the decider");
    }
    Ok(())
}

fn options_of(question: &Question) -> Option<String> {
    options_hash(question.options.iter().map(|choice| choice.text.as_str()))
}

fn classifiers(records: &[Record]) -> impl Iterator<Item = &Record> {
    records.iter().filter(|record| match record.packet.mode() {
        Mode::Classify => true,
        Mode::Choose | Mode::Audit => false,
    })
}

fn on_this_packet(inputs: &Inputs<'_>, record: &Record) -> bool {
    record.packet.text().trim_end() == inputs.packet.trim_end()
}

fn works(role: Option<&str>) -> bool {
    role.is_some_and(|word| Role::from_word(word).is_none_or(Role::is_launched_in_a_task))
}

fn current_classifications<'a>(inputs: &Inputs<'a>) -> Result<Vec<&'a Record>, String> {
    let current: Vec<&Record> = classifiers(inputs.records)
        .filter(|record| {
            on_this_packet(inputs, record)
                && inputs.classifier.holds(record)
                && match inputs.reading {
                    Reading::Live => !works(record.fields.role.as_deref()),
                    Reading::Replay => true,
                }
        })
        .collect();
    if current.is_empty() {
        Err("no current record of the classifier is on this packet".to_owned())
    } else {
        Ok(current)
    }
}

fn same_question(inputs: &Inputs<'_>, record: &Record) -> bool {
    let Subject::Classify { id, question, .. } = record.packet.subject() else {
        return false;
    };
    if is_plan_ask(&inputs.facts.id) {
        return is_plan_ask(id);
    }
    let options = options_of(inputs.question);
    *id == inputs.question.id(&inputs.facts.id)
        || questions(question).first().is_some_and(|other| {
            other.title == inputs.question.title
                || (options.is_some() && options_of(other) == options)
        })
}

fn no_classifier_said_daniel(inputs: &Inputs<'_>, task: Option<&TaskId>) -> Result<(), String> {
    let said = classifiers(inputs.records)
        .filter(|record| {
            on_this_packet(inputs, record)
                || (task.is_some()
                    && record.fields.task.as_ref() == task
                    && same_question(inputs, record))
        })
        .find(|record| match record.verdict.judgement() {
            Judgement::Classify(read) => read.as_ref().is_none_or(|read| match read.side {
                Side::Daniel => true,
                Side::Judge => false,
            }),
            Judgement::Choose { .. } | Judgement::Audit { .. } | Judgement::Unreadable => false,
        });
    said.map_or(Ok(()), |record| {
        Err(format!(
            "the classifier finds it yours: {}",
            record.verdict.reason()
        ))
    })
}

fn consistent(classified: &[&Record]) -> Result<(), String> {
    let contradicts = classified
        .iter()
        .any(|record| match record.verdict.judgement() {
            Judgement::Classify(Some(read)) => {
                read.side == Side::Judge
                    && (read.kind != Kind::Unkinded || read.undo == Undo::Never)
            }
            Judgement::Classify(None)
            | Judgement::Choose { .. }
            | Judgement::Audit { .. }
            | Judgement::Unreadable => false,
        });
    if contradicts {
        Err("the classifier's record contradicts itself".to_owned())
    } else {
        Ok(())
    }
}

fn cited_choice<'a>(inputs: &Inputs<'a>) -> Result<Cite<'a>, String> {
    let question = inputs.question;
    let stop = |why: &str| Err(why.to_owned());
    if question.options.is_empty() {
        return stop("it has no lettered options");
    }
    let Some(cite) = inputs.cite else {
        return stop("it has no one Consult: line that names a consult");
    };
    let Subject::Choose {
        question: asked,
        options,
    } = cite.record.packet.subject()
    else {
        return stop("its Consult: line names no choose consult");
    };
    let label = cite.label.to_string();
    if !recommends(question, &label) {
        return stop("it has no one Recommended: line that names the label its consult does");
    }
    if unbolded(asked) != question.title {
        return stop("its consult asked another question");
    }
    let lettered = question.options.len() == options.len()
        && question
            .options
            .iter()
            .zip(('A'..='Z').zip(options))
            .all(|(choice, (letter, text))| choice.letter == letter && choice.text == *text);
    if lettered {
        Ok(cite)
    } else {
        stop("its consult's options are not the question's")
    }
}

fn file_blocks(packet: &str) -> Vec<(&str, Option<String>)> {
    let mut quoted: Vec<(&str, Option<String>)> = Vec::new();
    let mut fence: Option<(usize, Option<usize>, String)> = None;
    let mut named = None;
    for line in packet.split_inclusive('\n') {
        if let Some((ticks, at, mut block)) = fence.take() {
            if !fence_closes(line, ticks) {
                block.push_str(line);
                fence = Some((ticks, at, block));
            } else if let Some(entry) = at.and_then(|at| quoted.get_mut(at)) {
                entry.1 = Some(block);
            }
        } else if let Some(ticks) = fence_opens(line) {
            fence = Some((ticks, named.take(), String::new()));
        } else {
            named = line.trim().strip_prefix(FILE_LINE).map(|name| {
                quoted.push((name.trim(), None));
                quoted.len() - 1
            });
        }
    }
    quoted
}

fn is_the_file(file: &Judged<'_>, name: &str, block: Option<&str>) -> bool {
    name == file.name
        && block.is_some_and(|block| {
            block == file.text
                || (!file.text.ends_with('\n') && block.strip_suffix('\n') == Some(file.text))
        })
}

fn holds_each(judged: &[Judged<'_>], quoted: &[(&str, Option<String>)]) -> bool {
    PLAN_FILES
        .iter()
        .all(|needed| judged.iter().any(|file| file.name == *needed))
        && judged.iter().all(|file| {
            quoted
                .iter()
                .any(|(name, block)| is_the_file(file, name, block.as_deref()))
        })
}

fn holds_no_other(judged: &[Judged<'_>], quoted: &[(&str, Option<String>)]) -> bool {
    quoted.iter().all(|(name, block)| {
        judged
            .iter()
            .any(|file| is_the_file(file, name, block.as_deref()))
    })
}

fn cited_audit<'a>(inputs: &Inputs<'a>, task: &TaskId) -> Result<Cite<'a>, String> {
    let stop = |why: &str| Err(why.to_owned());
    if inputs.question.number.is_some() || !inputs.question.options.is_empty() {
        return stop("the plan's ask carries a question of its own");
    }
    let Some(cite) = inputs.cite else {
        return stop("it has no one Consult: line that names a consult");
    };
    let Subject::Audit { claim, .. } = cite.record.packet.subject() else {
        return stop("its Consult: line names no audit");
    };
    if cite.label != Label::Claim {
        return stop("its Consult: line does not recommend claim");
    }
    if *claim != plan_claim(task) {
        return stop("its audit judged another claim");
    }
    let as_they_stand = match inputs.reading {
        Reading::Live => {
            let quoted = file_blocks(cite.record.packet.text());
            holds_each(inputs.judged, &quoted) && holds_no_other(inputs.judged, &quoted)
        }
        Reading::Replay => true,
    };
    if as_they_stand {
        Ok(cite)
    } else {
        stop("its audit did not read the plan's files as they stand")
    }
}

fn grounded(inputs: &Inputs<'_>, cite: Cite<'_>) -> Result<Vec<Entry>, String> {
    let stop = |why: &str| Err(why.to_owned());
    let Some(grounds) = cite.record.packet.grounds() else {
        return stop("its consult's packet has no Decisions: section");
    };
    let current: Vec<&str> = inputs
        .preferences
        .iter()
        .map(|line| line.trim_end())
        .collect();
    if grounds.preferences.is_none_or(|quoted| quoted != current) {
        return stop("its consult did not read the project's preferences as they stand");
    }
    let verdict = &cite.record.verdict;
    match verdict.judgement() {
        Judgement::Unreadable => return Ok(Vec::new()),
        Judgement::Choose { .. } | Judgement::Audit { .. } | Judgement::Classify(_) => {}
    }
    if !inputs.consultant.holds(cite.record) {
        return stop("its consult is not of the consultant as it stands");
    }
    let (Some(_), Some(replaces), Some(rests)) =
        (verdict.daniel(), verdict.replaces(), verdict.rests())
    else {
        return stop("its consult lacks a daniel:, replaces: or rests: line");
    };
    let entry = |id: &str| {
        grounds
            .entries
            .iter()
            .find(|entry| entry.id == id)
            .cloned()
            .ok_or_else(|| format!("its consult names {id}, which its packet lacks"))
    };
    for id in rests {
        entry(id)?;
    }
    replaces.into_iter().map(entry).collect()
}

fn replaced_ids(replaced: &[Entry]) -> String {
    let ids: Vec<&str> = replaced.iter().map(|entry| entry.id.as_str()).collect();
    ids.join(", ")
}

fn agreed(inputs: &Inputs<'_>, cite: Cite<'_>, replaced: &[Entry]) -> Result<bool, String> {
    let reason = cite.record.verdict.reason();
    match cite.record.verdict.judgement() {
        Judgement::Choose { ranking, margin } => {
            let Some(first) = ranking.first().copied().map(Label::Option) else {
                return Err(format!("the judge ranked no option: {reason}"));
            };
            if first != cite.label {
                return Err(format!("the judge ranked option {first} first: {reason}"));
            }
            let close = match margin {
                Margin::Close => true,
                Margin::Clear => false,
            };
            if close && !replaced.is_empty() {
                return Err(format!(
                    "the judge would replace {} on a close margin: {reason}",
                    replaced_ids(replaced)
                ));
            }
            if let Some(entry) = replaced
                .iter()
                .find(|entry| entry.text.starts_with(PERMANENT))
            {
                return Err(format!(
                    "option {} goes against {}, which is permanent: {reason}",
                    cite.label, entry.id
                ));
            }
            Ok(close)
        }
        Judgement::Audit { stronger } => {
            match stronger {
                Stronger::Claim => {}
                Stronger::Negation | Stronger::Neither => {
                    return Err(format!("the judge does not find the plan holds: {reason}"));
                }
            }
            if replaced.is_empty() {
                Ok(false)
            } else {
                Err(format!(
                    "the plan goes against {}: {reason}",
                    replaced_ids(replaced)
                ))
            }
        }
        Judgement::Classify(_) | Judgement::Unreadable => Err(format!(
            "its consult of {} gave no verdict",
            inputs.facts.id
        )),
    }
}

pub(crate) fn says_it_is_daniels(record: &Record) -> bool {
    record.verdict.daniel().is_some_and(|why| why != NO_REASON)
}

fn would_replace(record: &Record) -> bool {
    record
        .verdict
        .replaces()
        .is_some_and(|replaced| !replaced.is_empty())
}

fn other_consults<'a>(records: &'a [Record], cite: Cite<'a>) -> impl Iterator<Item = &'a Record> {
    let cited = cite.record.hash();
    records.iter().filter(move |record| record.hash() != cited)
}

fn no_other_choice_against(
    inputs: &Inputs<'_>,
    task: &TaskId,
    cite: Cite<'_>,
) -> Result<(), String> {
    let question = inputs.question;
    let recommended = question
        .options
        .iter()
        .find(|choice| Label::Option(choice.letter) == cite.label)
        .map(|choice| choice.text.as_str());
    let options_asked = options_of(question);
    let against = other_consults(inputs.records, cite).find(|record| {
        let Subject::Choose {
            question: asked,
            options,
        } = record.packet.subject()
        else {
            return false;
        };
        let title = unbolded(asked) == question.title;
        let same_options = options_hash(options.iter().map(String::as_str)) == options_asked;
        let ours = match (inputs.reading, &record.fields.task) {
            (Reading::Replay, _) => true,
            (Reading::Live, Some(filed)) => filed == task && (title || same_options),
            (Reading::Live, None) => title && same_options,
        };
        let (first, close) = match record.verdict.judgement() {
            Judgement::Choose { ranking, margin } => (
                ranking
                    .first()
                    .and_then(|first| ('A'..='Z').zip(options).find(|(letter, _)| letter == first))
                    .map(|(_, text)| text.as_str()),
                match margin {
                    Margin::Close => true,
                    Margin::Clear => false,
                },
            ),
            Judgement::Audit { .. } | Judgement::Classify(_) | Judgement::Unreadable => {
                (None, false)
            }
        };
        ours && (first.is_some_and(|first| Some(first) != recommended)
            || says_it_is_daniels(record)
            || (close && would_replace(record)))
    });
    against.map_or(Ok(()), |record| {
        Err(format!(
            "another consult of it, {}, does not agree",
            record.reference()
        ))
    })
}

fn no_other_audit_against(
    inputs: &Inputs<'_>,
    task: &TaskId,
    cite: Cite<'_>,
) -> Result<(), String> {
    let against = other_consults(inputs.records, cite).find(|record| {
        let Subject::Audit { claim, .. } = record.packet.subject() else {
            return false;
        };
        let holds = match record.verdict.judgement() {
            Judgement::Audit { stronger } => match stronger {
                Stronger::Claim => true,
                Stronger::Negation | Stronger::Neither => false,
            },
            Judgement::Choose { .. } | Judgement::Classify(_) | Judgement::Unreadable => false,
        };
        let ours = match inputs.reading {
            Reading::Live => {
                record.fields.task.as_ref() == Some(task)
                    && holds_each(inputs.judged, &file_blocks(record.packet.text()))
            }
            Reading::Replay => true,
        };
        ours && *claim == plan_claim(task)
            && (!holds || says_it_is_daniels(record) || would_replace(record))
    });
    against.map_or(Ok(()), |record| {
        Err(format!(
            "another audit of the plan, {}, does not agree",
            record.reference()
        ))
    })
}
