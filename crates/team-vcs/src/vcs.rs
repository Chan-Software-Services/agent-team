use std::path::{Path, PathBuf};

use team_model::error::Error;

use crate::types::{
    Capabilities, ChangedFile, Login, Pr, RateLimit, Record, RecordRead, RecordWrite,
};

pub trait Vcs {
    fn pr(&self, url: &str) -> Result<Pr, Error>;
    fn is_ancestor(&self, repo_dir: &Path, ancestor: &str, descendant: &str)
    -> Result<bool, Error>;
    fn adds_only_clean_merges(
        &self,
        repo_dir: &Path,
        from: &str,
        to: &str,
        base: &str,
    ) -> Result<bool, Error>;
    fn rate_limit(&self) -> Result<RateLimit, Error>;
    fn login(&self) -> Result<Login, Error>;
    fn read_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        file: &str,
    ) -> Result<RecordRead, Error>;
    fn write_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        record: Record<'_>,
    ) -> Result<RecordWrite, Error>;
    fn file_at(&self, repo: &Path, commit: &str, path: &str) -> Result<Vec<u8>, Error>;
    fn capabilities(&self) -> Result<Capabilities, Error>;
    fn origin(&self, dir: &Path) -> Result<Option<String>, Error>;
    fn main_worktree(&self, dir: &Path) -> Result<Option<PathBuf>, Error>;
    fn files(&self, dir: &Path) -> Result<Vec<String>, Error>;
    fn changed_files(
        &self,
        repo: &Path,
        before: &str,
        after: &str,
        under: &str,
    ) -> Result<Vec<ChangedFile>, Error>;
}
