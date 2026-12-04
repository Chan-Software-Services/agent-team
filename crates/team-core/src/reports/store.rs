use std::path::Path;

use serde::de::DeserializeOwned;
use team_model::error::{Error, FileAction, Reason};
use team_model::ids::TaskId;
use team_model::report::{
    REPORT_SUFFIX, REPORTS, Report, Verdict, is_report_id, report_path, reports_dir, verdict_path,
};
use team_platform::Platform;

#[derive(Debug, Clone, PartialEq)]
pub enum Prior {
    New,
    Unjudged,
    Judged(Verdict),
}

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
    match verdict {
        Some(verdict) => keep_verdict(platform, home, task, verdict),
        None => Ok(()),
    }
}

pub fn keep_verdict(
    platform: &dyn Platform,
    home: &Path,
    task: &TaskId,
    verdict: &Verdict,
) -> Result<(), Error> {
    let directory = reports_dir(home, task);
    platform.replace_atomically(&verdict_path(&directory, &verdict.id), &json(verdict)?)
}

#[must_use]
pub fn unjudged(home: &Path) -> Vec<(TaskId, String)> {
    let Ok(entries) = std::fs::read_dir(home.join(".scratch").join(REPORTS)) else {
        return Vec::new();
    };
    let mut tasks: Vec<TaskId> = entries
        .filter_map(Result::ok)
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter_map(|name| TaskId::new(name).ok())
        .collect();
    tasks.sort_by(|left, right| left.as_str().cmp(right.as_str()));
    let mut found = Vec::new();
    for task in tasks {
        let directory = reports_dir(home, &task);
        let Ok(entries) = std::fs::read_dir(&directory) else {
            continue;
        };
        let mut ids: Vec<String> = entries
            .filter_map(Result::ok)
            .filter_map(|entry| entry.file_name().into_string().ok())
            .filter_map(|name| name.strip_suffix(REPORT_SUFFIX).map(str::to_owned))
            .filter(|id| is_report_id(id) && !verdict_path(&directory, id).exists())
            .collect();
        ids.sort();
        found.extend(ids.into_iter().map(|id| (task.clone(), id)));
    }
    found
}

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
