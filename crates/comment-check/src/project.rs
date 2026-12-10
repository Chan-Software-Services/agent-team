use std::collections::BTreeSet;
use std::ffi::OsString;
use std::fs::File;
use std::io::{ErrorKind, Write};
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::baseline::{BASELINE_FILE, Baseline, Counts};
use crate::config::Config;
use crate::error::Error;
use crate::language::Language;
use crate::source::{self, Comment, Source};

pub(crate) struct Project {
    root: PathBuf,
    config: Config,
}

pub(crate) struct CheckedFile {
    pub(crate) path: String,
    pub(crate) language: &'static Language,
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
            let Some(language) = Language::for_path(&path) else {
                continue;
            };
            if !self.config.covers(&path) || !wanted(&path) {
                continue;
            }
            let Some(read) = counted_comments(&self.root.join(&name), language).transpose() else {
                continue;
            };
            let counted = if name.to_str().is_some() {
                read
            } else {
                Err("its name is not UTF-8".to_owned())
            };
            checked.push(CheckedFile {
                path,
                language,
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

    fn listed_files(&self) -> Result<BTreeSet<OsString>, Error> {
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
        Ok(listed
            .split(|byte| *byte == 0)
            .filter(|path| !path.is_empty())
            .map(|path| OsString::from_vec(path.to_vec()))
            .collect())
    }
}

fn counted_comments(file: &Path, language: &Language) -> Result<Option<Vec<Comment>>, String> {
    match file.symlink_metadata() {
        Ok(found) if found.is_file() => {}
        Ok(_) => return Ok(None),
        Err(why) if matches!(why.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => {
            return Ok(None);
        }
        Err(why) => return Err(why.to_string()),
    }
    let text = std::fs::read_to_string(file).map_err(|why| why.to_string())?;
    Ok(match source::read(language, &text)? {
        Source::Generated => None,
        Source::Written { counted } => Some(counted),
    })
}

fn git(directory: &Path, arguments: &[&str]) -> Result<Vec<u8>, Error> {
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

fn text(bytes: Vec<u8>) -> Result<String, Error> {
    String::from_utf8(bytes).map_err(|why| Error::new(format!("git printed no UTF-8: {why}")))
}
