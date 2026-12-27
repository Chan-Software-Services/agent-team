use std::cell::RefCell;
use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;

use serde_json::Value;
use team_core::items;
use team_model::consult::{self, Checked, Cited, PlanFile, Purpose, Request, is_plan_ask};
use team_model::error::{Error, ItemReason, TeamdReason};
use team_model::event::Opened;
use team_model::ids::{TaskId, Ts};
use team_model::lease::POSTS;
use team_platform::files::FileKind;

use crate::api::Shared;
use crate::consults;
use crate::posts;
use crate::staged::{self, StagedAttachment};

pub(crate) struct Consulted {
    pub(crate) text: String,
    pub(crate) records: Vec<StagedAttachment>,
    pub(crate) cited: Vec<Cited>,
}

pub(crate) async fn check(
    shared: &Arc<Shared>,
    task: Option<&TaskId>,
    id: &str,
    text: &str,
    events: &[Value],
) -> Result<Consulted, Error> {
    posts::lease_refusal(shared, POSTS).await?;
    let evidence = consults::evidence(shared).await?;
    let plan = match task {
        Some(task) if is_plan_ask(id) => plan_files(shared, task, events).await?,
        Some(_) | None => Vec::new(),
    };
    let home = shared.platform.team_home()?;
    let platform = Arc::clone(&shared.platform);
    let purpose = Purpose::Ask { id: id.to_owned() };
    let (task, text) = (task.cloned(), text.to_owned());
    let judged = tokio::task::spawn_blocking(move || {
        let read = RefCell::new(BTreeMap::new());
        let request = Request {
            purpose: &purpose,
            task: task.as_ref(),
            text: &text,
            report: None,
            consulted: &evidence.consulted,
            cited: &evidence.cited,
            plan: &plan,
        };
        let checked = consult::check(&request, &|line| {
            let path = consult::record_path(line.task.as_ref(), &line.record);
            let bytes = platform.read(&home.join(&path)).ok().flatten()?;
            read.borrow_mut().insert(path, bytes.clone());
            Some(bytes)
        });
        (checked, read.into_inner())
    })
    .await
    .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?;
    match judged {
        (
            Ok(Checked {
                text,
                attach,
                cited,
            }),
            mut read,
        ) => {
            let files = attach
                .iter()
                .filter_map(|attachment| {
                    let name = Path::new(&attachment.path).file_name()?;
                    let bytes = read.remove(&attachment.path)?;
                    Some((name.to_string_lossy().into_owned(), bytes))
                })
                .collect();
            Ok(Consulted {
                text,
                records: staged::records(shared, files).await?,
                cited,
            })
        }
        (Err(problems), _) => Err(Error::from(ItemReason::AskRefused(format!(
            "the question's consult lines are refused:\n- {}",
            problems.join("\n- ")
        )))),
    }
}

pub(crate) fn lines(cited: &[Cited], at: &str) -> Vec<Value> {
    cited
        .iter()
        .map(|cited| {
            let task = cited.task.clone().unwrap_or_else(TaskId::team);
            serde_json::json!({
                "ts": at, "task": task, "event": "consult-cited",
                "record": cited.record, "recommends": cited.recommends, "by": cited.by,
            })
        })
        .collect()
}

pub(crate) async fn plan_files(
    shared: &Arc<Shared>,
    task: &TaskId,
    events: &[Value],
) -> Result<Vec<PlanFile>, Error> {
    let home = shared.platform.team_home()?;
    let mut files = vec![home.join("tasks").join(task.as_str()).join("plan.md")];
    let project = events
        .iter()
        .find(|event| event.get("event").and_then(Value::as_str) == Some(Opened::KIND))
        .and_then(|opened| opened.get("project").and_then(Value::as_str));
    if let Some(project) = project {
        let login = std::env::var("HOME").unwrap_or_default();
        let worktree = items::open_worktrees_by_project(events, &login)
            .into_iter()
            .rev()
            .find(|(of, _)| of == project)
            .map(|(_, worktree)| worktree)
            .filter(|worktree| {
                shared
                    .platform
                    .file_state(Path::new(worktree))
                    .ok()
                    .flatten()
                    .is_some_and(|state| state.kind == FileKind::Directory)
            });
        if let Some(worktree) = worktree {
            let registry = posts::registry(shared)
                .await?
                .map_err(|why| Error::from(ItemReason::AskRefused(why)))?;
            let task_dir = registry
                .get(project)
                .map(|found| found.task_dir.trim_end_matches('/').to_owned())
                .ok_or_else(|| {
                    Error::from(ItemReason::AskRefused(format!(
                        "team project: unknown project '{project}'; known: {}",
                        registry.names().join(", ")
                    )))
                })?;
            let dir = Path::new(&worktree).join(&task_dir);
            files.push(dir.join("spec.md"));
            files.push(dir.join("scope.txt"));
        }
    }
    Ok(files
        .into_iter()
        .filter_map(|path| {
            let state = shared
                .platform
                .file_state(&path)
                .ok()
                .flatten()
                .filter(|state| state.kind == FileKind::File)?;
            let name = path.file_name()?.to_string_lossy().into_owned();
            Some(PlanFile {
                name,
                modified: Ts::at(state.modified),
            })
        })
        .collect())
}
