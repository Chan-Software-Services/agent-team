use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::fs::File;
use std::io::{ErrorKind, Read, Write};
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::baseline::{BASELINE_FILE, Base, Baseline, Committed, Counts};
use crate::config::Config;
use crate::error::Error;
use crate::language::Language;
use crate::source::{self, Comment, Reader, Source};
use crate::width::is_shell;

const FIRST_LINE_BYTES: u64 = 256;

pub(crate) struct Project {
    root: PathBuf,
    config: Config,
}

pub(crate) struct CheckedFile {
    pub(crate) path: String,
    pub(crate) reader: Reader,
    pub(crate) counted: Result<Vec<Comment>, String>,
}

impl Project {
    pub(crate) fn discover(directory: &Path) -> Result<Self, Error> {
        let top = text(git(directory, &["rev-parse", "--show-toplevel"])?)?;
        let root = PathBuf::from(top.trim_end_matches(['\r', '\n']));
        Ok(Self {
            config: Config::read(&root)?,
            root,
        })
    }

    pub(crate) fn root(&self) -> &Path {
        &self.root
    }

    pub(crate) fn config(&self) -> &Config {
        &self.config
    }

    pub(crate) fn files_in_adr_dir(&self) -> Result<Vec<(String, PathBuf)>, Error> {
        let Some(adr_dir) = self.config.adr_dir() else {
            return Ok(Vec::new());
        };
        Ok(self
            .listed_files()?
            .into_iter()
            .filter_map(|name| {
                let path = name.to_string_lossy().into_owned();
                let within = path.strip_prefix(adr_dir)?;
                (!within.contains('/')).then(|| (path, self.root.join(name)))
            })
            .collect())
    }

    pub(crate) fn baseline(&self) -> Result<Baseline, Error> {
        let text = std::fs::read_to_string(self.root.join(BASELINE_FILE)).map_err(|why| {
            Error::new(if why.kind() == ErrorKind::NotFound {
                format!(
                    "no {BASELINE_FILE}; write the first one with comment-check baseline --init"
                )
            } else {
                format!("cannot read {BASELINE_FILE}: {why}")
            })
        })?;
        Baseline::parse(&text)
    }

    pub(crate) fn baseline_if_any(&self) -> Result<Baseline, Error> {
        if self.has_baseline() {
            self.baseline()
        } else {
            Ok(Baseline::default())
        }
    }

    pub(crate) fn resolve(&self, rev: &str) -> Result<String, Error> {
        let named = format!("{rev}^{{commit}}");
        let resolved = git(
            &self.root,
            &[
                "rev-parse",
                "--verify",
                "--quiet",
                "--end-of-options",
                &named,
            ],
        )
        .map_err(|_| {
            Error::new(format!(
                "cannot resolve the base `{rev}`; fetch it (in CI, check out with fetch-depth: 0)"
            ))
        })?;
        Ok(text(resolved)?.trim_end().to_owned())
    }

    pub(crate) fn base(&self, rev: &str) -> Result<Option<Base>, Error> {
        let commit = self.resolve(rev)?;
        let Some(tip) = self.committed(&commit, rev)? else {
            return Ok(None);
        };
        let forked_from = match self.merge_base(&commit) {
            Some(forked) if forked != commit => self.committed(&forked, rev)?,
            _ => None,
        };
        Ok(Some(Base {
            rev: rev.to_owned(),
            tip,
            forked_from,
        }))
    }

    fn merge_base(&self, commit: &str) -> Option<String> {
        let found = git(&self.root, &["merge-base", "HEAD", commit]).ok()?;
        Some(text(found).ok()?.trim_end().to_owned())
    }

    fn committed(&self, commit: &str, rev: &str) -> Result<Option<Committed>, Error> {
        let paths: BTreeSet<String> = nul_separated(&git(
            &self.root,
            &["ls-tree", "-r", "-z", "--name-only", "--full-tree", commit],
        )?)
        .map(lossy)
        .collect();
        if !paths.contains(BASELINE_FILE) {
            return Ok(None);
        }
        let committed = text(git(
            &self.root,
            &["show", &format!("{commit}:{BASELINE_FILE}")],
        )?)?;
        Ok(Some(Committed {
            baseline: Baseline::parse(&committed)
                .map_err(|why| Error::new(format!("at {rev}, {why}")))?,
            paths,
            renamed_from: self.renamed_since(commit)?,
        }))
    }

    fn renamed_since(&self, commit: &str) -> Result<BTreeMap<String, String>, Error> {
        let listed = git(
            &self.root,
            &[
                "diff",
                "-M",
                "-l0",
                "--name-status",
                "--diff-filter=R",
                "-z",
                commit,
                "--",
            ],
        )?;
        let untracked = git(
            &self.root,
            &["ls-files", "-z", "--others", "--exclude-standard"],
        )?;
        let untracked: BTreeSet<&[u8]> = nul_separated(&untracked).collect();
        let fields: Vec<&[u8]> = nul_separated(&listed).collect();
        let (renames, _) = fields.as_chunks::<3>();
        Ok(renames
            .iter()
            .filter(|[_status, old, _new]| !untracked.contains(old))
            .map(|[_status, old, new]| (lossy(new), lossy(old)))
            .collect())
    }

    pub(crate) fn has_baseline(&self) -> bool {
        self.root.join(BASELINE_FILE).symlink_metadata().is_ok()
    }

    pub(crate) fn write_baseline(&self, baseline: &Baseline) -> Result<(), Error> {
        let text = baseline.to_text()?;
        let draft = self
            .root
            .join(format!(".{BASELINE_FILE}.{}", std::process::id()));
        File::create_new(&draft)
            .and_then(|mut file| file.write_all(text.as_bytes()))
            .and_then(|()| std::fs::rename(&draft, self.root.join(BASELINE_FILE)))
            .map_err(|why| {
                let _ = std::fs::remove_file(&draft);
                Error::new(format!("cannot write {BASELINE_FILE}: {why}"))
            })
    }

    pub(crate) fn counts(&self) -> Result<Counts, Error> {
        Ok(self
            .checked_files(|_| true)?
            .into_iter()
            .map(|file| {
                let lines = file.counted.map(|counted| source::lines_spanned(&counted));
                (file.path, lines)
            })
            .collect())
    }

    pub(crate) fn checked_files(
        &self,
        wanted: impl Fn(&str) -> bool,
    ) -> Result<Vec<CheckedFile>, Error> {
        let mut checked = Vec::new();
        for name in self.listed_files()? {
            let path = name.to_string_lossy().into_owned();
            if !self.config.covers(&path) || !wanted(&path) {
                continue;
            }
            let Some((reader, read)) = counted_comments(&path, &self.root.join(&name)) else {
                continue;
            };
            let counted = if name.to_str().is_some() {
                read
            } else {
                Err("its name is not UTF-8".to_owned())
            };
            checked.push(CheckedFile {
                path,
                reader,
                counted,
            });
        }
        Ok(checked)
    }

    pub(crate) fn root_relative(&self, named: &str) -> Result<String, Error> {
        let segments: Vec<&str> = named
            .split('/')
            .filter(|segment| !matches!(*segment, "" | "."))
            .collect();
        let relative = segments.join("/");
        let inside = !named.is_empty() && !named.starts_with('/') && !segments.contains(&"..");
        if inside && self.root.join(&relative).symlink_metadata().is_ok() {
            Ok(relative)
        } else {
            Err(Error::new(format!(
                "`{named}` is no file or directory of the repository, named from its root"
            )))
        }
    }

    pub(crate) fn listed_files(&self) -> Result<BTreeSet<OsString>, Error> {
        let listed = git(
            &self.root,
            &[
                "ls-files",
                "-z",
                "--cached",
                "--others",
                "--exclude-standard",
            ],
        )?;
        Ok(nul_separated(&listed)
            .map(|path| OsString::from_vec(path.to_vec()))
            .collect())
    }
}

fn counted_comments(path: &str, file: &Path) -> Option<(Reader, Result<Vec<Comment>, String>)> {
    let by_name = match Language::for_path(path) {
        Some(language) => Some(Reader::Grammar(language)),
        None => match Path::new(path).extension() {
            None => None,
            Some(extension) if extension != "bats" && is_shell(path, "") => Some(Reader::Shell),
            Some(_) => return None,
        },
    };
    let unreadable =
        |why: std::io::Error| Some((by_name.unwrap_or(Reader::Shell), Err(why.to_string())));
    match file.symlink_metadata() {
        Ok(found) if found.is_file() => {}
        Ok(_) => return None,
        Err(why) if matches!(why.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => {
            return None;
        }
        Err(why) => return unreadable(why),
    }
    let reader = match by_name {
        Some(reader) => reader,
        None => match first_line(file) {
            Ok(line) if is_shell(path, &line) => Reader::Shell,
            Ok(_) => return None,
            Err(why) => return unreadable(why),
        },
    };
    let text = match std::fs::read_to_string(file) {
        Ok(text) => text,
        Err(why) => return unreadable(why),
    };
    match source::read(reader, &text) {
        Ok(Source::Generated) => None,
        Ok(Source::Written { counted }) => Some((reader, Ok(counted))),
        Err(why) => Some((reader, Err(why))),
    }
}

fn first_line(file: &Path) -> std::io::Result<String> {
    let mut start = Vec::new();
    File::open(file)?
        .take(FIRST_LINE_BYTES)
        .read_to_end(&mut start)?;
    let line = start
        .split(|byte| *byte == b'\n')
        .next()
        .unwrap_or_default();
    Ok(String::from_utf8_lossy(line).into_owned())
}

pub(crate) fn git(directory: &Path, arguments: &[&str]) -> Result<Vec<u8>, Error> {
    let output = Command::new("git")
        .args(arguments)
        .current_dir(directory)
        .output()
        .map_err(|why| Error::new(format!("cannot run git: {why}")))?;
    if !output.status.success() {
        return Err(Error::new(format!(
            "git {} failed: {}",
            arguments.join(" "),
            String::from_utf8_lossy(&output.stderr).trim()
        )));
    }
    Ok(output.stdout)
}

pub(crate) fn nul_separated(listed: &[u8]) -> impl Iterator<Item = &[u8]> {
    listed
        .split(|byte| *byte == 0)
        .filter(|field| !field.is_empty())
}

pub(crate) fn lossy(path: &[u8]) -> String {
    String::from_utf8_lossy(path).into_owned()
}

pub(crate) fn text(bytes: Vec<u8>) -> Result<String, Error> {
    String::from_utf8(bytes).map_err(|why| Error::new(format!("git printed no UTF-8: {why}")))
}
