use std::collections::BTreeSet;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::time::Duration;

use jiff::Timestamp;
use serde::Serialize;
use serde_json::Value;
use team_api::wire::{QueueAnswer, QueueItem, QueueProblem, QueueRoot, QueueTask, QueueWait};
use team_core::queue::health::Owner;
use team_model::error::{Error, TeamdReason};
use team_model::registry::Provider;
use team_model::zone::Shown;
use team_platform::{Platform, ProcessSpec, Stdio};

pub const SCHEMA: &str = "team-queue/2";
const PLAN_SCHEMA: &str = "team-capacity-plan/1";
const COSTS_SCHEMA: &str = "team-capacity-costs/1";
const CAPACITY_LIMIT: Duration = Duration::from_secs(120);
const PROGRAM_LIMIT: Duration = Duration::from_secs(30);
const MAX_TREES: u64 = 16;
const GIB: f64 = 1_073_741_824.0;
const SUMMARY_CUT: usize = 80;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Room {
    pub fits: bool,
    pub says: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pool {
    pub project: String,
    pub full: bool,
    pub says: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Finding {
    pub task: Option<String>,
    pub kind: String,
    pub session: Option<String>,
    pub name: Option<String>,
    pub next: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Listed {
    pub schema: &'static str,
    pub room: Room,
    pub summary: String,
    pub roots: Vec<QueueRoot>,
    pub ready: Vec<QueueItem>,
    pub waiting: Vec<QueueItem>,
    pub opened: Vec<QueueItem>,
    pub unranked: Vec<QueueItem>,
    pub problems: Vec<QueueProblem>,
    pub findings: Vec<Finding>,
}

pub struct Capacity {
    pub plan: Result<Value, String>,
    pub costs: Result<Value, String>,
}

fn of(readiness: &str, answer: &QueueAnswer) -> Vec<QueueItem> {
    let mut items: Vec<QueueItem> = answer
        .items
        .iter()
        .filter(|item| item.readiness == readiness)
        .cloned()
        .collect();
    if readiness == "ready" {
        items.sort_by_key(|item| item.rank.unwrap_or(usize::MAX));
    }
    items
}

fn gib(bytes: f64) -> String {
    format!("{:.1} GiB", (bytes / GIB * 10.0).round() / 10.0)
}

fn at(plan: &Value) -> String {
    let share = plan.get("share").and_then(Value::as_f64).unwrap_or(0.0);
    format!(
        "{} ({}%)",
        plan.get("level").and_then(Value::as_str).unwrap_or("none"),
        (share * 100.0).round()
    )
}

fn waiting_to(plan: &Value, list: &str) -> Option<String> {
    plan.get(list)?
        .as_array()?
        .iter()
        .find(|entry| entry.get("hold").is_none_or(Value::is_null))
        .map(|entry| {
            entry
                .get("task")
                .and_then(Value::as_str)
                .unwrap_or("a task")
                .to_owned()
        })
}

#[must_use]
pub fn room(capacity: &Capacity, tasks: &[QueueTask], today: &str) -> Room {
    let no = |why: String| Room {
        fits: false,
        says: format!("no room: {why}"),
    };
    let plan = match &capacity.plan {
        Ok(plan) => plan,
        Err(why) => return no(format!("the plan cannot be read: {why}")),
    };
    let number_of = |key: &str| plan.get(key).and_then(Value::as_f64);
    if plan.get("level").and_then(Value::as_str) == Some("none") {
        return no("the level is none".to_owned());
    }
    let Some(budget) = number_of("budget") else {
        return no("no reading of the machine's load, so no budget".to_owned());
    };
    if plan.get("over").and_then(Value::as_bool) == Some(true) {
        return no("over budget".to_owned());
    }
    if plan.pointer("/cpu_load/full").and_then(Value::as_bool) == Some(true) {
        let says = plan.pointer("/cpu_load/says").and_then(Value::as_str);
        return no(says.unwrap_or("the machine's cores are full").to_owned());
    }
    if plan.pointer("/week/held").and_then(Value::as_bool) == Some(true) {
        let says = plan.pointer("/week/says").and_then(Value::as_str);
        return no(says
            .unwrap_or("the week's usage is at its reserve")
            .to_owned());
    }
    if let Some(task) = waiting_to(plan, "resume") {
        return no(format!("{task} waits to resume"));
    }
    if let Some(task) = waiting_to(plan, "launch") {
        return no(format!("{task} waits to launch"));
    }
    let costs = match &capacity.costs {
        Ok(costs) => costs,
        Err(why) => return no(format!("the costs cannot be read: {why}")),
    };
    let need = costs
        .get("costs")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|cost| cost.get("kind").and_then(Value::as_str) == Some("session:builder"))
        .find_map(|cost| cost.get("estimate_bytes").and_then(Value::as_f64));
    let Some(need) = need else {
        return no("the costs give no builder's estimate".to_owned());
    };
    let free = (budget - number_of("reserved").unwrap_or(0.0)).max(0.0);
    if free < need {
        return no(format!(
            "{} free at {}, a builder needs {}",
            gib(free),
            at(plan),
            gib(need)
        ));
    }
    if let Some(task) = tasks.iter().find(|task| task.unstaffed) {
        let ts = task.opened.as_deref().unwrap_or_default();
        let when = if ts.get(..10) == Some(today) {
            ts.get(11..16).unwrap_or_default().to_owned()
        } else {
            format!(
                "{} {}",
                ts.get(..10).unwrap_or_default(),
                ts.get(11..16).unwrap_or_default()
            )
        };
        return no(format!(
            "{}, opened at {when}, has no worker yet",
            task.task
        ));
    }
    Room {
        fits: true,
        says: format!(
            "room for one more task at {}: {} of {} free, a builder needs {}",
            at(plan),
            gib(free),
            gib(budget),
            gib(need)
        ),
    }
}

#[must_use]
pub fn pool_order(answer: &QueueAnswer) -> Vec<String> {
    let mut order: Vec<String> = Vec::new();
    for item in of("ready", answer) {
        if !order.contains(&item.project) {
            order.push(item.project);
        }
    }
    order
}

fn problem_line(problem: &QueueProblem) -> String {
    match &problem.proposal {
        Some(proposal) => format!("{proposal}: {}", problem.problem),
        None => problem.problem.clone(),
    }
}

fn count(n: usize, word: &str) -> String {
    format!("{n} {word}{}", if n == 1 { "" } else { "s" })
}

fn count_of(n: u64, word: &str) -> String {
    format!("{n} {word}{}", if n == 1 { "" } else { "s" })
}

fn cut(text: &str) -> String {
    if text.chars().count() > SUMMARY_CUT {
        let kept: String = text.chars().take(SUMMARY_CUT - 3).collect();
        format!("{kept}...")
    } else {
        text.to_owned()
    }
}

fn findings(room: &Room, answer: &QueueAnswer, pools: &[Pool]) -> Vec<Finding> {
    let mut found = Vec::new();
    let full: Vec<&str> = pools
        .iter()
        .filter(|pool| pool.full)
        .map(|pool| pool.project.as_str())
        .collect();
    let top = of("ready", answer)
        .into_iter()
        .find(|item| !full.contains(&item.project.as_str()));
    if let Some(top) = top.filter(|_| room.fits) {
        let others: Vec<&str> = if top.alone {
            answer
                .tasks
                .iter()
                .filter(|task| task.projects.contains(&top.project))
                .map(|task| task.task.as_str())
                .collect()
        } else {
            Vec::new()
        };
        let alone = if others.is_empty() {
            String::new()
        } else {
            format!(
                "; it runs alone: hold {}'s other open tasks ({}) first",
                top.project,
                others.join(", ")
            )
        };
        let next = format!("team-open --queued {}", top.proposal);
        found.push(Finding {
            task: None,
            kind: "queue-ready".to_owned(),
            session: None,
            name: None,
            text: format!(
                "queue: {}: open {} ({}, priority {}, {}): {}{alone}; next: {next}",
                room.says,
                top.proposal,
                top.project,
                top.priority,
                top.size,
                cut(&top.summary)
            ),
            next,
        });
    }
    if !answer.problems.is_empty() {
        let next = "fix each proposal team queue check names".to_owned();
        let first: Vec<String> = answer.problems.iter().take(2).map(problem_line).collect();
        found.push(Finding {
            task: None,
            kind: "queue".to_owned(),
            session: None,
            name: None,
            text: format!(
                "queue: {} in the queue: {}; next: {next}",
                count(answer.problems.len(), "problem"),
                first.join("; ")
            ),
            next,
        });
    }
    let coordinators = answer
        .findings
        .iter()
        .filter(|finding| finding.owner != Owner::Daniel.as_str());
    found.extend(coordinators.map(|finding| Finding {
        task: None,
        kind: finding.kind.clone(),
        session: None,
        name: None,
        next: finding.next.clone(),
        text: finding.text.clone(),
    }));
    found
}

fn waits(n: usize, what: &str) -> String {
    format!("{} wait{}", count(n, what), if n == 1 { "s" } else { "" })
}

fn summary(answer: &QueueAnswer, zone: &Shown) -> String {
    let ready = of("ready", answer).len();
    let mut said = vec![if ready == 0 {
        "nothing ready".to_owned()
    } else {
        format!("{ready} ready")
    }];
    let behind: BTreeSet<&String> = answer
        .roots
        .iter()
        .flat_map(|root| &root.proposals)
        .collect();
    if !behind.is_empty() {
        let roots: Vec<String> = answer
            .roots
            .iter()
            .map(|root| {
                let since = root.since.as_deref().map_or_else(String::new, |at| {
                    let shown = at.parse::<Timestamp>().map_or_else(
                        |_| at.to_owned(),
                        |at| format!("{} {}", zone.day(at), zone.clock(at)),
                    );
                    format!(" since {shown}")
                });
                format!("{} on {}{since}", root.proposals.len(), root.target)
            })
            .collect();
        said.push(format!(
            "{}: {}",
            waits(behind.len(), "approved proposal"),
            roots.join(", ")
        ));
    }
    let daniels: usize = answer
        .findings
        .iter()
        .filter(|finding| finding.owner == Owner::Daniel.as_str())
        .map(|finding| finding.proposals.len())
        .sum();
    if daniels > 0 {
        said.push(format!(
            "{} on Daniel's approval",
            waits(daniels, "proposal")
        ));
    }
    said.join("; ")
}

#[must_use]
pub fn listed(answer: &QueueAnswer, room: Room, pools: &[Pool], zone: &Shown) -> Listed {
    let mut room = room;
    if room.fits && !pools.is_empty() {
        let said: Vec<&str> = pools.iter().map(|pool| pool.says.as_str()).collect();
        room.says = format!("{}; {}", room.says, said.join("; "));
    }
    Listed {
        schema: SCHEMA,
        findings: findings(&room, answer, pools),
        room,
        summary: summary(answer, zone),
        roots: answer.roots.clone(),
        ready: of("ready", answer),
        waiting: of("waiting", answer),
        opened: of("opened", answer),
        unranked: of("unranked", answer),
        problems: answer.problems.clone(),
    }
}

fn age(days: u64) -> String {
    match days {
        0 => "under a day".to_owned(),
        1 => "1 day".to_owned(),
        days => format!("{days} days"),
    }
}

fn label(item: &QueueItem) -> String {
    let guarded = item
        .guarded
        .as_ref()
        .map(|guarded| format!(", guarded: {guarded}"))
        .unwrap_or_default();
    let path = item
        .path
        .as_ref()
        .map(|path| format!(", path: {path}"))
        .unwrap_or_default();
    let alone = if item.alone { ", alone" } else { "" };
    format!(
        "({}, priority {}, {}{path}{guarded}{alone})",
        item.project, item.priority, item.size
    )
}

fn reasons(item: &QueueItem) -> String {
    reasons_of(&item.reasons, item.waits.as_ref())
}

#[must_use]
pub fn reasons_of(reasons: &[String], waits: Option<&QueueWait>) -> String {
    reasons
        .iter()
        .map(|reason| match waits {
            Some(waits) if *reason == waits.text => format!("{reason} ({})", age(waits.days)),
            _ => reason.clone(),
        })
        .collect::<Vec<_>>()
        .join(", ")
}

#[must_use]
pub fn text(listed: &Listed, answer: &QueueAnswer) -> String {
    let mut lines = vec![listed.room.says.clone(), listed.summary.clone()];
    let taken = |item: &QueueItem, lines: &mut Vec<String>| {
        for id in &item.takes {
            if let Some(taken) = answer.items.iter().find(|known| known.proposal == *id) {
                lines.push(format!("   - takes {}: {}", taken.proposal, taken.summary));
            }
        }
    };
    let mut section = |title: &str, items: &[QueueItem], line: &dyn Fn(&QueueItem) -> String| {
        if items.is_empty() {
            return;
        }
        lines.extend([String::new(), format!("## {title}"), String::new()]);
        for item in items {
            lines.push(line(item));
            taken(item, &mut lines);
        }
    };
    section("Ready, ranked", &listed.ready, &|item| {
        format!(
            "{}. {} {}: {}",
            item.rank.unwrap_or_default(),
            item.proposal,
            label(item),
            item.summary
        )
    });
    section("Waiting", &listed.waiting, &|item| {
        format!(
            "- {} {}: {}; waits for {}",
            item.proposal,
            label(item),
            item.summary,
            reasons(item)
        )
    });
    section("Opened", &listed.opened, &|item| {
        format!(
            "- {} ({}, {}): {}",
            item.proposal,
            item.project,
            item.opened.as_deref().unwrap_or_default(),
            item.summary
        )
    });
    let unranked = of("unranked", answer);
    section("Unranked", &unranked, &|item| {
        format!("- {}: {}", item.proposal, item.problems.join("; "))
    });
    lines.join("\n") + "\n"
}

#[must_use]
pub fn check_text(answer: &QueueAnswer) -> String {
    answer
        .problems
        .iter()
        .map(|problem| problem_line(problem) + "\n")
        .collect()
}

pub(crate) fn ran(
    platform: &dyn Platform,
    spec: ProcessSpec,
    name: &str,
    limit: Duration,
) -> Result<Result<String, String>, Error> {
    let child = match platform.spawn(&spec) {
        Ok(child) => child,
        Err(error) => return Ok(Err(error.to_string())),
    };
    let finished = platform.finish(child, Some(limit))?;
    Ok(match finished.status {
        None => Err(format!(
            "{name} did not answer in {} seconds",
            limit.as_secs()
        )),
        Some(status) if status.success() => Ok(finished.stdout),
        Some(_) => Err(finished
            .stderr
            .lines()
            .rfind(|line| !line.trim().is_empty())
            .map_or_else(
                || format!("{name} failed with no reason given"),
                str::to_owned,
            )),
    })
}

fn tildes(text: &str) -> String {
    match std::env::var("HOME") {
        Ok(home) if !home.is_empty() => text.replace(&format!("{home}/"), "~/"),
        _ => text.to_owned(),
    }
}

pub(crate) fn object(text: &str, name: &str, schema: &str) -> Result<Value, String> {
    let no_object = || format!("{name} is no {schema} object");
    let value = serde_json::from_str::<Value>(text).map_err(|_| no_object())?;
    if let Some(error) = value.get("error").and_then(Value::as_str) {
        return Err(error.to_owned());
    }
    if value.get("schema").and_then(Value::as_str) == Some(schema) {
        Ok(value)
    } else {
        Err(no_object())
    }
}

pub(crate) fn script(bin: &Path, name: &str, arguments: &[&str]) -> ProcessSpec {
    let mut spec = ProcessSpec::new(bin.join(name)).args(arguments.iter().map(OsString::from));
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    spec
}

pub fn capacity(
    platform: &dyn Platform,
    bin: &Path,
    plan: Option<&Path>,
) -> Result<Capacity, Error> {
    let run = |sub: &str| -> Result<Result<Value, String>, Error> {
        let name = format!("team-capacity {sub} --json's output");
        let schema = if sub == "plan" {
            PLAN_SCHEMA
        } else {
            COSTS_SCHEMA
        };
        Ok(
            match ran(
                platform,
                script(bin, "team-capacity", &[sub, "--json"]),
                &format!("team-capacity {sub}"),
                CAPACITY_LIMIT,
            )? {
                Ok(text) => object(&text, &name, schema),
                Err(why) => Err(tildes(&why)),
            },
        )
    };
    let plan = match plan {
        None => run("plan")?,
        Some(file) => match std::fs::read_to_string(file) {
            Ok(text) => object(&text, &file.display().to_string(), PLAN_SCHEMA),
            Err(_) => Err(format!("no plan at {}", file.display())),
        },
    };
    Ok(Capacity {
        plan,
        costs: run("costs")?,
    })
}

fn max_trees(primary: &Path) -> u64 {
    let mut file = primary.join("treehouse.toml");
    if !file.is_file() {
        file = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_default()
            .join(".config/treehouse/config.toml");
    }
    std::fs::read_to_string(file)
        .ok()
        .and_then(|text| {
            text.lines()
                .take_while(|line| !line.trim_start().starts_with('['))
                .find_map(|line| {
                    let (key, value) = line.split_once('=')?;
                    (key.trim() == "max_trees").then_some(())?;
                    let digits: String = value
                        .trim_start()
                        .chars()
                        .take_while(char::is_ascii_digit)
                        .collect();
                    digits.parse().ok()
                })
        })
        .unwrap_or(MAX_TREES)
}

fn slots(text: &str) -> Option<(u64, u64)> {
    let Value::Array(slots) = serde_json::from_str::<Value>(text).ok()? else {
        return None;
    };
    let slots: Vec<&Value> = slots
        .iter()
        .filter(|slot| slot.get("path").and_then(Value::as_str).is_some())
        .collect();
    let free = slots
        .iter()
        .filter(|slot| slot.get("status").and_then(Value::as_str) == Some("available"))
        .count();
    Some((slots.len() as u64, free as u64))
}

pub fn pools(platform: &dyn Platform, projects: &[String]) -> Result<Vec<Pool>, Error> {
    let mut full = Vec::new();
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default();
    let Ok(registry) = platform
        .team_home()
        .and_then(|team_home| team_platform::config::registry(platform, &team_home))
    else {
        return Ok(full);
    };
    for project in projects {
        let Some(facts) = registry.get(project) else {
            break;
        };
        if facts.pool.provider != Provider::Treehouse {
            break;
        }
        let primary = PathBuf::from(facts.primary(&home));
        let mut spec = ProcessSpec::new("treehouse").args(["status", "--json"]);
        spec.directory = Some(primary.clone());
        spec.stdout = Stdio::Capture;
        spec.stderr = Stdio::Capture;
        let Some((count, free)) = ran(platform, spec, "treehouse status", PROGRAM_LIMIT)?
            .ok()
            .and_then(|text| slots(&text))
        else {
            full.push(Pool {
                project: project.clone(),
                full: false,
                says: format!(
                    "{project}'s pool cannot be read (treehouse status --json did not answer)"
                ),
            });
            break;
        };
        let max = max_trees(&primary);
        if free > 0 || count < max {
            break;
        }
        full.push(Pool {
            project: project.clone(),
            full: true,
            says: format!(
                "{project}'s pool is full ({count} of {}, none free)",
                count_of(max, "tree")
            ),
        });
    }
    Ok(full)
}

pub fn warnings(
    platform: &dyn Platform,
    lib: &Path,
    answer: &QueueAnswer,
) -> Result<Vec<String>, Error> {
    let settings = lib
        .parent()
        .and_then(Path::parent)
        .map(|code| code.join("settings"))
        .unwrap_or_default();
    let names: Vec<String> = answer
        .items
        .iter()
        .filter(|item| item.opened.is_none())
        .map(|item| {
            format!(
                "{}\t{}\t{}",
                item.proposal,
                item.size,
                item.path.as_deref().unwrap_or_default()
            )
        })
        .collect();
    if names.is_empty() {
        return Ok(Vec::new());
    }
    let mut files: Vec<OsString> = std::fs::read_dir(&settings)
        .map(|entries| {
            entries
                .filter_map(Result::ok)
                .map(|entry| entry.path())
                .filter(|path| {
                    path.extension()
                        .is_some_and(|extension| extension == "json")
                })
                .map(PathBuf::into_os_string)
                .collect()
        })
        .unwrap_or_default();
    files.sort();
    let unchecked = || {
        format!(
            "team queue: cannot check the queued names against the workers' deny rules in {}",
            settings.display()
        )
    };
    if files.is_empty() {
        return Ok(vec![unchecked()]);
    }
    let program = r#"include "branch-names";
deny_rules(false) as $rules
| $ARGS.positional[] | split("\t") as [$id, $size, $path]
| queued_task($size; $path).type as $type
| proposal_slug($id) as $slug
| refusing_slug($rules; $type; "T<n>"; $slug) // empty
| "team queue: warning: proposal \($id): \(rule_label) matches the branch team-open --queued makes of it, so workers would be refused calls naming it; propose it again under another id"
  + (suggested_slug($rules; $type; "T<n>"; $slug) | if . == null then "" else ", such as \(.)" end)"#;
    let mut arguments: Vec<OsString> = ["-rn", "-L"].map(OsString::from).to_vec();
    arguments.push(lib.as_os_str().to_owned());
    arguments.push(program.into());
    arguments.extend(files);
    arguments.push("--args".into());
    arguments.extend(names.into_iter().map(OsString::from));
    let mut spec = ProcessSpec::new("jq").args(arguments);
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    Ok(match ran(platform, spec, "jq", PROGRAM_LIMIT)? {
        Ok(text) => text.lines().map(str::to_owned).collect(),
        Err(_) => vec![unchecked()],
    })
}

pub fn json<T: Serialize>(value: &T) -> Result<String, Error> {
    serde_json::to_string(value)
        .map(|text| text + "\n")
        .map_err(|error| Error::from(TeamdReason::AnswerNotSerialized(error.to_string())))
}

#[cfg(test)]
mod tests {
    use super::{PLAN_SCHEMA, object};

    #[test]
    fn team_capacitys_output_is_its_error_text_or_an_object_of_the_schema_else_refused() {
        let named = |text: &str| object(text, "out", PLAN_SCHEMA);
        assert_eq!(
            named(r#"{"error": "no plan yet", "schema": "x"}"#),
            Err("no plan yet".to_owned())
        );
        let refused = Err(format!("out is no {PLAN_SCHEMA} object"));
        for text in ["", "[1]", r#"{"error": 1}"#, r#"{"schema": "other"}"#] {
            assert_eq!(named(text), refused, "{text}");
        }
        let plan = format!(r#"{{"schema": "{PLAN_SCHEMA}", "n": 1}}"#);
        assert_eq!(
            named(&plan).ok().and_then(|value| value.get("n").cloned()),
            Some(serde_json::json!(1))
        );
    }
}
