#![forbid(unsafe_code)]

mod allowlist;
mod baseline;
mod config;
mod error;
mod language;
mod listing;
mod project;
mod source;

use std::path::Path;

use tree_sitter_css as _;
use tree_sitter_html as _;
use tree_sitter_javascript as _;
use tree_sitter_python as _;
use tree_sitter_typescript as _;

pub use baseline::Violation;
pub use error::Error;
pub use listing::Listing;

use baseline::Baseline;
use listing::ListedFile;
use project::Project;

pub fn check(directory: &Path) -> Result<Vec<Violation>, Error> {
    let project = Project::discover(directory)?;
    let baseline = project.baseline()?;
    Ok(baseline::compare(&project.counts()?, &baseline))
}

pub fn lower_baseline(directory: &Path) -> Result<Vec<Violation>, Error> {
    let project = Project::discover(directory)?;
    let baseline = project.baseline()?;
    let counts = project.counts()?;
    let refusals: Vec<Violation> = baseline::compare(&counts, &baseline)
        .into_iter()
        .filter(Violation::forbids_lowering)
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
            Ok(comments) => listing.files.push(ListedFile {
                lines: source::lines_spanned(&comments),
                baseline: baseline.allowed(&file.path),
                language: file.language.name,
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
