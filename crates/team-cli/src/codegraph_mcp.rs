//! `team codegraph-mcp`: a stdio MCP server that stands in for CodeGraph's own.
//! Its one tool, `codegraph_explore`, runs `codegraph sync` and then `codegraph explore` afresh
//! for each call, since CodeGraph's own server holds a database connection a second server in the
//! same worktree would fight over.
//! The reader thread answers everything but a `tools/call` at once and queues each call; one
//! worker runs the calls in arrival order, so a cancel or the end of the input reaches the step
//! that is running.

use std::collections::VecDeque;
use std::fs;
use std::io::{BufRead, Write};
use std::path::{Component, Path, PathBuf};
use std::process::ExitStatus;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_model::error::{Error, HarnessReason, PlatformReason};
use team_platform::{Platform, ProcessSpec, Stdio};

use crate::stdio_mcp::{self, text};

const TOOL: &str = "codegraph_explore";

const INSTRUCTIONS: &str = "CodeGraph indexes this worktree's code. Its one tool, codegraph_explore, answers a question about the code with the verbatim, line-numbered source of the relevant symbols, grouped by file, and the call paths among them, so one call usually replaces a grep and several file reads. Each call runs CodeGraph afresh and first syncs its index with the files as they are now, so it takes a second or two. When a call fails, go on with grep and reads, or run codegraph explore in the shell.";

const TOOL_DESCRIPTION: &str = "Find and understand code before grep, find or reading whole files: returns the verbatim, line-numbered source of the symbols relevant to a question, grouped by file, with the call paths among them, in one call. Treat the source it returns as already read. The query can be a natural-language question or symbol and file names. Each call first syncs the index with the files as they are now.";

const GO_ON: &str = "Go on with grep and reads.";

/// The most bytes of CodeGraph's answer a call returns.
const ANSWER_MAX: usize = 200_000;

/// The longest reason a failed step gives, in characters.
const REASON_MAX: usize = 300;

/// What a call with less than this left, after waiting behind others, does not start.
const LEAST_LEFT: Duration = Duration::from_secs(5);

/// What the sync leaves of a call's time for its explore.
const KEPT_FOR_EXPLORE: Duration = Duration::from_secs(15);

/// A step shorter than this is not run: a sync is skipped, an explore gets this much.
const LEAST_STEP: Duration = Duration::from_secs(1);

pub struct Settings {
    pub worktree: PathBuf,
    pub program: PathBuf,
    pub call: Duration,
    pub sync: Duration,
    pub explore: Duration,
}

impl Settings {
    /// The settings, refusing a worktree or program that is not an absolute path, or a worktree
    /// that is not a directory.
    pub fn checked(
        worktree: PathBuf,
        program: PathBuf,
        call: Duration,
        sync: Duration,
        explore: Duration,
    ) -> Result<Self, Error> {
        for (option, path) in [("--worktree", &worktree), ("--program", &program)] {
            if !path.is_absolute() {
                return Err(Error::from(HarnessReason::PathNotAbsolute {
                    option: option.to_owned(),
                    path: path.clone(),
                }));
            }
        }
        if !fs::metadata(&worktree).is_ok_and(|metadata| metadata.is_dir()) {
            return Err(Error::from(HarnessReason::WorktreeNotADirectory(worktree)));
        }
        Ok(Self {
            worktree,
            program,
            call,
            sync,
            explore,
        })
    }
}

struct Call {
    id: Value,
    arguments: Value,
    arrived: Instant,
}

struct Running {
    id: Value,
    stop: Arc<AtomicBool>,
}

#[derive(Default)]
struct Queue {
    waiting: VecDeque<Call>,
    running: Option<Running>,
    closed: bool,
}

struct Shared<W> {
    queue: Mutex<Queue>,
    wake: Condvar,
    output: Mutex<W>,
    failure: Mutex<Option<Error>>,
}

fn locked<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl<W: Write> Shared<W> {
    fn write(&self, answer: &Value) -> Result<(), Error> {
        stdio_mcp::write_answer(&mut *locked(&self.output), answer)
    }

    fn cancel(&self, id: &Value) {
        let mut queue = locked(&self.queue);
        if let Some(at) = queue.waiting.iter().position(|call| call.id == *id) {
            queue.waiting.remove(at);
        } else if let Some(running) = queue.running.as_ref().filter(|running| running.id == *id) {
            running.stop.store(true, Ordering::Release);
        }
    }

    fn close(&self) {
        let mut queue = locked(&self.queue);
        queue.closed = true;
        queue.waiting.clear();
        if let Some(running) = &queue.running {
            running.stop.store(true, Ordering::Release);
        }
        self.wake.notify_all();
    }

    fn enqueue(&self, call: Call) {
        let mut queue = locked(&self.queue);
        if !queue.closed {
            queue.waiting.push_back(call);
            self.wake.notify_all();
        }
    }

    /// The next call to run, with the flag that stops it, or `None` once the input has ended.
    fn take(&self) -> Option<(Call, Arc<AtomicBool>)> {
        let mut queue = locked(&self.queue);
        loop {
            if queue.closed {
                return None;
            }
            if let Some(call) = queue.waiting.pop_front() {
                let stop = Arc::new(AtomicBool::new(false));
                queue.running = Some(Running {
                    id: call.id.clone(),
                    stop: Arc::clone(&stop),
                });
                return Some((call, stop));
            }
            queue = self
                .wake
                .wait(queue)
                .unwrap_or_else(PoisonError::into_inner);
        }
    }

    fn done(&self) {
        locked(&self.queue).running = None;
    }

    fn fail(&self, error: Error) {
        let mut failure = locked(&self.failure);
        if failure.is_none() {
            *failure = Some(error);
        }
    }
}

/// Serves the requests `input` holds until it ends, answering on `output`.
pub fn serve<W: Write + Send>(
    platform: &(dyn Platform + Send + Sync),
    settings: &Settings,
    input: &mut dyn BufRead,
    output: W,
) -> Result<(), Error> {
    let shared = Shared {
        queue: Mutex::new(Queue::default()),
        wake: Condvar::new(),
        output: Mutex::new(output),
        failure: Mutex::new(None),
    };
    let ended = thread::scope(|scope| {
        let worker = scope.spawn(|| work(platform, settings, &shared));
        let ended = read(&shared, input);
        shared.close();
        if let Err(panic) = worker.join() {
            std::panic::resume_unwind(panic);
        }
        ended
    });
    ended?;
    match locked(&shared.failure).take() {
        Some(error) => Err(error),
        None => Ok(()),
    }
}

fn read<W: Write>(shared: &Shared<W>, input: &mut dyn BufRead) -> Result<(), Error> {
    while let Some(line) = stdio_mcp::next_line(input)? {
        let request = match stdio_mcp::parse(&line) {
            Ok(request) => request,
            Err(refusal) => {
                shared.write(&refusal)?;
                continue;
            }
        };
        if request.method.as_deref() == Some("notifications/cancelled") {
            if let Some(id) = request.params.get("requestId") {
                shared.cancel(id);
            }
            continue;
        }
        let Some(id) = request.id else { continue };
        let params = request.params;
        let result = match request.method.as_deref() {
            Some("initialize") => stdio_mcp::initialize(&params, "codegraph", Some(INSTRUCTIONS)),
            Some("ping") => json!({}),
            Some("tools/list") => stdio_mcp::tools_list(tool()),
            Some("tools/call") => {
                match params.get("name").and_then(Value::as_str) {
                    Some(TOOL) => shared.enqueue(Call {
                        id,
                        arguments: params.get("arguments").cloned().unwrap_or(Value::Null),
                        arrived: Instant::now(),
                    }),
                    other => shared.write(&stdio_mcp::no_tool(&id, other, TOOL))?,
                }
                continue;
            }
            other => {
                shared.write(&stdio_mcp::no_method(&id, other))?;
                continue;
            }
        };
        shared.write(&stdio_mcp::result(&id, result))?;
    }
    Ok(())
}

fn tool() -> Value {
    json!({
        "name": TOOL,
        "description": TOOL_DESCRIPTION,
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {
                    "type": "string",
                    "description": "Symbol names, file names or short code terms (\"AuthService loginUser session.ts\"), or a natural-language question.",
                },
                "maxFiles": {
                    "type": "number",
                    "description": "How many files to return source from, 1 to 20; CodeGraph sizes it to the project when it is left out.",
                },
                "projectPath": {
                    "type": "string",
                    "description": "Another indexed project to explore instead of this worktree; an absolute path, or one relative to the worktree.",
                },
            },
            "required": ["query"],
            "additionalProperties": false,
        },
        "annotations": {"readOnlyHint": true, "openWorldHint": false},
        "_meta": {"anthropic/alwaysLoad": true},
    })
}

fn work<W: Write>(
    platform: &(dyn Platform + Send + Sync),
    settings: &Settings,
    shared: &Shared<W>,
) {
    while let Some((call, stop)) = shared.take() {
        let answer = run(platform, settings, &call, &stop);
        shared.done();
        if stop.load(Ordering::Acquire) {
            continue;
        }
        if let Err(error) = shared.write(&stdio_mcp::result(&call.id, answer)) {
            shared.fail(error);
        }
    }
}

/// How one step of a call ended.
enum Step {
    Ended {
        status: ExitStatus,
        stdout: String,
        stderr: String,
    },
    /// It was stopped, by its limit or by a cancel.
    Stopped,
    /// It was not started, or its end could not be read; the words say why.
    Unrunnable(String),
}

fn run(
    platform: &(dyn Platform + Send + Sync),
    settings: &Settings,
    call: &Call,
    stop: &AtomicBool,
) -> Value {
    let Some(query) = call
        .arguments
        .get("query")
        .and_then(Value::as_str)
        .filter(|query| !query.trim().is_empty())
    else {
        return failed(&format!(
            "{TOOL} needs a query: symbol names, file names or a question. {GO_ON}"
        ));
    };
    let waited = call.arrived.elapsed();
    let left = settings.call.saturating_sub(waited);
    if left < LEAST_LEFT && waited >= LEAST_STEP {
        return failed(&format!(
            "This call waited {} seconds behind this session's earlier CodeGraph calls, too long to run within its time; call it again. {GO_ON}",
            waited.as_secs()
        ));
    }
    let root = root_of(&settings.worktree, &call.arguments);
    let mut note = None;
    if root.starts_with(&settings.worktree) {
        let limit = settings.sync.min(left.saturating_sub(KEPT_FOR_EXPLORE));
        note = if limit < LEAST_STEP {
            Some("skipped, since this call waited behind earlier ones".to_owned())
        } else {
            let sync = step(
                platform,
                settings,
                &["sync".into(), root.clone().into_os_string()],
                limit,
                stop,
            );
            match sync {
                Step::Unrunnable(cause) => return unstarted(&cause),
                Step::Stopped => Some(format!("it did not end within {} seconds", limit.as_secs())),
                Step::Ended { status, .. } if status.success() => None,
                Step::Ended { status, stderr, .. } => Some(reason(&stderr, &status)),
            }
        };
    }
    if stop.load(Ordering::Acquire) {
        return failed("");
    }
    let limit = settings
        .explore
        .min(settings.call.saturating_sub(call.arrived.elapsed()))
        .max(LEAST_STEP);
    let mut arguments = vec!["explore".into(), "-p".into(), root.into_os_string()];
    if let Some(files) = call
        .arguments
        .get("maxFiles")
        .and_then(Value::as_f64)
        .filter(|files| files.is_finite())
    {
        arguments.push("--max-files".into());
        arguments.push(format!("{}", files.floor()).into());
    }
    arguments.push("--".into());
    arguments.push(query.into());
    match step(platform, settings, &arguments, limit, stop) {
        Step::Unrunnable(cause) => unstarted(&cause),
        Step::Stopped => failed(&format!(
            "CodeGraph's explore did not answer within {} seconds, so it was stopped. {GO_ON}",
            limit.as_secs()
        )),
        Step::Ended {
            status,
            stdout,
            stderr,
        } if !status.success() => {
            let said = clean(&stdout);
            let because = reason(&stderr, &status);
            failed(&if said.is_empty() {
                format!("CodeGraph's explore failed ({because}). {GO_ON}")
            } else {
                format!("CodeGraph's explore failed ({because}).\n\n{said}\n\n{GO_ON}")
            })
        }
        Step::Ended { stdout, .. } => {
            let answer = cut(&clean(&stdout));
            let answer = if answer.is_empty() {
                "CodeGraph's explore answered nothing.".to_owned()
            } else {
                answer
            };
            text(
                &match note {
                    Some(because) => format!(
                        "CodeGraph's sync before this answer failed ({because}), so a file changed since its last sync may show its older indexed source.\n\n{answer}"
                    ),
                    None => answer,
                },
                false,
            )
        }
    }
}

fn failed(words: &str) -> Value {
    text(words, true)
}

fn unstarted(cause: &str) -> Value {
    failed(&format!(
        "CodeGraph could not be started ({cause}). {GO_ON}"
    ))
}

fn step(
    platform: &(dyn Platform + Send + Sync),
    settings: &Settings,
    arguments: &[std::ffi::OsString],
    limit: Duration,
    stop: &AtomicBool,
) -> Step {
    let mut spec = ProcessSpec::new(&settings.program).args(arguments.iter().cloned());
    spec.directory = Some(settings.worktree.clone());
    spec.environment = vec![
        ("CODEGRAPH_TELEMETRY".into(), "0".into()),
        ("DO_NOT_TRACK".into(), "1".into()),
    ];
    spec.stdin = Stdio::Null;
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let child = match platform.spawn(&spec) {
        Ok(child) => child,
        Err(error) => return Step::Unrunnable(cause_of(&error)),
    };
    match platform.finish_or_stop(child, Some(limit), stop) {
        Ok(finished) => match finished.status {
            Some(status) => Step::Ended {
                status,
                stdout: finished.stdout,
                stderr: finished.stderr,
            },
            None => Step::Stopped,
        },
        Err(error) => Step::Unrunnable(cause_of(&error)),
    }
}

/// An error's words as `<program>: <cause>` when it is a spawn failure.
fn cause_of(error: &Error) -> String {
    if let team_model::error::Reason::Platform(PlatformReason::SpawnFailed { program, cause }) =
        &error.reason
    {
        return format!("{}: {cause}", program.display());
    }
    error.reason.to_string()
}

/// The root of a call: its `projectPath`, taken from the worktree when relative, else the worktree.
fn root_of(worktree: &Path, arguments: &Value) -> PathBuf {
    let Some(path) = arguments
        .get("projectPath")
        .and_then(Value::as_str)
        .filter(|path| !path.trim().is_empty())
    else {
        return worktree.to_path_buf();
    };
    let mut root = PathBuf::new();
    for part in worktree.join(path).components() {
        match part {
            Component::ParentDir => {
                root.pop();
            }
            Component::CurDir => {}
            Component::Prefix(_) | Component::RootDir | Component::Normal(_) => {
                root.push(part.as_os_str())
            }
        }
    }
    root
}

/// The last line of `stderr` that has words, with escape sequences removed and cut to
/// [`REASON_MAX`] characters, else the status' exit.
fn reason(stderr: &str, status: &ExitStatus) -> String {
    let stripped = strip_escapes(stderr);
    match stripped
        .lines()
        .rev()
        .map(str::trim)
        .find(|line| !line.is_empty())
    {
        Some(line) => line.chars().take(REASON_MAX).collect(),
        None => status.code().map_or_else(
            || "it was ended by a signal".to_owned(),
            |code| format!("exit {code}"),
        ),
    }
}

fn clean(stdout: &str) -> String {
    stdout.trim_start_matches('\n').trim_end().to_owned()
}

fn strip_escapes(words: &str) -> String {
    let mut kept = String::with_capacity(words.len());
    let mut characters = words.chars();
    while let Some(character) = characters.next() {
        if character != '\u{1b}' {
            kept.push(character);
        } else if characters.clone().next() == Some('[') {
            characters.next();
            for sequence in characters.by_ref() {
                if ('@'..='~').contains(&sequence) {
                    break;
                }
            }
        }
    }
    kept
}

/// `answer`, or its first [`ANSWER_MAX`] bytes cut on a character boundary and a line saying so.
fn cut(answer: &str) -> String {
    if answer.len() <= ANSWER_MAX {
        return answer.to_owned();
    }
    let mut kept = String::new();
    for character in answer.chars() {
        if kept.len() + character.len_utf8() > ANSWER_MAX {
            break;
        }
        kept.push(character);
    }
    kept.push_str("\n[cut at 200,000 bytes]");
    kept
}
