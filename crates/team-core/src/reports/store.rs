//! The reports teamd judged, each beside its verdict, under `<team home>/tasks/<T>/reports/`:
//! outside every worktree, so no session can write a report or a verdict there.

use std::path::Path;

use serde::de::DeserializeOwned;
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::TaskId;
use team_model::report::{Report, Verdict, report_path, reports_dir, verdict_path};
use team_platform::Platform;

/// What teamd holds under a report's id when the report comes in.
#[derive(Debug, Clone, PartialEq)]
pub enum Prior {
    /// Nothing: the report is judged.
    New,
    /// The same report, with no verdict: it is judged again, its keyed append logging nothing twice.
    Unjudged,
    /// The same report and its verdict, which answers it again.
    Judged(Verdict),
}

/// Keeps `report` and then `verdict`, each by a temporary file and a rename.
pub fn keep(
    platform: &dyn Platform,
    home: &Path,
    task: &TaskId,
    report: &Report,
    verdict: Option<&Verdict>,
) -> Result<(), Error> {
    let directory = reports_dir(home, task);
    std::fs::create_dir_all(&directory).map_err(|error| {
        Error::unavailable(Reason::PathUnavailable {
            action: FileAction::CreateDirectory,
            path: directory.clone(),
            cause: error.to_string(),
        })
    })?;
    platform.replace_atomically(&report_path(&directory, &report.id), &json(report)?)?;
    if let Some(verdict) = verdict {
        platform.replace_atomically(&verdict_path(&directory, &report.id), &json(verdict)?)?;
    }
    Ok(())
}

/// The report teamd keeps under `id`, and its verdict when it has one.
pub fn kept(
    platform: &dyn Platform,
    home: &Path,
    task: &TaskId,
    id: &str,
) -> Result<Option<(Report, Option<Verdict>)>, Error> {
    let directory = reports_dir(home, task);
    let Some(report) = read(platform, &report_path(&directory, id))? else {
        return Ok(None);
    };
    let verdict = read(platform, &verdict_path(&directory, id))?;
    Ok(Some((report, verdict)))
}

/// Whether `report` is new, or the report teamd keeps under its id; another report under a kept
/// id is refused.
pub fn prior(
    platform: &dyn Platform,
    home: &Path,
    task: &TaskId,
    report: &Report,
) -> Result<Prior, Error> {
    match kept(platform, home, task, &report.id)? {
        None => Ok(Prior::New),
        Some((held, _)) if held != *report => Err(Error::refused(Reason::ReportIdTaken {
            task: task.to_string(),
            id: report.id.clone(),
        })),
        Some((_, None)) => Ok(Prior::Unjudged),
        Some((_, Some(verdict))) => Ok(Prior::Judged(verdict)),
    }
}

fn json<T: serde::Serialize>(value: &T) -> Result<Vec<u8>, Error> {
    let mut bytes = serde_json::to_vec_pretty(value).map_err(|error| {
        Error::bug(Reason::ReportUnreadable {
            path: "-".into(),
            problem: error.to_string(),
        })
    })?;
    bytes.push(b'\n');
    Ok(bytes)
}

fn read<T: DeserializeOwned>(platform: &dyn Platform, path: &Path) -> Result<Option<T>, Error> {
    let Some(bytes) = platform.read(path)? else {
        return Ok(None);
    };
    serde_json::from_slice(&bytes).map(Some).map_err(|problem| {
        Error::refused(Reason::ReportUnreadable {
            path: path.to_path_buf(),
            problem: problem.to_string(),
        })
    })
}
