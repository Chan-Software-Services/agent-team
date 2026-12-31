#![cfg(test)]

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde_json::{Value, json};
use team_core::held::Held;
use team_core::ledger::ledger_path;
use team_core::reports::Context;
use team_core::reports::facts::{Registered, registered};
use team_model::canonical::RepoMoves;
use team_model::error::{Class, Error, VcsReason};
use team_model::ids::TaskId;
use team_model::report::ReviewWord;
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{
    Capabilities, ChangedFile, Login, LoginKind, Pr, RateLimit, Record, RecordRead, RecordWrite,
    ReviewerApp,
};
use team_vcs::vcs::Vcs;

const OTHER_ORIGIN: &str = "https://github.com/other-owner/other.git";

fn git(dir: &Path, arguments: &[&str]) {
    let output = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(arguments)
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_AUTHOR_NAME", "Facts")
        .env("GIT_AUTHOR_EMAIL", "facts@example.invalid")
        .env("GIT_COMMITTER_NAME", "Facts")
        .env("GIT_COMMITTER_EMAIL", "facts@example.invalid")
        .stdin(Stdio::null())
        .output()
        .expect("git starts");
    assert!(
        output.status.success(),
        "git {arguments:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
}

fn app() -> ReviewerApp {
    ReviewerApp {
        id: 4_242_424,
        name: "a-reviewer".to_owned(),
    }
}

fn github(app_on: bool, repos: &[&str]) -> ScriptedGithub {
    ScriptedGithub {
        capabilities: Capabilities {
            reviewer_app: app_on.then(app),
            reviewer_app_repos: repos.iter().map(|repo| (*repo).to_owned()).collect(),
        },
        prs: Vec::new(),
        reachable: true,
        rate_limit: RateLimit {
            limit: 5000,
            remaining: 5000,
            used: 0,
            reset: 0,
        },
        login: Login {
            name: "some-worker".to_owned(),
            kind: LoginKind::Worker,
        },
    }
}

struct Scene {
    _dir: tempfile::TempDir,
    root: PathBuf,
}

impl Scene {
    fn new(projects: &[(&str, &str, &str)]) -> Scene {
        let base = std::env::temp_dir().canonicalize().expect("a temp dir");
        let under_home = base.starts_with("/home") || base.starts_with("/Users");
        let base = if under_home {
            Path::new("/tmp").canonicalize().expect("/tmp")
        } else {
            base
        };
        let dir = tempfile::tempdir_in(base).expect("a temporary root");
        let root = dir.path().canonicalize().expect("its real path");
        fs::create_dir_all(root.join("team")).expect("the team home");
        let scene = Scene { _dir: dir, root };
        scene.registry(projects);
        scene.code(OTHER_ORIGIN);
        scene
    }

    fn home(&self) -> PathBuf {
        self.root.join("team")
    }

    fn registry(&self, projects: &[(&str, &str, &str)]) {
        let text: String = projects
            .iter()
            .map(|(name, repo, path)| {
                format!(
                    "[{name}]\nrepo = \"{repo}\"\npath = \"{path}\"\nbase = \"dev\"\ndelivery = \"direct-pr\"\nmerge_method = \"merge\"\nrequired_checks = []\ntask_dir = \".scratch/task\"\ndocs = []\ntoolkits = []\npool = {{ provider = \"git\", slots = [\"slots/{name}/1\"] }}\n\n"
                )
            })
            .collect();
        fs::write(self.home().join("projects.toml"), text).expect("the registry");
    }

    fn code(&self, origin: &str) -> PathBuf {
        let code = self.root.join("code");
        fs::create_dir_all(&code).expect("the code checkout");
        git(&code, &["init", "-q", "-b", "main"]);
        git(&code, &["remote", "add", "origin", origin]);
        code
    }

    fn origin(&self, origin: &str) {
        git(
            &self.root.join("code"),
            &["remote", "set-url", "origin", origin],
        );
    }

    fn ledger(&self, events: &[Value]) {
        let text: String = events
            .iter()
            .map(|event| {
                let mut line = json!({"ts": "2026-12-01T00:00:00Z", "task": "T7"});
                line.as_object_mut()
                    .expect("an object")
                    .extend(event.as_object().expect("an event").clone());
                format!("{line}\n")
            })
            .collect();
        fs::write(self.home().join("ledger.jsonl"), text).expect("the ledger");
    }

    fn read(
        &self,
        vcs: &dyn Vcs,
        code: &Path,
        word: ReviewWord,
        target: &str,
    ) -> Result<Registered, Error> {
        let platform = FakePlatform::new(&self.root).expect("a fake platform");
        let home = self.home();
        let held = Held::new(ledger_path(&home));
        let context = Context {
            platform: &platform,
            held: &held,
            home: &home,
            code,
            vcs,
        };
        registered(&context, &TaskId::new("T7").expect("a task"), word, target)
    }

    fn pass(&self, github: ScriptedGithub, target: &str) -> Registered {
        self.read(
            &FakeVcs::new(github),
            &self.root.join("code"),
            ReviewWord::Pass,
            target,
        )
        .expect("the facts are read")
    }
}

fn pr(url: &str, project: Option<&str>) -> Value {
    let mut event =
        json!({"event": "pr", "pr": 9, "url": url, "head": "0123456", "branch": "feat/T7-x"});
    if let Some(project) = project {
        event["project"] = Value::from(project);
    }
    event
}

fn reviewer(project: &str) -> Value {
    json!({"event": "launch", "role": "reviewer", "session": "r0000001", "project": project,
        "worktree": "/w", "toolkits": []})
}

fn facts(apps: &[&str], pr_project: &str) -> Registered {
    Registered {
        apps: apps.iter().map(|app| (*app).to_owned()).collect(),
        pr_project: pr_project.to_owned(),
    }
}

const ALPHA_URL: &str = "https://github.com/owner/alpha/pull/9";
const PROJECTS: [(&str, &str, &str); 2] = [
    ("alpha", "owner/alpha", "projects/alpha"),
    ("beta", "owner/beta", "projects/beta"),
];

#[test]
fn a_pass_on_a_pr_the_app_posts_for_names_its_project_among_the_apps() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[pr(ALPHA_URL, Some("alpha")), reviewer("alpha")]);
    assert_eq!(
        scene.pass(github(true, &["Owner/Alpha"]), ALPHA_URL),
        facts(&["alpha"], "alpha")
    );
}

#[test]
fn a_pass_on_a_pr_the_app_does_not_post_for_names_its_project_and_no_app() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[pr(ALPHA_URL, Some("alpha")), reviewer("alpha")]);
    assert_eq!(
        scene.pass(github(true, &["owner/beta"]), ALPHA_URL),
        facts(&[], "alpha")
    );
    assert_eq!(
        scene.pass(github(false, &["owner/alpha"]), ALPHA_URL),
        facts(&[], "alpha"),
        "the App off posts for no one, whatever the list names"
    );
}

#[test]
fn a_prs_project_is_its_event_for_that_url_else_the_registered_project_of_its_repo() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[]);
    assert_eq!(
        scene.pass(github(true, &[]), ALPHA_URL),
        facts(&[], "alpha"),
        "no event: the registered project of the URL's repo"
    );
    assert_eq!(
        scene.pass(github(true, &[]), "https://github.com/OWNER/Beta/pull/3"),
        facts(&[], "beta"),
        "in any case"
    );
    assert_eq!(
        scene.pass(github(true, &[]), "https://github.com/nobody/none/pull/3"),
        facts(&[], ""),
        "a repo no project has names none"
    );
    scene.ledger(&[pr("https://github.com/owner/alpha/pull/9/", Some("beta"))]);
    assert_eq!(
        scene.pass(github(true, &[]), ALPHA_URL),
        facts(&[], "beta"),
        "the task's pr event names the project, a trailing slash aside"
    );
    scene.ledger(&[pr(ALPHA_URL, Some("alpha")), pr(ALPHA_URL, Some("beta"))]);
    assert_eq!(scene.pass(github(true, &[]), ALPHA_URL).pr_project, "beta");
}

#[test]
fn a_target_that_is_a_head_or_not_a_pr_url_names_no_project() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[pr(ALPHA_URL, Some("alpha"))]);
    for target in [
        "0123456789abcdef0123456789abcdef01234567",
        "https://github.com/owner/alpha/pull/9/files",
        "https://github.com/owner/alpha/issues/9",
        "https://github.com/owner/alpha/pull/",
        "http://github.com/owner/alpha/pull/9",
    ] {
        assert_eq!(
            scene.pass(github(true, &[]), target).pr_project,
            "",
            "{target}"
        );
    }
}

#[test]
fn findings_name_no_pr_project_and_the_apps_come_from_the_tasks_events_alone() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[
        pr(ALPHA_URL, Some("alpha")),
        pr("https://github.com/owner/beta/pull/2", None),
        reviewer("beta"),
    ]);
    let read = FakeVcs::new(github(true, &["owner/alpha", "owner/beta"]));
    let found = scene
        .read(
            &read,
            &scene.root.join("code"),
            ReviewWord::Findings,
            ".scratch/task/review.md",
        )
        .expect("the facts are read");
    assert_eq!(found, facts(&["alpha", "beta"], ""));
}

#[test]
fn the_apps_are_each_project_once_in_the_order_of_the_prs_then_the_reviewers_then_the_named() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[
        reviewer("beta"),
        pr("https://github.com/owner/beta/pull/2", None),
        pr(ALPHA_URL, Some("alpha")),
        pr(ALPHA_URL, Some("alpha")),
        reviewer("alpha"),
    ]);
    assert_eq!(
        scene
            .pass(github(true, &["owner/alpha", "owner/beta"]), ALPHA_URL)
            .apps,
        ["beta", "alpha"]
    );
}

#[test]
fn the_project_named_agent_team_is_the_teams_own_by_name_registered_or_not() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[reviewer("agent-team")]);
    assert_eq!(
        scene.pass(github(true, &[]), ALPHA_URL),
        facts(&["agent-team"], "alpha")
    );
    scene.registry(&[("agent-team", "owner/else", "projects/else")]);
    assert_eq!(
        scene.pass(github(true, &[]), "https://github.com/owner/else/pull/1"),
        facts(&["agent-team"], "agent-team")
    );
    assert_eq!(
        scene.pass(github(false, &[]), "https://github.com/owner/else/pull/1"),
        facts(&[], "agent-team"),
        "with the App off, no project has it"
    );
}

#[test]
fn a_project_whose_primary_checkout_is_the_code_checkout_is_the_teams_own() {
    let scene = Scene::new(&PROJECTS);
    let code = scene.home().join("projects/beta");
    fs::create_dir_all(&code).expect("beta's checkout");
    git(&code, &["init", "-q", "-b", "main"]);
    git(&code, &["remote", "add", "origin", OTHER_ORIGIN]);
    scene.ledger(&[reviewer("alpha"), reviewer("beta")]);
    let read = FakeVcs::new(github(true, &[]));
    let found = scene
        .read(&read, &code, ReviewWord::Pass, ALPHA_URL)
        .expect("the facts are read");
    assert_eq!(found, facts(&["beta"], "alpha"));
}

#[test]
fn a_project_whose_primary_checkout_is_the_code_checkouts_main_worktree_is_the_teams_own() {
    let scene = Scene::new(&PROJECTS);
    let main = scene.home().join("projects/beta");
    fs::create_dir_all(&main).expect("beta's checkout");
    git(&main, &["init", "-q", "-b", "main"]);
    git(&main, &["commit", "-q", "--allow-empty", "-m", "start"]);
    let linked = scene.root.join("linked");
    git(
        &main,
        &[
            "worktree",
            "add",
            "-q",
            "-b",
            "linked",
            &linked.to_string_lossy(),
        ],
    );
    git(&linked, &["remote", "add", "origin", OTHER_ORIGIN]);
    scene.ledger(&[reviewer("alpha"), reviewer("beta")]);
    let read = FakeVcs::new(github(true, &[]));
    let found = scene
        .read(&read, &linked, ReviewWord::Pass, ALPHA_URL)
        .expect("the facts are read");
    assert_eq!(found, facts(&["beta"], "alpha"));
}

#[test]
fn a_project_whose_repo_is_the_code_checkouts_origin_is_the_teams_own_in_any_case() {
    let scene = Scene::new(&PROJECTS);
    scene.origin("git@github.com:OWNER/Beta.git");
    scene.ledger(&[reviewer("alpha"), reviewer("beta")]);
    assert_eq!(
        scene.pass(github(true, &[]), ALPHA_URL),
        facts(&["beta"], "alpha")
    );
}

#[test]
fn a_moved_repository_is_found_and_listed_under_either_owner() {
    let moves = RepoMoves::embedded();
    let moved = moves.moves.first().expect("the embedded moves name one");
    let scene = Scene::new(&[
        ("alpha", "owner/alpha", "projects/alpha"),
        ("moved", &moved.to, "projects/moved"),
    ]);
    let url = format!("https://github.com/{}/pull/4", moved.from);
    scene.ledger(&[]);
    assert_eq!(
        scene.pass(github(true, &[]), &url),
        facts(&[], "moved"),
        "a PR URL under the old owner finds the registered project"
    );
    for listed in [&moved.from, &moved.to] {
        assert_eq!(
            scene.pass(github(true, &[listed]), &url),
            facts(&["moved"], "moved"),
            "the list names it as {listed}"
        );
    }
    scene.origin(&format!("https://github.com/{}.git", moved.from));
    assert_eq!(
        scene.pass(github(true, &[]), &url),
        facts(&["moved"], "moved"),
        "an origin under the old owner is the team's own"
    );
}

#[test]
fn a_registry_that_cannot_be_read_is_refused_with_the_registrys_words() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[pr(ALPHA_URL, Some("alpha"))]);
    fs::write(scene.home().join("projects.toml"), "[alpha]\nrepo = \n").expect("a bad registry");
    let read = FakeVcs::new(github(true, &[]));
    let error = scene
        .read(&read, &scene.root.join("code"), ReviewWord::Pass, ALPHA_URL)
        .expect_err("a registry that does not parse");
    assert_eq!(error.class, Class::Refused);
    assert!(error.to_string().contains("projects.toml"), "{error}");
    fs::remove_file(scene.home().join("projects.toml")).expect("no registry");
    let error = scene
        .read(&read, &scene.root.join("code"), ReviewWord::Pass, ALPHA_URL)
        .expect_err("no registry");
    assert_eq!(error.class, Class::Refused);
    assert!(error.to_string().starts_with("no registry at"), "{error}");
}

#[test]
fn a_registry_is_read_only_when_a_project_must_be_found_so_findings_with_no_projects_need_none() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[]);
    fs::remove_file(scene.home().join("projects.toml")).expect("no registry");
    let read = FakeVcs::new(github(true, &[]));
    let found = scene
        .read(
            &read,
            &scene.root.join("code"),
            ReviewWord::Findings,
            "review.md",
        )
        .expect("nothing to find");
    assert_eq!(found, facts(&[], ""));
}

#[test]
fn a_project_the_registry_does_not_hold_is_refused_whether_or_not_the_app_is_on() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[reviewer("nowhere")]);
    for app_on in [true, false] {
        let read = FakeVcs::new(github(app_on, &[]));
        let error = scene
            .read(&read, &scene.root.join("code"), ReviewWord::Pass, ALPHA_URL)
            .expect_err("an unknown project");
        assert_eq!(
            (error.class, error.to_string()),
            (
                Class::Refused,
                "unknown project 'nowhere'; known: alpha, beta".to_owned()
            ),
            "app on: {app_on}"
        );
    }
}

struct Broken(FakeVcs);

impl Vcs for Broken {
    fn pr(&self, url: &str) -> Result<Pr, Error> {
        self.0.pr(url)
    }

    fn is_ancestor(
        &self,
        repo_dir: &Path,
        ancestor: &str,
        descendant: &str,
    ) -> Result<bool, Error> {
        self.0.is_ancestor(repo_dir, ancestor, descendant)
    }

    fn adds_only_clean_merges(
        &self,
        repo_dir: &Path,
        from: &str,
        to: &str,
        base: &str,
    ) -> Result<bool, Error> {
        self.0.adds_only_clean_merges(repo_dir, from, to, base)
    }

    fn rate_limit(&self) -> Result<RateLimit, Error> {
        self.0.rate_limit()
    }

    fn login(&self) -> Result<Login, Error> {
        self.0.login()
    }

    fn read_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        file: &str,
    ) -> Result<RecordRead, Error> {
        self.0.read_record(repo, remote, ref_name, file)
    }

    fn write_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        record: Record<'_>,
    ) -> Result<RecordWrite, Error> {
        self.0.write_record(repo, remote, ref_name, record)
    }

    fn file_at(&self, repo: &Path, commit: &str, path: &str) -> Result<Vec<u8>, Error> {
        self.0.file_at(repo, commit, path)
    }

    fn capabilities(&self) -> Result<Capabilities, Error> {
        Err(Error::from(VcsReason::ReviewerAppMalformed(PathBuf::from(
            "/code/bin/lib/review-app",
        ))))
    }

    fn origin(&self, dir: &Path) -> Result<Option<String>, Error> {
        self.0.origin(dir)
    }

    fn main_worktree(&self, dir: &Path) -> Result<Option<PathBuf>, Error> {
        self.0.main_worktree(dir)
    }

    fn files(&self, dir: &Path) -> Result<Vec<String>, Error> {
        self.0.files(dir)
    }

    fn changed_files(
        &self,
        repo: &Path,
        before: &str,
        after: &str,
        under: &str,
    ) -> Result<Vec<ChangedFile>, Error> {
        self.0.changed_files(repo, before, after, under)
    }
}

#[test]
fn an_app_config_that_cannot_be_read_is_refused_with_the_readers_words_for_any_project() {
    let scene = Scene::new(&PROJECTS);
    scene.ledger(&[reviewer("alpha")]);
    let broken = Broken(FakeVcs::new(github(true, &[])));
    let error = scene
        .read(
            &broken,
            &scene.root.join("code"),
            ReviewWord::Pass,
            ALPHA_URL,
        )
        .expect_err("a malformed App file");
    assert_eq!(
        (error.class, error.to_string()),
        (
            Class::Refused,
            "/code/bin/lib/review-app is not one id=<n> line and one slug=<s> line".to_owned()
        )
    );
    scene.ledger(&[]);
    let found = scene
        .read(
            &broken,
            &scene.root.join("code"),
            ReviewWord::Findings,
            "review.md",
        )
        .expect("a verdict naming no project reads no App");
    assert_eq!(found, facts(&[], ""));
}
