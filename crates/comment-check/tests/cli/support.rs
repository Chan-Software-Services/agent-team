use std::path::{Path, PathBuf};
use std::process::Command;

use tempfile::TempDir;

#[derive(Debug, PartialEq, Eq)]
pub struct Run {
    pub code: i32,
    pub stdout: String,
    pub stderr: String,
}

pub struct Repository {
    directory: TempDir,
}

impl Repository {
    pub fn from_fixture(case: &str) -> Self {
        let directory = tempfile::tempdir().expect("tempdir");
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../tests/fixtures/comment-check")
            .join(case);
        copy_tree(&fixture, directory.path());
        let repository = Self { directory };
        repository.git(&["init", "--quiet"]);
        repository.commit();
        repository
    }

    pub fn empty() -> Self {
        let repository = Self {
            directory: tempfile::tempdir().expect("tempdir"),
        };
        repository.git(&["init", "--quiet"]);
        repository
    }

    pub fn path(&self, path: &str) -> PathBuf {
        self.directory.path().join(path)
    }

    pub fn write(&self, path: &str, contents: &str) {
        let file = self.path(path);
        std::fs::create_dir_all(file.parent().expect("a parent")).expect("create directories");
        std::fs::write(file, contents).expect("write a file");
    }

    pub fn read(&self, path: &str) -> String {
        std::fs::read_to_string(self.path(path)).expect("read a file")
    }

    pub fn commit(&self) {
        self.git(&["add", "--all"]);
        self.git(&["commit", "--quiet", "--allow-empty", "--message", "fixture"]);
    }

    pub fn git(&self, arguments: &[&str]) {
        let status = isolated(Command::new("git"))
            .env("GIT_AUTHOR_NAME", "Fixture")
            .env("GIT_AUTHOR_EMAIL", "fixture@example.invalid")
            .env("GIT_COMMITTER_NAME", "Fixture")
            .env("GIT_COMMITTER_EMAIL", "fixture@example.invalid")
            .args(arguments)
            .current_dir(self.directory.path())
            .status()
            .expect("run git");
        assert!(status.success(), "git {arguments:?} failed");
    }

    pub fn run(&self, arguments: &[&str]) -> Run {
        checker(self.directory.path(), arguments)
    }
}

pub fn checker(directory: &Path, arguments: &[&str]) -> Run {
    finished(checker_command(directory, arguments))
}

pub fn checker_command(directory: &Path, arguments: &[&str]) -> Command {
    let mut command = isolated(Command::new(env!("CARGO_BIN_EXE_comment-check")));
    command.args(arguments).current_dir(directory);
    command
}

pub fn finished(mut command: Command) -> Run {
    let output = command.output().expect("run comment-check");
    Run {
        code: output.status.code().expect("an exit code"),
        stdout: String::from_utf8(output.stdout).expect("UTF-8 on stdout"),
        stderr: String::from_utf8(output.stderr).expect("UTF-8 on stderr"),
    }
}

pub fn passed() -> Run {
    Run {
        code: 0,
        stdout: String::new(),
        stderr: String::new(),
    }
}

pub fn broken(lines: &[&str]) -> Run {
    Run {
        code: 1,
        stdout: lines.iter().map(|line| format!("{line}\n")).collect(),
        stderr: String::new(),
    }
}

fn isolated(mut command: Command) -> Command {
    command
        .env("GIT_CEILING_DIRECTORIES", std::env::temp_dir())
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE");
    command
}

fn copy_tree(from: &Path, to: &Path) {
    std::fs::create_dir_all(to).expect("create a directory");
    for entry in std::fs::read_dir(from).expect("read a fixture directory") {
        let entry = entry.expect("a fixture entry");
        let target = to.join(entry.file_name());
        if entry.file_type().expect("a file type").is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            std::fs::copy(entry.path(), target).expect("copy a fixture file");
        }
    }
}

pub const BASELINE: &str = "comment-check-baseline.json";

pub const THREE_LINES: &str = "// First.\n// Second.\n// New.\nfn run() {}\n";

pub fn baseline_of(entries: &[(&str, usize)]) -> String {
    let entries: Vec<String> = entries
        .iter()
        .map(|(path, lines)| format!("    \"{path}\": {lines}"))
        .collect();
    format!("{{\n  \"files\": {{\n{}\n  }}\n}}\n", entries.join(",\n"))
}

pub fn assert_cannot_run(run: &Run, why: &str) {
    assert_eq!((run.code, run.stdout.as_str()), (2, ""), "{run:?}");
    assert!(
        run.stderr.starts_with("comment-check: ") && run.stderr.contains(why),
        "stderr does not say {why:?}: {run:?}"
    );
}
