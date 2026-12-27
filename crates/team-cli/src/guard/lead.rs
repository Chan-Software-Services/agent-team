use std::collections::BTreeSet;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use harness_claude_code::hook::{self, HookEvent, ToolCall, ToolUse};
use serde_json::Value;
use team_guard::lead::{self, Caller, Grant, Refusal, ShellSet, State};
use team_guard::{CANNOT, Guard, Outcome};
use team_model::error::Error;
use team_platform::{LockGuard, Platform, ProcessSpec, Stdio};

use super::{Settings, cannot_start, finish};
use crate::lease::now;
use calls::{Calls, lock_wait_expired};
use session::{Entry, Session, resolved};
use tree::Tree;

mod calls;
mod session;
mod tree;

const STATE: &str = "lead.json";
const LOCK: &str = "lead.lock";
const CALLS: &str = "calls";
const PS_LIMIT: Duration = Duration::from_secs(5);
const LOCK_WAIT: Duration = Duration::from_secs(10);
const STOP_ANYWAY: u8 = 1;

pub(crate) struct Options {
    dir: PathBuf,
    prompt: Option<PathBuf>,
    lock_wait: Duration,
}

impl Options {
    pub(crate) fn new(dir: PathBuf, prompt: Option<PathBuf>) -> Self {
        Self {
            dir,
            prompt,
            lock_wait: LOCK_WAIT,
        }
    }
}

enum Halt {
    Refused(Refusal),
    Undecided { at: &'static str, why: String },
}

impl From<Refusal> for Halt {
    fn from(refusal: Refusal) -> Self {
        Halt::Refused(refusal)
    }
}

type Judged = Result<Option<String>, Halt>;

pub(crate) fn lead(
    options: &Options,
    platform: Result<Box<dyn Platform>, Error>,
    settings: &Settings,
    stdin: &mut dyn Read,
    stdout: &mut dyn Write,
    stderr: &mut dyn Write,
) -> u8 {
    let platform = match platform {
        Ok(platform) => platform,
        Err(error) => return cannot_start(Guard::Lead, &error, settings, stderr),
    };
    let mut input = Vec::new();
    if stdin.read_to_end(&mut input).is_err() {
        input.clear();
    }
    let mut judge = Judge {
        platform: platform.as_ref(),
        options,
        checks: vec!["arguments", "input"],
        opened: None,
        settled: Vec::new(),
    };
    let event = hook::event(&input);
    let judged = judge.event(event.as_ref()).and_then(|answer| {
        let Some(answer) = answer else {
            return Ok(());
        };
        writeln!(stdout, "{answer}").map_err(|error| Halt::Undecided {
            at: "answer",
            why: format!("its answer could not be written ({error})"),
        })
    });
    let passed = judged.is_ok();
    let code = finish(&judge.outcome(judged), settings, stderr);
    if !passed && matches!(event, Some(HookEvent::SubagentStop(_))) {
        STOP_ANYWAY
    } else {
        code
    }
}

struct Judge<'a> {
    platform: &'a dyn Platform,
    options: &'a Options,
    checks: Vec<&'static str>,
    opened: Option<String>,
    settled: Vec<(String, LockGuard)>,
}

struct Shell<'a> {
    helper: &'a str,
    call: &'a str,
    command: &'a str,
    background: bool,
    input: &'a Value,
}

impl<'a> Judge<'a> {
    fn outcome(self, judged: Result<(), Halt>) -> Outcome {
        match judged {
            Ok(()) => Outcome::pass(Guard::Lead, self.checks),
            Err(Halt::Refused(refusal)) => Outcome::refused(
                Guard::Lead,
                self.checks,
                refusal.at.to_owned(),
                refusal.said,
            ),
            Err(Halt::Undecided { at, why }) => Outcome::undecided(
                Guard::Lead,
                self.checks,
                at,
                &format!("{} cannot decide: {why}; {CANNOT}", Guard::Lead.name()),
            ),
        }
    }

    fn event(&mut self, event: Option<&HookEvent>) -> Judged {
        let Some(event) = event else {
            return Err(Halt::Undecided {
                at: "input",
                why: "the hook's input is no event it can read".to_owned(),
            });
        };
        match event {
            HookEvent::PreTool(call) => self.before(call),
            HookEvent::ToolReturned(call) => self.after(call),
            HookEvent::ToolFailed(call) if matches!(call.tool, ToolUse::TaskStop { .. }) => {
                Ok(None)
            }
            HookEvent::ToolFailed(call) => self.after(call),
            HookEvent::SubagentStart(started) => self.started(caller(started)),
            HookEvent::SubagentStop(stopped) => match caller(stopped) {
                Caller::Lead => Ok(None),
                Caller::Helper(id) => self.ended(id),
            },
        }
    }

    fn before(&mut self, call: &ToolCall) -> Judged {
        match &call.tool {
            ToolUse::Agent {
                subagent_type,
                model,
                isolation,
            } => {
                self.checks.push("agent");
                lead::agent(
                    subagent_type.as_deref(),
                    model.as_deref(),
                    isolation.as_deref(),
                )?;
            }
            ToolUse::Monitor => {
                self.checks.push("tool");
                return Err(lead::monitor().into());
            }
            ToolUse::FileWrite { .. }
            | ToolUse::Shell { .. }
            | ToolUse::TaskStop { .. }
            | ToolUse::Other => {}
        }
        match caller(&call.caller) {
            Caller::Lead => self.lead(call),
            Caller::Helper(id) => self.helper(id, call).map_err(|halt| self.naming(halt)),
        }
    }

    fn lead(&mut self, call: &ToolCall) -> Judged {
        match &call.tool {
            ToolUse::FileWrite { path } => {
                self.checks.push("path");
                let session = self.session("path")?;
                let written = self.written(&session, path, &call.cwd)?;
                lead::lead_write(&written, &session.scratch())?;
            }
            ToolUse::Shell { command, .. } => {
                self.checks.push("mark");
                lead::lead_shell(command)?;
            }
            ToolUse::Agent { .. }
            | ToolUse::TaskStop { .. }
            | ToolUse::Monitor
            | ToolUse::Other => {}
        }
        Ok(None)
    }

    fn helper(&mut self, helper: &str, call: &ToolCall) -> Judged {
        self.change(|judge, state| {
            state.live(helper);
            match &call.tool {
                ToolUse::FileWrite { path } => {
                    judge.settle(state)?;
                    judge.write(state, helper, path, &call.cwd)
                }
                ToolUse::Shell {
                    command,
                    background,
                    input,
                } => {
                    judge.settle(state)?;
                    judge.shell(
                        state,
                        &Shell {
                            helper,
                            call: &call.id,
                            command,
                            background: *background,
                            input,
                        },
                    )
                }
                ToolUse::Agent { .. }
                | ToolUse::TaskStop { .. }
                | ToolUse::Monitor
                | ToolUse::Other => Ok(None),
            }
        })
    }

    fn after(&mut self, call: &ToolCall) -> Judged {
        match &call.tool {
            ToolUse::TaskStop { task } => match caller(&call.caller) {
                Caller::Lead => self.ended(task),
                Caller::Helper(_) => Ok(None),
            },
            ToolUse::Shell { .. } => match caller(&call.caller) {
                Caller::Lead => Ok(None),
                Caller::Helper(_) => self.change(|judge, state| {
                    state.returned(&call.id, now().seconds());
                    judge.settle(state)?;
                    Ok(None)
                }),
            },
            ToolUse::FileWrite { .. }
            | ToolUse::Agent { .. }
            | ToolUse::Monitor
            | ToolUse::Other => Ok(None),
        }
    }

    fn started(&mut self, started: Caller<'_>) -> Judged {
        let Caller::Helper(id) = started else {
            return Ok(None);
        };
        self.change(|_, state| {
            state.live(id);
            Ok(None)
        })?;
        self.checks.push("prompt");
        let Some(prompt) = &self.options.prompt else {
            return Err(Halt::Undecided {
                at: "prompt",
                why: "no --prompt names the file a helper is to read".to_owned(),
            });
        };
        Ok(Some(hook::starting_context(&format!(
            "Read {} before your first change: it holds your project's instructions",
            prompt.display()
        ))))
    }

    fn ended(&mut self, helper: &str) -> Judged {
        self.change(|judge, state| {
            state.end(helper, now().seconds());
            judge.settle(state)?;
            Ok(None)
        })
    }

    fn change(&mut self, act: impl FnOnce(&mut Self, &mut State) -> Judged) -> Judged {
        self.checks.push("state");
        let undecided = |why| Halt::Undecided { at: "state", why };
        let lock = self.options.dir.join(LOCK);
        let wait = self.options.lock_wait;
        let _held = self
            .platform
            .lock_exclusive(&lock, Some(wait))
            .map_err(|error| {
                let shown = lock.display();
                undecided(if lock_wait_expired(&error) {
                    format!("{shown} was not free within {} seconds", wait.as_secs())
                } else {
                    format!("{shown} could not be taken ({error})")
                })
            })?;
        let path = self.options.dir.join(STATE);
        let shown = path.display();
        let bytes = self
            .platform
            .read(&path)
            .map_err(|error| undecided(format!("{shown} could not be read ({error})")))?;
        let mut state = State::read(bytes.as_deref())
            .map_err(|error| undecided(format!("{shown} could not be read: {error}")))?;
        let before = state.clone();
        let mut judged = act(self, &mut state);
        let saved = if state == before {
            Ok(())
        } else {
            self.platform
                .replace_private(&path, state.text().as_bytes())
        };
        let settled = std::mem::take(&mut self.settled);
        match saved {
            Ok(()) => {
                for (call, _free) in &settled {
                    self.calls().remove(call);
                }
            }
            Err(error) => {
                judged = Err(undecided(format!("{shown} could not be written ({error})")));
            }
        }
        if let (Err(_), Some(call)) = (&judged, self.opened.take()) {
            self.calls().remove(&call);
        }
        judged
    }

    fn settle(&mut self, state: &mut State) -> Result<(), Halt> {
        let undecided = |why| Halt::Undecided { at: "state", why };
        let calls = self.calls();
        for call in state.over() {
            let Some(free) = calls.free(&call).map_err(undecided)? else {
                state.still_running(&call);
                continue;
            };
            if state.may_still_start(&call, now().seconds()) {
                continue;
            }
            let changed = match state.changes_wanted_since(&call) {
                Some(start) => {
                    let session = self.session("state")?;
                    let before = calls.files_before(&call).map_err(undecided)?;
                    self.tree(&session)
                        .changed(&before, start)
                        .map_err(undecided)?
                }
                None => BTreeSet::new(),
            };
            state.settled(&call, changed);
            self.settled.push((call, free));
        }
        Ok(())
    }

    fn write(&mut self, state: &mut State, helper: &str, path: &str, cwd: &Path) -> Judged {
        self.checks.push("path");
        let undecided = |why| Halt::Undecided { at: "path", why };
        let session = self.session("path")?;
        let written = self.written(&session, path, cwd)?;
        let confinement = resolved(self.platform, &self.options.dir).map_err(undecided)?;
        lead::helper_write(&written, &confinement)?;
        let written = written
            .to_str()
            .ok_or_else(|| undecided(format!("{} is not UTF-8", written.display())))?;
        self.checks.push("holds");
        state.write(helper, written)?;
        Ok(None)
    }

    fn shell(&mut self, state: &mut State, shell: &Shell<'_>) -> Judged {
        self.checks.push("set");
        let undecided = |why| Halt::Undecided { at: "set", why };
        let Shell {
            helper,
            call,
            command,
            background,
            input,
        } = *shell;
        if !lead::call_id(call) {
            return Err(undecided("the call's id is no name for a file".to_owned()));
        }
        let session = self.session("set")?;
        let (grant, more) = self
            .granted(&session, state.shell(helper, background))
            .map_err(undecided)?;
        let text = session.call(&more).map_err(undecided)?;
        let calls = self.calls();
        let start = calls.open(call).map_err(undecided)?;
        self.opened = Some(call.to_owned());
        match &grant {
            Grant::Whole => {
                let files = self.tree(&session).existing_files().map_err(undecided)?;
                calls.keep_files(call, &files).map_err(undecided)?;
            }
            Grant::Files(_) => {}
        }
        calls.keep(call, &text).map_err(undecided)?;
        state.open(call, helper, grant, background, start);
        let mut changed = input.clone();
        if let Some(fields) = changed.as_object_mut() {
            fields.insert("command".to_owned(), lead::marked(command, call).into());
        }
        Ok(Some(hook::updated_input(&changed)))
    }

    fn granted(&self, session: &Session, set: ShellSet) -> Result<(Grant, Vec<Entry>), String> {
        Ok(match set {
            ShellSet::Whole => (
                Grant::Whole,
                vec![
                    Entry::Directory(session.worktree.clone()),
                    Entry::Directory(session.git_directory()?),
                ],
            ),
            ShellSet::Beside(held) => {
                let tree = self.tree(session);
                let files: BTreeSet<String> = held
                    .into_iter()
                    .filter(|path| tree.regular_file(Path::new(path)))
                    .collect();
                let directories = tree.ignored_directories(session.owner()?)?;
                let more = files
                    .iter()
                    .map(|path| Entry::File(PathBuf::from(path)))
                    .chain(directories.into_iter().map(Entry::Directory))
                    .collect();
                (Grant::Files(files), more)
            }
            ShellSet::LeadsAlone => (Grant::Files(BTreeSet::new()), Vec::new()),
        })
    }

    fn naming(&self, halt: Halt) -> Halt {
        match halt {
            Halt::Refused(refusal) => {
                let processes = refusal
                    .left_running_by
                    .as_deref()
                    .map_or_else(Vec::new, |call| self.left_running(call));
                Halt::Refused(refusal.naming(&processes))
            }
            Halt::Undecided { .. } => halt,
        }
    }

    fn left_running(&self, call: &str) -> Vec<u32> {
        let spec = ProcessSpec {
            stdout: Stdio::Capture,
            ..ProcessSpec::new("ps").args(["-ww", "-eo", "pid=,ppid=,args="])
        };
        self.platform
            .spawn(&spec)
            .and_then(|child| self.platform.finish(child, Some(PS_LIMIT)))
            .map_or_else(
                |_| Vec::new(),
                |ended| lead::left_running(&ended.stdout, call),
            )
    }

    fn calls(&self) -> Calls<'a> {
        Calls {
            platform: self.platform,
            dir: self.options.dir.join(CALLS),
        }
    }

    fn tree<'b>(&'b self, session: &'b Session) -> Tree<'b> {
        Tree {
            platform: self.platform,
            worktree: &session.worktree,
        }
    }

    fn session(&self, at: &'static str) -> Result<Session, Halt> {
        Session::read(self.platform, &self.options.dir).map_err(|why| Halt::Undecided { at, why })
    }

    fn written(&self, session: &Session, path: &str, cwd: &Path) -> Result<PathBuf, Halt> {
        session
            .written(self.platform, path, cwd)
            .map_err(|why| Halt::Undecided { at: "path", why })
    }
}

fn caller(caller: &hook::Caller) -> Caller<'_> {
    Caller::of(caller.agent_id.as_deref(), caller.agent_type.as_deref())
}

#[cfg(test)]
mod tests;
