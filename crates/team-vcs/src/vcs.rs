use std::path::Path;

use team_model::error::Error;

use crate::types::{Login, Pr, RateLimit};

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
}
