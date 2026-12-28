use std::path::PathBuf;
use std::time::Duration;

use team_platform::Platform;
use team_platform::config;
use team_platform::process::{Finished, ProcessSpec, Stdio};

pub const LIMIT: Duration = Duration::from_secs(60);

const WORDS_AT_MOST: usize = 8_000;

const CUT: &str = "[cut at 8,000 characters: run it for the rest]";

const REASON_AT_MOST: usize = 300;

pub struct Settings {
    pub project: String,
    pub worktree: PathBuf,
    pub limit: Duration,
}

pub enum Outcome {
    Passed,
    Refused(String),
    DidNotRun(String),
}

impl Settings {
    pub fn run(&self, platform: &dyn Platform) -> Outcome {
        let registry = match platform
            .team_home()
            .and_then(|home| config::registry(platform, &home))
        {
            Ok(registry) => registry,
            Err(error) => {
                let error = error.to_string();
                let first = error.lines().next().unwrap_or_default();
                return did_not_run(&format!("projects.toml does not read: {first}"), None);
            }
        };
        let Some(project) = registry.get(&self.project) else {
            let why = format!("projects.toml holds no project {}", self.project);
            return did_not_run(&why, None);
        };
        let Some(command) = project.docs_check.as_deref() else {
            return Outcome::Passed;
        };
        let finished = platform
            .spawn(&self.spec(command))
            .and_then(|child| platform.finish(child, Some(self.limit)));
        match finished {
            Ok(finished) => self.judged(command, &finished),
            Err(error) => did_not_run(&error.to_string(), Some(command)),
        }
    }

    fn spec(&self, command: &str) -> ProcessSpec {
        let mut spec = ProcessSpec::new("bash").args(["-c", command]);
        spec.directory = Some(self.worktree.clone());
        spec.environment
            .push(("GIT_TERMINAL_PROMPT".into(), "0".into()));
        spec.stdout = Stdio::Capture;
        spec.stderr = Stdio::Capture;
        spec
    }

    fn judged(&self, command: &str, finished: &Finished) -> Outcome {
        let Some(status) = finished.status else {
            let why = format!("it ran past {} seconds", self.limit.as_secs());
            return did_not_run(&why, Some(command));
        };
        match status.code() {
            Some(0) => Outcome::Passed,
            Some(1) if !finished.stdout.trim().is_empty() => Outcome::Refused(format!(
                "refused: {project}'s docs check failed, so nothing was sent; fix what it says, commit, push where your brief has you push, and report again, or report blocked if the check itself is broken. `{command}` said:\n{words}",
                project = self.project,
                words = words(&finished.stdout, &finished.stderr),
            )),
            Some(code) => did_not_run(&ended_with(code, &finished.stderr), Some(command)),
            None => did_not_run("it was stopped by a signal", Some(command)),
        }
    }
}

fn did_not_run(why: &str, command: Option<&str>) -> Outcome {
    let remedy = command.map_or_else(String::new, |command| {
        format!(
            ": run `{command}` in your worktree, and if it names a fault, fix it and report the new head"
        )
    });
    Outcome::DidNotRun(format!("the docs check did not run ({why}){remedy}"))
}

fn ended_with(code: i32, stderr: &str) -> String {
    let reason = stderr.lines().rfind(|line| !line.trim().is_empty());
    match reason {
        Some(line) => format!(
            "it ended with exit {code}: {}",
            line.trim().chars().take(REASON_AT_MOST).collect::<String>()
        ),
        None => format!("it ended with exit {code}"),
    }
}

fn words(stdout: &str, stderr: &str) -> String {
    let (stdout, stderr) = (stdout.trim_end(), stderr.trim_end());
    let whole = if stderr.is_empty() {
        stdout.to_owned()
    } else {
        format!("{stdout}\n{stderr}")
    };
    match whole.char_indices().nth(WORDS_AT_MOST) {
        None => whole,
        Some(_) => {
            let kept: String = whole.chars().take(WORDS_AT_MOST).collect();
            format!("{kept}\n{CUT}")
        }
    }
}
