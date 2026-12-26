use std::cmp::Ordering;
use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::describes::Unresolved;
use crate::error::Error;

pub(crate) const BASELINE_FILE: &str = "comment-check-baseline.json";

pub(crate) type Counts = BTreeMap<String, Result<usize, String>>;

#[derive(Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Baseline {
    files: BTreeMap<String, usize>,
}

impl Baseline {
    pub(crate) fn parse(text: &str) -> Result<Self, Error> {
        serde_json::from_str(text).map_err(|why| Error::new(format!("{BASELINE_FILE}: {why}")))
    }

    pub(crate) fn of(counts: &Counts) -> Result<Self, Vec<Violation>> {
        let mut files = BTreeMap::new();
        let mut unreadable = Vec::new();
        for (path, count) in counts {
            match count {
                Ok(0) => {}
                Ok(lines) => {
                    files.insert(path.clone(), *lines);
                }
                Err(why) => unreadable.push(Violation::Unreadable {
                    path: path.clone(),
                    why: why.clone(),
                }),
            }
        }
        if unreadable.is_empty() {
            Ok(Self { files })
        } else {
            Err(unreadable)
        }
    }

    pub(crate) fn allowed(&self, path: &str) -> usize {
        self.files.get(path).copied().unwrap_or(0)
    }

    pub(crate) fn to_text(&self) -> Result<String, Error> {
        serde_json::to_string_pretty(self)
            .map(|json| json + "\n")
            .map_err(|why| Error::new(format!("cannot write {BASELINE_FILE}: {why}")))
    }
}

pub(crate) struct Base {
    pub(crate) rev: String,
    pub(crate) tip: Committed,
    pub(crate) forked_from: Option<Committed>,
}

pub(crate) struct Committed {
    pub(crate) baseline: Baseline,
    pub(crate) paths: BTreeSet<String>,
    pub(crate) renamed_from: BTreeMap<String, String>,
}

impl Committed {
    fn bound(&self, path: &str) -> Option<usize> {
        let committed_path = match self.renamed_from.get(path) {
            Some(old) => old.as_str(),
            None => self.paths.get(path)?.as_str(),
        };
        Some(self.baseline.allowed(committed_path))
    }
}

impl Base {
    pub(crate) fn bounds<'a>(&self, paths: impl Iterator<Item = &'a String>) -> Baseline {
        Baseline {
            files: paths
                .filter_map(|path| Some((path.clone(), self.tip.bound(path)?)))
                .collect(),
        }
    }

    fn raised(&self, path: &str, entry: usize) -> Option<Violation> {
        let bound = self.tip.bound(path);
        (entry > bound.unwrap_or(0)).then(|| {
            self.behind(path, entry)
                .unwrap_or_else(|| Violation::Raised {
                    path: path.to_owned(),
                    entry,
                    rev: self.rev.clone(),
                    bound,
                })
        })
    }

    pub(crate) fn blame_lag(&self, refusal: Violation) -> Violation {
        if let Violation::Above { path, lines, .. } = &refusal
            && let Some(behind) = self.behind(path, *lines)
        {
            return behind;
        }
        refusal
    }

    fn behind(&self, path: &str, lines: usize) -> Option<Violation> {
        let forked_from = self.forked_from.as_ref()?;
        (lines <= forked_from.bound(path)?).then(|| Violation::Behind {
            path: path.to_owned(),
            rev: self.rev.clone(),
            bound: self.tip.bound(path),
        })
    }
}

pub enum Violation {
    Above {
        path: String,
        lines: usize,
        allowed: usize,
    },
    Below {
        path: String,
        lines: usize,
        allowed: usize,
        base: Option<String>,
    },
    NotChecked {
        path: String,
        base: Option<String>,
    },
    Raised {
        path: String,
        entry: usize,
        rev: String,
        bound: Option<usize>,
    },
    Behind {
        path: String,
        rev: String,
        bound: Option<usize>,
    },
    Unreadable {
        path: String,
        why: String,
    },
    BaselineExists,
    UnresolvedDescribes {
        path: String,
        entry: String,
        unresolved: Unresolved,
    },
    UnreadableDescribes {
        path: String,
        why: String,
    },
}

impl Violation {
    pub(crate) fn forbids_lowering(&self) -> bool {
        match self {
            Self::Above { .. }
            | Self::Raised { .. }
            | Self::Behind { .. }
            | Self::Unreadable { .. }
            | Self::BaselineExists => true,
            Self::Below { .. }
            | Self::NotChecked { .. }
            | Self::UnresolvedDescribes { .. }
            | Self::UnreadableDescribes { .. } => false,
        }
    }

    pub(crate) fn path(&self) -> &str {
        match self {
            Self::Above { path, .. }
            | Self::Below { path, .. }
            | Self::NotChecked { path, .. }
            | Self::Raised { path, .. }
            | Self::Behind { path, .. }
            | Self::Unreadable { path, .. }
            | Self::UnresolvedDescribes { path, .. }
            | Self::UnreadableDescribes { path, .. } => path,
            Self::BaselineExists => BASELINE_FILE,
        }
    }
}

impl fmt::Display for Violation {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Above {
                path,
                lines,
                allowed,
            } => write!(
                formatter,
                "{path}: {lines} comment lines, above the {allowed} the baseline allows; delete the new ones (/delete-comment {path})"
            ),
            Self::Below {
                path,
                lines,
                allowed,
                base,
            } => {
                write!(
                    formatter,
                    "{path}: {lines} comment lines, below its baseline of {allowed}; "
                )?;
                lower_it(formatter, base.as_deref())
            }
            Self::NotChecked { path, base } => {
                write!(
                    formatter,
                    "{BASELINE_FILE}: {path} is not checked (moved, deleted or excluded); "
                )?;
                lower_it(formatter, base.as_deref())
            }
            Self::Raised {
                path,
                entry,
                rev,
                bound,
            } => {
                write!(
                    formatter,
                    "{BASELINE_FILE}: {path} allows {entry} where {rev} "
                )?;
                match bound {
                    Some(bound) => write!(formatter, "allowed {bound}")?,
                    None => formatter.write_str("held no such file")?,
                }
                formatter.write_str("; the baseline only goes down")
            }
            Self::Behind { path, rev, bound } => {
                write!(formatter, "{path}: this branch is behind {rev}, which ")?;
                match bound {
                    Some(bound) => write!(formatter, "allows it {bound} comment lines")?,
                    None => formatter.write_str("holds no such file")?,
                }
                write!(formatter, "; merge {rev}")
            }
            Self::Unreadable { path, why } => write!(formatter, "{path}: cannot read it: {why}"),
            Self::BaselineExists => write!(
                formatter,
                "{BASELINE_FILE} already exists; lower it with comment-check baseline"
            ),
            Self::UnresolvedDescribes {
                path,
                entry,
                unresolved,
            } => write!(formatter, "{path}: describes {entry}, {unresolved}"),
            Self::UnreadableDescribes { path, why } => {
                write!(formatter, "{path}: cannot read describes: {why}")
            }
        }
    }
}

fn lower_it(formatter: &mut fmt::Formatter<'_>, base: Option<&str>) -> fmt::Result {
    formatter.write_str("lower it with comment-check baseline")?;
    match base {
        Some(rev) => write!(formatter, " --base {rev}"),
        None => Ok(()),
    }
}

pub(crate) fn compare(
    counts: &Counts,
    baseline: &Baseline,
    named_base: Option<&str>,
    base: Option<&Base>,
) -> Vec<Violation> {
    let paths: BTreeSet<&String> = counts.keys().chain(baseline.files.keys()).collect();
    paths
        .into_iter()
        .flat_map(|path| {
            let allowed = baseline.allowed(path);
            [
                count_violation(path, counts.get(path), allowed, named_base),
                base.and_then(|base| base.raised(path, allowed)),
            ]
        })
        .flatten()
        .collect()
}

fn count_violation(
    path: &str,
    count: Option<&Result<usize, String>>,
    allowed: usize,
    named_base: Option<&str>,
) -> Option<Violation> {
    let path = path.to_owned();
    let base = named_base.map(str::to_owned);
    let lines = match count {
        None => return Some(Violation::NotChecked { path, base }),
        Some(Err(why)) => {
            let why = why.clone();
            return Some(Violation::Unreadable { path, why });
        }
        Some(Ok(lines)) => *lines,
    };
    match lines.cmp(&allowed) {
        Ordering::Greater => Some(Violation::Above {
            path,
            lines,
            allowed,
        }),
        Ordering::Less => Some(Violation::Below {
            path,
            lines,
            allowed,
            base,
        }),
        Ordering::Equal => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn counts(entries: &[(&str, usize)]) -> Counts {
        entries
            .iter()
            .map(|(path, lines)| ((*path).to_owned(), Ok(*lines)))
            .collect()
    }

    #[test]
    fn a_count_that_differs_from_its_entry_either_way_is_a_violation() {
        let baseline =
            Baseline::parse(r#"{"files": {"gone": 1, "less": 2, "more": 2, "same": 2}}"#)
                .expect("a baseline");
        let counts = counts(&[
            ("less", 1),
            ("more", 3),
            ("new", 1),
            ("same", 2),
            ("zero", 0),
        ]);

        let found: Vec<(String, bool)> = compare(&counts, &baseline, None, None)
            .iter()
            .map(|violation| (violation.to_string(), violation.forbids_lowering()))
            .collect();

        assert_eq!(
            found,
            [
                (
                    "comment-check-baseline.json: gone is not checked (moved, deleted or excluded); lower it with comment-check baseline",
                    false
                ),
                (
                    "less: 1 comment lines, below its baseline of 2; lower it with comment-check baseline",
                    false
                ),
                (
                    "more: 3 comment lines, above the 2 the baseline allows; delete the new ones (/delete-comment more)",
                    true
                ),
                (
                    "new: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment new)",
                    true
                ),
            ]
            .map(|(line, forbids)| (line.to_owned(), forbids))
        );
    }
}
