use std::path::Path;

use jiff::civil::Date;
use team_api::wire::{
    MemoryDueAnswer, MemoryDueCounts, MemoryDueFinding, MemoryDueLimits, MemoryDueProject,
    MemoryDueQuery, MemoryDueReview,
};
use team_core::memory::gather::{Facts, Gathered};
use team_core::replay::Replay;
use team_model::error::{Error, ItemReason};
use team_model::memory::due::{
    Call, DAYS_A_RULE_WAITS, DAYS_BETWEEN_CHECKS, DAYS_BETWEEN_REVIEWS, ROWS_A_REVIEW, Review,
};
use team_platform::{Platform, config};

const SCHEMA: &str = "team-memory-due/1";
const FINDING: &str = "memory-due";
const NEXT: &str = "run the memory-review skill";

pub fn answer(
    platform: &dyn Platform,
    home: &Path,
    replay: &Replay,
    query: &MemoryDueQuery,
    now: jiff::Timestamp,
) -> Result<MemoryDueAnswer, Error> {
    if query.list && query.projects.len() != 1 {
        return Err(Error::from(ItemReason::MemoryRefused(
            "a list is of one project".to_owned(),
        )));
    }
    let registry = config::registry(platform, home)?;
    let facts = Facts {
        platform,
        home,
        registry: &registry,
        replay,
        now,
    };
    let today = facts.today();
    let named: Vec<&str> = if query.projects.is_empty() {
        registry.names()
    } else {
        query.projects.iter().map(String::as_str).collect()
    };
    let gathered = named
        .into_iter()
        .map(|project| facts.gather(project))
        .collect::<Result<Vec<Gathered>, Error>>()?;
    let projects: Vec<MemoryDueProject> = gathered.iter().map(|one| project(one, today)).collect();
    let rows = query.limit.unwrap_or(ROWS_A_REVIEW);
    Ok(MemoryDueAnswer {
        schema: SCHEMA.to_owned(),
        limits: MemoryDueLimits {
            days_between_checks: DAYS_BETWEEN_CHECKS,
            days_a_rule_waits: DAYS_A_RULE_WAITS,
            rows_a_review: ROWS_A_REVIEW,
            days_between_reviews: DAYS_BETWEEN_REVIEWS,
        },
        findings: projects.iter().filter_map(finding).collect(),
        list: query.list.then(|| {
            gathered
                .iter()
                .map(|one| one.project.list(today, rows))
                .collect()
        }),
        projects,
    })
}

fn project(gathered: &Gathered, today: Date) -> MemoryDueProject {
    let project = &gathered.project;
    let answer = project.answer(today);
    let review = |review: &Review| MemoryDueReview {
        task: review.task.to_string(),
        opened: review.opened.to_string(),
    };
    let open = project.open_review().map(|review| review.task.to_string());
    let (open, reason) = match answer.call {
        Call::Open(task) => (Some(task.to_string()), None),
        Call::Due(why) => (open, Some(why.to_string())),
        Call::NotDue => (open, None),
    };
    MemoryDueProject {
        project: project.name.clone(),
        directories: gathered.directories.clone(),
        memories: project.memories.len(),
        waiting_rules: project.rules.len(),
        due: MemoryDueCounts {
            ended: answer.due.ended,
            unreadable: answer.due.unreadable,
            unchecked: answer.due.unchecked,
            aged: answer.due.aged,
            rules: answer.due.rules,
        },
        late_days: answer.late_days,
        asked: answer.asked,
        standing: project.last_standing_read().map(review),
        last: project.last_review().map(review),
        open,
        review_due: reason.is_some(),
        reason,
    }
}

fn finding(project: &MemoryDueProject) -> Option<MemoryDueFinding> {
    let reason = project.reason.as_ref()?;
    Some(MemoryDueFinding {
        task: None,
        kind: FINDING.to_owned(),
        session: project.project.clone(),
        name: None,
        next: NEXT.to_owned(),
        text: format!(
            "memory review due for {}: {} due of {} memories and {} waiting rules, oldest check {} days late, {reason}: {NEXT}",
            project.project,
            project.due.total(),
            project.memories,
            project.waiting_rules,
            project.late_days,
        ),
    })
}
