#![cfg(feature = "contract-suite")]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "the contract suite is test code, whose failed check panics"
)]

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

use team_model::canonical::RepoMoves;
use team_model::error::{Class, Error};
use tempfile::TempDir;

use crate::fake::ScriptedGithub;
use crate::types::{
    Capabilities, Change, ChangedFile, Login, LoginKind, Pr, PrState, RateLimit, Record,
    RecordRead, RecordWrite, ReviewerApp,
};
use crate::vcs::Vcs;

pub const WORKER: &str = "some-worker";
pub const OWNER: &str = "some-owner";

pub trait Subject {
    type Vcs: Vcs;
    fn vcs(root: &Path, github: &ScriptedGithub) -> Self::Vcs;
}

#[macro_export]
macro_rules! contract_suite {
    ($subject:ty) => {
        #[test]
        fn a_clean_merge_of_the_base_adds_only_clean_merges() {
            $crate::contract::a_clean_merge_of_the_base_adds_only_clean_merges::<$subject>();
        }

        #[test]
        fn an_added_commit_is_told_from_a_clean_merge() {
            $crate::contract::an_added_commit_is_told_from_a_clean_merge::<$subject>();
        }

        #[test]
        fn a_merge_that_changes_more_than_the_base_is_not_clean() {
            $crate::contract::a_merge_that_changes_more_than_the_base_is_not_clean::<$subject>();
        }

        #[test]
        fn a_resolved_conflict_is_not_a_clean_merge() {
            $crate::contract::a_resolved_conflict_is_not_a_clean_merge::<$subject>();
        }

        #[test]
        fn a_lineage_that_drops_its_start_is_not_clean() {
            $crate::contract::a_lineage_that_drops_its_start_is_not_clean::<$subject>();
        }

        #[test]
        fn ancestry_reads_both_ways() {
            $crate::contract::ancestry_reads_both_ways::<$subject>();
        }

        #[test]
        fn an_unknown_commit_is_refused() {
            $crate::contract::an_unknown_commit_is_refused::<$subject>();
        }

        #[test]
        fn a_prs_read_is_the_one_set() {
            $crate::contract::a_prs_read_is_the_one_set::<$subject>();
        }

        #[test]
        fn a_moved_repositorys_pr_reads_under_its_canonical_name() {
            $crate::contract::a_moved_repositorys_pr_reads_under_its_canonical_name::<$subject>();
        }

        #[test]
        fn a_missing_pr_is_refused_in_its_words() {
            $crate::contract::a_missing_pr_is_refused_in_its_words::<$subject>();
        }

        #[test]
        fn an_unreachable_host_is_unavailable() {
            $crate::contract::an_unreachable_host_is_unavailable::<$subject>();
        }

        #[test]
        fn the_rate_limit_reads_as_set() {
            $crate::contract::the_rate_limit_reads_as_set::<$subject>();
        }

        #[test]
        fn the_login_reads_as_set_for_either_kind() {
            $crate::contract::the_login_reads_as_set_for_either_kind::<$subject>();
        }

        #[test]
        fn a_written_record_reads_back() {
            $crate::contract::a_written_record_reads_back::<$subject>();
        }

        #[test]
        fn a_write_on_a_stale_parent_is_rejected_never_forced() {
            $crate::contract::a_write_on_a_stale_parent_is_rejected_never_forced::<$subject>();
        }

        #[test]
        fn an_unreachable_remote_is_unavailable_never_a_rejection() {
            $crate::contract::an_unreachable_remote_is_unavailable_never_a_rejection::<$subject>();
        }

        #[test]
        fn an_absent_ref_reads_as_absent() {
            $crate::contract::an_absent_ref_reads_as_absent::<$subject>();
        }

        #[test]
        fn the_capabilities_read_as_set_with_the_reviewer_app_on_or_off() {
            $crate::contract::the_capabilities_read_as_set_with_the_reviewer_app_on_or_off::<
                $subject,
            >();
        }

        #[test]
        fn a_checkouts_origin_is_its_owner_and_name_at_the_end_of_the_moves_or_none() {
            $crate::contract::a_checkouts_origin_is_its_owner_and_name_at_the_end_of_the_moves_or_none::<
                $subject,
            >();
        }

        #[test]
        fn a_checkouts_main_worktree_is_where_its_git_directory_lives_or_none() {
            $crate::contract::a_checkouts_main_worktree_is_where_its_git_directory_lives_or_none::<
                $subject,
            >();
        }

        #[test]
        fn a_checkouts_files_are_the_tracked_and_the_untracked_but_not_the_ignored() {
            $crate::contract::a_checkouts_files_are_the_tracked_and_the_untracked_but_not_the_ignored::<
                $subject,
            >();
        }

        #[test]
        fn a_directory_that_is_not_there_has_no_files_listed_and_is_refused() {
            $crate::contract::a_directory_that_is_not_there_has_no_files_listed_and_is_refused::<$subject>();
        }

        #[test]
        fn the_files_a_change_touched_under_a_directory_are_listed_by_path_and_an_unknown_commit_is_refused() {
            $crate::contract::the_files_a_change_touched_under_a_directory_are_listed_by_path_and_an_unknown_commit_is_refused::<
                $subject,
            >();
        }

        #[test]
        fn a_files_bytes_read_at_a_commit_and_a_missing_path_is_refused() {
            $crate::contract::a_files_bytes_read_at_a_commit_and_a_missing_path_is_refused::<
                $subject,
            >();
        }
    };
}

#[must_use]
pub fn sample_pr(repo: &str, number: u64, state: PrState, head_sha: &str) -> Pr {
    Pr {
        url: format!("https://github.com/{repo}/pull/{number}"),
        number,
        state,
        head_sha: head_sha.to_owned(),
        head_branch: format!("feat/branch-{number}"),
        base_branch: "dev".to_owned(),
        repo: repo.to_owned(),
    }
}

#[must_use]
pub fn scripted(prs: Vec<Pr>, kind: LoginKind) -> ScriptedGithub {
    ScriptedGithub {
        prs,
        reachable: true,
        rate_limit: RateLimit {
            limit: 5000,
            remaining: 4321,
            used: 679,
            reset: 1_796_000_000,
        },
        login: Login {
            name: match kind {
                LoginKind::Worker => WORKER,
                LoginKind::Owner => OWNER,
            }
            .to_owned(),
            kind,
        },
        capabilities: Capabilities::default(),
    }
}

fn subject<S: Subject>(github: &ScriptedGithub) -> (TempDir, S::Vcs) {
    let root = TempDir::new().expect("a temporary directory");
    let vcs = S::vcs(root.path(), github);
    (root, vcs)
}

pub struct Repos {
    dir: TempDir,
    pub bare: PathBuf,
    work: PathBuf,
}

impl Repos {
    #[must_use]
    pub fn new() -> Self {
        let dir = TempDir::new().expect("a temporary directory");
        let bare = dir.path().join("repo.git");
        let work = dir.path().join("work");
        let repos = Self { dir, bare, work };
        repos.run(
            repos.dir.path(),
            &["init", "-q", "--bare", "-b", "main", "repo.git"],
        );
        repos.run(repos.dir.path(), &["clone", "-q", "repo.git", "work"]);
        for (key, value) in [
            ("user.name", "Contract"),
            ("user.email", "contract@example.invalid"),
        ] {
            let _ = repos.git(&["config", key, value]);
        }
        let _ = repos.commit("base.txt", "one\ntwo\nthree\n", "the base starts");
        repos
    }

    fn output(dir: &Path, arguments: &[&str]) -> Output {
        Command::new("git")
            .arg("-C")
            .arg(dir)
            .args(arguments)
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_AUTHOR_NAME", "Contract")
            .env("GIT_AUTHOR_EMAIL", "contract@example.invalid")
            .env("GIT_COMMITTER_NAME", "Contract")
            .env("GIT_COMMITTER_EMAIL", "contract@example.invalid")
            .stdin(Stdio::null())
            .output()
            .expect("git starts")
    }

    fn run(&self, dir: &Path, arguments: &[&str]) -> String {
        let output = Self::output(dir, arguments);
        assert!(
            output.status.success(),
            "git {arguments:?} in {}: {}",
            dir.display(),
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8_lossy(&output.stdout).trim().to_owned()
    }

    #[must_use]
    pub fn home(&self) -> &Path {
        &self.work
    }

    #[must_use]
    pub fn nowhere(&self) -> PathBuf {
        self.dir.path().join("missing.git")
    }

    #[must_use]
    pub fn git(&self, arguments: &[&str]) -> String {
        self.run(&self.work, arguments)
    }

    #[must_use]
    pub fn commit(&self, file: &str, text: &str, message: &str) -> String {
        fs::write(self.work.join(file), text).expect("the file is written");
        let _ = self.git(&["add", "-A"]);
        let _ = self.git(&["commit", "-q", "-m", message]);
        self.publish()
    }

    #[must_use]
    pub fn publish(&self) -> String {
        let _ = self.git(&["push", "-q", "origin", "--all"]);
        self.git(&["rev-parse", "HEAD"])
    }

    pub fn switch(&self, branch: &str) {
        let _ = self.git(&["switch", "-q", branch]);
    }

    pub fn branch(&self, branch: &str) {
        let _ = self.git(&["switch", "-q", "-c", branch]);
    }

    pub fn write(&self, file: &str, text: &str) {
        fs::write(self.work.join(file), text).expect("the file is written");
    }
}

impl Default for Repos {
    fn default() -> Self {
        Self::new()
    }
}

struct Lineage {
    repos: Repos,
    start: String,
    base: String,
}

fn lineage() -> Lineage {
    let repos = Repos::new();
    repos.branch("task");
    let start = repos.commit("task.txt", "the task's work\n", "the task's work");
    repos.switch("main");
    let base = repos.commit("main.txt", "the base moves\n", "the base moves");
    repos.switch("task");
    Lineage { repos, start, base }
}

fn clean_merge(lineage: &Lineage) -> String {
    let _ = lineage.repos.git(&["merge", "-q", "--no-edit", "main"]);
    lineage.repos.publish()
}

fn adds_only_clean_merges<S: Subject>(lineage: &Lineage, from: &str, to: &str) -> bool {
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    vcs.adds_only_clean_merges(&lineage.repos.bare, from, to, &lineage.base)
        .expect("the lineage is read")
}

pub fn a_clean_merge_of_the_base_adds_only_clean_merges<S: Subject>() {
    let lineage = lineage();
    let merged = clean_merge(&lineage);
    assert!(adds_only_clean_merges::<S>(
        &lineage,
        &lineage.start,
        &merged
    ));
    assert!(adds_only_clean_merges::<S>(
        &lineage,
        &lineage.start,
        &lineage.start
    ));
}

pub fn an_added_commit_is_told_from_a_clean_merge<S: Subject>() {
    let lineage = lineage();
    let _ = clean_merge(&lineage);
    let added = lineage
        .repos
        .commit("task.txt", "more of the task's work\n", "an added commit");
    assert!(!adds_only_clean_merges::<S>(
        &lineage,
        &lineage.start,
        &added
    ));
}

pub fn a_merge_that_changes_more_than_the_base_is_not_clean<S: Subject>() {
    let lineage = lineage();
    let _ = lineage
        .repos
        .git(&["merge", "-q", "--no-ff", "--no-commit", "main"]);
    lineage
        .repos
        .write("task.txt", "changed inside the merge\n");
    let _ = lineage.repos.git(&["add", "-A"]);
    let _ = lineage.repos.git(&["commit", "-q", "--no-edit"]);
    let merged = lineage.repos.publish();
    assert!(!adds_only_clean_merges::<S>(
        &lineage,
        &lineage.start,
        &merged
    ));
}

pub fn a_resolved_conflict_is_not_a_clean_merge<S: Subject>() {
    let repos = Repos::new();
    repos.branch("task");
    let start = repos.commit("base.txt", "one\nthe task's\nthree\n", "the task edits");
    repos.switch("main");
    let base = repos.commit("base.txt", "one\nthe base's\nthree\n", "the base edits");
    repos.switch("task");
    let merge = Repos::output(&repos.work, &["merge", "-q", "--no-edit", "main"]);
    assert!(!merge.status.success(), "the merge conflicts");
    repos.write("base.txt", "one\nboth\nthree\n");
    let _ = repos.git(&["add", "-A"]);
    let _ = repos.git(&["commit", "-q", "--no-edit"]);
    let merged = repos.publish();
    let lineage = Lineage { repos, start, base };
    assert!(!adds_only_clean_merges::<S>(
        &lineage,
        &lineage.start,
        &merged
    ));
}

pub fn a_lineage_that_drops_its_start_is_not_clean<S: Subject>() {
    let lineage = lineage();
    assert!(!adds_only_clean_merges::<S>(
        &lineage,
        &lineage.start,
        &lineage.base
    ));
}

pub fn ancestry_reads_both_ways<S: Subject>() {
    let lineage = lineage();
    let merged = clean_merge(&lineage);
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let bare = &lineage.repos.bare;
    assert_eq!(
        (
            vcs.is_ancestor(bare, &lineage.start, &merged).ok(),
            vcs.is_ancestor(bare, &merged, &lineage.start).ok(),
            vcs.is_ancestor(bare, &lineage.base, &lineage.start).ok(),
        ),
        (Some(true), Some(false), Some(false))
    );
}

pub fn an_unknown_commit_is_refused<S: Subject>() {
    let lineage = lineage();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let unknown = "0123456789abcdef0123456789abcdef01234567";
    let bare = &lineage.repos.bare;
    for error in [
        vcs.is_ancestor(bare, unknown, &lineage.start)
            .expect_err("an unknown commit"),
        vcs.adds_only_clean_merges(bare, &lineage.start, unknown, &lineage.base)
            .expect_err("an unknown commit"),
    ] {
        assert_eq!(error.class, Class::Refused, "{error}");
    }
}

pub fn a_prs_read_is_the_one_set<S: Subject>() {
    let prs = vec![
        sample_pr("some-owner/a-repo", 7, PrState::Open, &"a".repeat(40)),
        sample_pr("some-owner/a-repo", 8, PrState::Closed, &"b".repeat(40)),
        sample_pr("other-owner/b.repo", 9, PrState::Merged, &"c".repeat(40)),
    ];
    let (_root, vcs) = subject::<S>(&scripted(prs.clone(), LoginKind::Worker));
    for pr in prs {
        assert_eq!(vcs.pr(&pr.url).expect("the PR is read"), pr);
    }
}

pub fn a_moved_repositorys_pr_reads_under_its_canonical_name<S: Subject>() {
    let moves = RepoMoves::embedded();
    let moved = moves.moves.first().expect("the embedded moves name one");
    let canonical = moves.canonical_repo(&moved.from);
    let pr = sample_pr(&canonical, 12, PrState::Open, &"d".repeat(40));
    let (_root, vcs) = subject::<S>(&scripted(vec![pr.clone()], LoginKind::Owner));
    assert_eq!(
        vcs.pr(&format!("https://github.com/{}/pull/12", moved.from))
            .expect("the PR is read"),
        pr
    );
}

pub fn a_missing_pr_is_refused_in_its_words<S: Subject>() {
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let url = "https://github.com/some-owner/a-repo/pull/404";
    let error = vcs.pr(url).expect_err("no such PR");
    assert_eq!(
        (error.class, error.to_string()),
        (Class::Refused, format!("no PR {url} on GitHub"))
    );
}

pub fn an_unreachable_host_is_unavailable<S: Subject>() {
    let pr = sample_pr("some-owner/a-repo", 7, PrState::Open, &"a".repeat(40));
    let mut github = scripted(vec![pr.clone()], LoginKind::Worker);
    github.reachable = false;
    let (_root, vcs) = subject::<S>(&github);
    let classes: Vec<Class> = [vcs.pr(&pr.url).map(|_| ()), vcs.rate_limit().map(|_| ())]
        .into_iter()
        .map(|answer: Result<(), Error>| answer.expect_err("the host is unreachable").class)
        .collect();
    assert_eq!(classes, vec![Class::Unavailable, Class::Unavailable]);
}

pub fn the_rate_limit_reads_as_set<S: Subject>() {
    let github = scripted(Vec::new(), LoginKind::Worker);
    let (_root, vcs) = subject::<S>(&github);
    assert_eq!(vcs.rate_limit().ok(), Some(github.rate_limit));
}

pub fn the_login_reads_as_set_for_either_kind<S: Subject>() {
    for kind in [LoginKind::Worker, LoginKind::Owner] {
        let github = scripted(Vec::new(), kind);
        let (_root, vcs) = subject::<S>(&github);
        assert_eq!(vcs.login().ok(), Some(github.login));
    }
}

pub const REF: &str = "records";
pub const FILE: &str = "record.json";

fn record<'a>(bytes: &'a [u8], parent: Option<&'a str>) -> Record<'a> {
    Record {
        file: FILE,
        bytes,
        parent,
        message: "a record is written",
    }
}

fn written(answer: Result<RecordWrite, Error>) -> String {
    match answer.expect("the write is answered") {
        RecordWrite::Written(tip) => tip,
        other @ (RecordWrite::Rejected(_)
        | RecordWrite::Unreachable(_)
        | RecordWrite::LoginRefused(_)) => {
            panic!("the record is not written: {other:?}")
        }
    }
}

fn found(bytes: &[u8], tip: &str) -> RecordRead {
    RecordRead::Found {
        tip: tip.to_owned(),
        bytes: bytes.to_vec(),
    }
}

pub fn a_written_record_reads_back<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let home = repos.home();
    let first = b"{\"epoch\": 1}\n".as_slice();
    let second = b"{\"epoch\": 2}\n\xff\x00 not text\r\n".as_slice();
    let tip = written(vcs.write_record(home, "origin", REF, record(first, None)));
    assert_eq!(
        vcs.read_record(home, "origin", REF, FILE).ok(),
        Some(found(first, &tip))
    );
    let next = written(vcs.write_record(home, "origin", REF, record(second, Some(&tip))));
    assert_ne!(next, tip, "a write makes a new tip");
    assert_eq!(
        vcs.read_record(home, "origin", REF, FILE).ok(),
        Some(found(second, &next))
    );
}

pub fn a_write_on_a_stale_parent_is_rejected_never_forced<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let home = repos.home();
    let stale = written(vcs.write_record(home, "origin", REF, record(b"first\n", None)));
    let tip = written(vcs.write_record(home, "origin", REF, record(b"second\n", Some(&stale))));
    for parent in [Some(stale.as_str()), None] {
        match vcs
            .write_record(home, "origin", REF, record(b"lost\n", parent))
            .expect("the write is answered")
        {
            RecordWrite::Rejected(reason) => assert!(!reason.is_empty(), "a rejection says why"),
            other @ (RecordWrite::Written(_)
            | RecordWrite::Unreachable(_)
            | RecordWrite::LoginRefused(_)) => {
                panic!("a write on {parent:?} is not rejected: {other:?}")
            }
        }
    }
    assert_eq!(
        vcs.read_record(home, "origin", REF, FILE).ok(),
        Some(found(b"second\n", &tip))
    );
}

pub fn an_unreachable_remote_is_unavailable_never_a_rejection<S: Subject>() {
    let repos = Repos::new();
    let mut github = scripted(Vec::new(), LoginKind::Worker);
    github.reachable = false;
    let (_root, vcs) = subject::<S>(&github);
    let home = repos.home();
    let nowhere = repos.nowhere();
    let _ = repos.git(&["remote", "add", "gone", &nowhere.to_string_lossy()]);
    match vcs.read_record(home, "gone", REF, FILE) {
        Ok(RecordRead::Unreachable(reason)) => assert!(!reason.is_empty(), "it says why"),
        other => panic!("an unreachable remote reads as {other:?}"),
    }
    match vcs.write_record(home, "gone", REF, record(b"held\n", None)) {
        Ok(RecordWrite::Unreachable(reason)) => assert!(!reason.is_empty(), "it says why"),
        other => panic!("a write to an unreachable remote is {other:?}"),
    }
}

pub fn an_absent_ref_reads_as_absent<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    assert_eq!(
        vcs.read_record(repos.home(), "origin", REF, FILE).ok(),
        Some(RecordRead::Absent)
    );
}

pub fn a_files_bytes_read_at_a_commit_and_a_missing_path_is_refused<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let home = repos.home();
    let first = written(vcs.write_record(home, "origin", REF, record(b"first\n", None)));
    let _ = written(vcs.write_record(home, "origin", REF, record(b"second\n", Some(&first))));
    assert_eq!(
        vcs.file_at(home, &first, FILE).ok(),
        Some(b"first\n".to_vec())
    );
    let error = vcs
        .file_at(home, &first, "missing.json")
        .expect_err("no such file");
    assert_eq!(error.class, Class::Refused, "{error}");
}

#[must_use]
pub fn app() -> ReviewerApp {
    ReviewerApp {
        id: 4_242_424,
        name: "a-reviewer".to_owned(),
    }
}

pub fn the_capabilities_read_as_set_with_the_reviewer_app_on_or_off<S: Subject>() {
    let mut github = scripted(Vec::new(), LoginKind::Worker);
    let (_root, vcs) = subject::<S>(&github);
    assert_eq!(vcs.capabilities().ok(), Some(Capabilities::default()));
    github.capabilities = Capabilities {
        reviewer_app: Some(app()),
        reviewer_app_repos: vec![
            "other-owner/b-repo".to_owned(),
            "some-owner/c.repo".to_owned(),
        ],
    };
    let (_root, vcs) = subject::<S>(&github);
    assert_eq!(vcs.capabilities().ok(), Some(github.capabilities));
    github.capabilities = Capabilities {
        reviewer_app: Some(app()),
        reviewer_app_repos: Vec::new(),
    };
    let (_root, vcs) = subject::<S>(&github);
    assert_eq!(vcs.capabilities().ok(), Some(github.capabilities));
}

pub fn a_checkouts_origin_is_its_owner_and_name_at_the_end_of_the_moves_or_none<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let home = repos.home();
    let origin = |url: &str| {
        let _ = repos.git(&["remote", "set-url", "origin", url]);
        vcs.origin(home).expect("the origin is read")
    };
    let moves = RepoMoves::embedded();
    let moved = moves.moves.first().expect("the embedded moves name one");
    for (url, repo) in [
        (
            "https://github.com/Some-Owner/A-Repo.git",
            "Some-Owner/A-Repo",
        ),
        ("https://github.com/some-owner/a.repo/", "some-owner/a.repo"),
        ("git@github.com:some-owner/a-repo.git", "some-owner/a-repo"),
        (
            "ssh://git@github.com/some-owner/a-repo",
            "some-owner/a-repo",
        ),
    ] {
        assert_eq!(origin(url).as_deref(), Some(repo), "{url}");
    }
    assert_eq!(
        origin(&format!("https://github.com/{}.git", moved.from)),
        Some(moves.canonical_repo(&moved.from))
    );
    assert_eq!(origin("not-a-remote"), None);
    let _ = repos.git(&["remote", "remove", "origin"]);
    assert_eq!(vcs.origin(home).expect("no origin"), None);
    assert_eq!(vcs.origin(&repos.nowhere()).expect("no repository"), None);
}

pub fn a_checkouts_files_are_the_tracked_and_the_untracked_but_not_the_ignored<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let home = repos.home();
    fs::create_dir_all(home.join("docs")).expect("a directory");
    let _ = repos.commit("docs/tracked.md", "kept\n", "a tracked file");
    let _ = repos.commit(".gitignore", "ignored.txt\n", "an ignore rule");
    fs::write(home.join("ignored.txt"), "never listed\n").expect("an ignored file");
    fs::write(home.join("untracked.txt"), "listed\n").expect("an untracked file");
    fs::write(home.join("with space.txt"), "listed\n").expect("a name with a space");
    assert_eq!(
        vcs.files(home).expect("a checkout"),
        [
            ".gitignore",
            "base.txt",
            "docs/tracked.md",
            "untracked.txt",
            "with space.txt"
        ]
    );
}

pub fn a_directory_that_is_not_there_has_no_files_listed_and_is_refused<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let error = vcs
        .files(&repos.nowhere())
        .expect_err("a directory that is not there");
    assert_eq!(error.class, Class::Refused, "{error}");
}

pub fn the_files_a_change_touched_under_a_directory_are_listed_by_path_and_an_unknown_commit_is_refused<
    S: Subject,
>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let home = repos.home();
    fs::create_dir_all(home.join("kept/inner")).expect("a directory");
    fs::create_dir_all(home.join("kept-not")).expect("a directory");
    repos.write("kept/same.png", "same\n");
    repos.write("kept/inner/two words.png", "before\n");
    repos.write("kept/moved.png", "moved whole\n");
    repos.write("kept/retyped.png", "a file\n");
    let before = repos.commit("kept-not/beside.png", "before\n", "the first pictures");
    repos.write("kept/inner/two words.png", "after\n");
    repos.write("kept-not/beside.png", "after\n");
    let _ = repos.git(&["mv", "kept/moved.png", "kept/a new name.png"]);
    fs::remove_file(home.join("kept/retyped.png")).expect("a file removed");
    std::os::unix::fs::symlink("same.png", home.join("kept/retyped.png")).expect("a link");
    let after = repos.commit("base.txt", "changed outside\n", "the next pictures");

    let changed = vcs
        .changed_files(home, &before, &after, "kept")
        .expect("two commits of the repository");
    let expected = [
        ("kept/a new name.png", Change::Added),
        ("kept/inner/two words.png", Change::Changed),
        ("kept/moved.png", Change::Removed),
        ("kept/retyped.png", Change::Changed),
    ]
    .map(|(path, change)| ChangedFile {
        path: path.to_owned(),
        change,
    });
    assert_eq!(changed, expected);
    for (from, to, under) in [
        (&before, &after, "missing"),
        (&before, &after, "kep*"),
        (&after, &after, "kept"),
    ] {
        assert_eq!(
            vcs.changed_files(home, from, to, under)
                .expect("two commits of the repository"),
            [],
            "{under}"
        );
    }

    let unknown = "0123456789abcdef0123456789abcdef01234567";
    for (from, to) in [
        (unknown, after.as_str()),
        (before.as_str(), unknown),
        ("--cached", after.as_str()),
    ] {
        let error = vcs
            .changed_files(home, from, to, "kept")
            .expect_err("a commit git does not know");
        assert_eq!(error.class, Class::Refused, "{error}");
    }
}

pub fn a_checkouts_main_worktree_is_where_its_git_directory_lives_or_none<S: Subject>() {
    let repos = Repos::new();
    let (_root, vcs) = subject::<S>(&scripted(Vec::new(), LoginKind::Worker));
    let home = repos.home();
    let main = fs::canonicalize(home).expect("the checkout exists");
    assert_eq!(
        vcs.main_worktree(home).expect("a checkout"),
        Some(main.clone())
    );
    let linked = home.with_file_name("linked");
    let _ = repos.git(&[
        "worktree",
        "add",
        "-q",
        "-b",
        "linked",
        &linked.to_string_lossy(),
    ]);
    assert_eq!(vcs.main_worktree(&linked).expect("a worktree"), Some(main));
    assert_eq!(
        vcs.main_worktree(&repos.bare).expect("a bare repository"),
        None
    );
    assert_eq!(
        vcs.main_worktree(&repos.nowhere()).expect("no repository"),
        None
    );
}
