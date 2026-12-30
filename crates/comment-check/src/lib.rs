#![forbid(unsafe_code)]

mod adr;
mod allowlist;
mod baseline;
mod config;
mod describes;
mod error;
mod language;
mod listing;
mod project;
mod shell;
mod source;
mod vue;
mod width;

use std::path::Path;

pub use baseline::Violation;
pub use describes::{Unresolved, resolve};
pub use error::Error;
pub use listing::Listing;
pub use width::{Finding, is_shell};

use baseline::{Base, Baseline};
use listing::ListedFile;
use project::Project;

pub fn check(directory: &Path, base: Option<&str>) -> Result<Vec<Violation>, Error> {
    let project = Project::discover(directory)?;
    let baseline = project.baseline()?;
    let bounds = base_at(&project, base)?;
    let mut violations = baseline::compare(&project.counts()?, &baseline, base, bounds.as_ref());
    violations.extend(adr::check(&project)?);
    violations.sort_by(|one, other| one.path().cmp(other.path()));
    Ok(violations)
}

pub fn lower_baseline(directory: &Path, base: Option<&str>) -> Result<Vec<Violation>, Error> {
    let project = Project::discover(directory)?;
    let baseline = project.baseline()?;
    let base = base_at(&project, base)?;
    let counts = project.counts()?;
    let allowed = match &base {
        Some(base) => base.bounds(counts.keys()),
        None => baseline,
    };
    let refusals: Vec<Violation> = baseline::compare(&counts, &allowed, None, None)
        .into_iter()
        .filter(Violation::forbids_lowering)
        .map(|refusal| match &base {
            Some(base) => base.blame_lag(refusal),
            None => refusal,
        })
        .collect();
    if !refusals.is_empty() {
        return Ok(refusals);
    }
    write_unless_refused(&project, Baseline::of(&counts))
}

pub fn first_baseline(directory: &Path) -> Result<Vec<Violation>, Error> {
    let project = Project::discover(directory)?;
    if project.has_baseline() {
        return Ok(vec![Violation::BaselineExists]);
    }
    write_unless_refused(&project, Baseline::of(&project.counts()?))
}

pub fn list(directory: &Path, paths: &[String]) -> Result<Listing, Error> {
    let project = Project::discover(directory)?;
    let under = paths
        .iter()
        .map(|path| project.root_relative(path))
        .collect::<Result<Vec<_>, _>>()?;
    let baseline = project.baseline_if_any()?;
    let wanted = |path: &str| under.is_empty() || under.iter().any(|above| is_within(path, above));
    let mut listing = Listing {
        files: Vec::new(),
        unreadable: Vec::new(),
    };
    for file in project.checked_files(wanted)? {
        match file.counted {
            Ok((reader, comments)) => listing.files.push(ListedFile {
                lines: source::lines_spanned(&comments),
                baseline: baseline.allowed(&file.path),
                language: reader.name(),
                path: file.path,
                comments,
            }),
            Err(why) => listing.unreadable.push(Violation::Unreadable {
                path: file.path,
                why,
            }),
        }
    }
    Ok(listing)
}

pub fn width(
    directory: &Path,
    paths: &[String],
    staged: bool,
    base: Option<&str>,
) -> Result<Vec<Finding>, Error> {
    let project = Project::discover(directory)?;
    let under = paths
        .iter()
        .map(|path| project.root_relative(path))
        .collect::<Result<Vec<_>, _>>()?;
    let wanted = |path: &str| under.is_empty() || under.iter().any(|above| is_within(path, above));
    width::judge(&project, wanted, staged, base)
}

pub fn fix_width(directory: &Path, paths: &[String]) -> Result<Vec<Finding>, Error> {
    let project = Project::discover(directory)?;
    let under = paths
        .iter()
        .map(|path| project.root_relative(path))
        .collect::<Result<Vec<_>, _>>()?;
    let wanted = |path: &str| under.is_empty() || under.iter().any(|above| is_within(path, above));
    width::fix(&project, wanted)
}

fn base_at(project: &Project, rev: Option<&str>) -> Result<Option<Base>, Error> {
    Ok(rev.map(|rev| project.base(rev)).transpose()?.flatten())
}

fn is_within(path: &str, above: &str) -> bool {
    above.is_empty()
        || path
            .strip_prefix(above)
            .is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
}

fn write_unless_refused(
    project: &Project,
    baseline: Result<Baseline, Vec<Violation>>,
) -> Result<Vec<Violation>, Error> {
    match baseline {
        Ok(baseline) => project.write_baseline(&baseline).map(|()| Vec::new()),
        Err(refusals) => Ok(refusals),
    }
}
