use std::ffi::OsString;
use std::io::ErrorKind;
use std::path::PathBuf;

use serde_json::Value;
use team_model::canonical::RepoMoves;
use team_model::error::{ConfigReason, Error, PlatformReason};
use team_model::registry::{Registry, python_json};
use team_platform::Platform;
use team_platform::config::{registry_text, same_path};

use crate::Out;

const USAGE: &str = "usage: team project <name> [<key>] | --list | --find <key> <value> | --check";

pub const HELP: &str = "Forms:\n\
team project <name>          the project as JSON, every path with a fixed root absolute\n\
team project <name> <key>    one value; a dotted key such as pool.provider works; strings print bare, lists, tables and booleans as JSON; test_commands\n\
\x20                             prints one string a line\n\
team project --list          the project names, one per line, in file order\n\
team project --find <key> <value>\n\
\x20                            the projects whose key (dotted, as above) is the value, or holds it when a list, one per line; a boolean is true or false, repo compares in any case and across a move of bin/lib/repo-moves.json either way, and path, pool.slots, pool.lease and pool.return as the same file, however spelled (a symlink, or another case on a case-insensitive filesystem); a key no project has is refused\n\
team project --check         check the whole file and list every problem; the names coordinator, task, all and own are reserved; a repo that is a move's from in bin/lib/repo-moves.json is named with the repo to set, which only --check refuses\n\
Reads projects.toml in the team home through the platform, whether teamd runs or not.\n\
A file that is not TOML is refused with its line and column and the parser's own words, and a pattern that does not compile with the regex crate's.\n\
\n\
The registry has one table per project the team works on, keyed by its short name.\n\
Per project:\n\
\x20 repo             the GitHub repository, owner/name\n\
\x20 path             the primary checkout\n\
\x20 base             the branch tasks start from and PRs target\n\
\x20 delivery         how a builder delivers: \"no-mistakes\" (the gate opens the PR) or \"direct-pr\"\n\
\x20 merge_method     how team-merge merges a PR: \"merge\", \"squash\" or \"rebase\"\n\
\x20 required_checks  checks that must be present and green on the PR's head, beyond the\n\
\x20                  server's own required checks\n\
\x20 local_checks     optional: shell commands, run from the root of a checkout of the PR's exact\n\
\x20                  head, that must all pass before team-merge merges it (default none);\n\
\x20                  team-checks runs them, for team-merge and for the workers alike\n\
\x20 test_commands    optional: the words that start the project's test commands, one string each\n\
\x20                  (\"cargo nextest\", \"pytest\"); a worker's shell sends a call that starts with one\n\
\x20                  through team-heavy test, which starts it once the machine has room for it.\n\
\x20                  Without the key the team's default list is in force: \"cargo test\",\n\
\x20                  \"cargo nextest\", \"cargo build\", \"cargo check\", \"cargo clippy\", \"bats\",\n\
\x20                  \"shellcheck\", \"pytest\", \"go test\", \"npm test\", \"npm run test\", \"node --test\",\n\
\x20                  \"vitest\", \"jest\", \"tsc\", \"make test\", \"npx vitest\", \"npx jest\", \"npx tsc\",\n\
\x20                  \"python -m pytest\", \"python3 -m pytest\", \"uv run pytest\". A key replaces the\n\
\x20                  default, so it names every command the project wants routed; an empty list\n\
\x20                  leaves the project unrouted, its spikes admitted only when\n\
\x20                  a command asks for itself\n\
\x20 changed_tests    optional: how a builder runs the tests its change reaches, one line of text\n\
\x20                  team-brief puts in each builder brief, its presence saying CI (or the\n\
\x20                  local_checks a reviewer and team-merge run) runs the whole suite (default\n\
\x20                  none: nothing but the builder runs the project's whole suite, once at its end)\n\
\x20 docs_check       optional: one shell command on one line that says whether a branch's docs\n\
\x20                  still match its code, which a builder's session runs before it sends a report that\n\
\x20                  a review follows (default none); it does its own git fetch, and runs with bash -c\n\
\x20                  from the root of the builder's worktree for at most 60 seconds: exit 0 passes,\n\
\x20                  exit 1 with something on stdout refuses the report, and any other end is a check\n\
\x20                  that did not run, so the report goes through\n\
\x20 branch_ci        optional: the file name of the workflow under .github/workflows/ whose run a\n\
\x20                  builder waits on, such as \"ci.yml\", its presence saying the project's\n\
\x20                  builders run CI on their branch; it needs changed_tests and\n\
\x20                  delivery = \"direct-pr\" (default none)\n\
\x20 kept_pictures    optional: the directory of the project's kept pictures, the PNG files of its\n\
\x20                  screens that it commits and draws again when a screen's look changes, as a\n\
\x20                  path from the repository's root with no / at its end and no empty or .\n\
\x20                  part (default none)\n\
\x20 uptime           optional: the project's production checks, which the lease holder's teamd\n\
\x20                  runs at each heartbeat mark (team uptime), an array of tables ([[<name>.uptime]]), each with\n\
\x20                  exactly three strings (default none):\n\
\x20                    name     the check's name, lowercase letters, digits and dashes, once in\n\
\x20                             the project\n\
\x20                    url      what it fetches with a plain GET: https:// to a host, or http://\n\
\x20                             only to this machine's loopback (127.0.0.1, localhost or ::1),\n\
\x20                             with no user name or password, on one line with no spaces\n\
\x20                    expect   the text a good answer's body holds, one line of 1 to 200\n\
\x20                             characters\n\
\x20                  the projects together list at most 10, which fit one teamd round's time\n\
\x20 task_dir         a task's scratch directory\n\
\x20 docs             what a worker reads first\n\
\x20 toolkits         the toolkits a worker of this project may be given, an allow list\n\
\x20                  team-worker enforces: it refuses any other in the project's worktrees\n\
\x20                  but a skills-only one, as its header defines it (T0, the load check, takes\n\
\x20                  one unlisted but prod-* and vercel-read); a new one that is not skills-only\n\
\x20                  takes Daniel's yes, then its name here\n\
\x20 visibility       optional: \"public\" or \"private\", the GitHub repository's visibility, which\n\
\x20                  team-worker states in each worker's autoMode lines (default \"public\", the\n\
\x20                  reading that treats whatever reaches the repository as published)\n\
\x20 confine          optional: \"off\" or \"on\", the builders' switch: whether team-worker runs every\n\
\x20                  shell command of the project's builders through the program\n\
\x20                  bin/lib/confine-session writes for the session, its shell and shell prefix,\n\
\x20                  where the kernel refuses a delete outside the session's roots (default \"off\");\n\
\x20                  its topic, planner, reviewer and lead sessions run write-confined whatever it says\n\
\x20 design_watch     optional: true or false, whether teamd holds each new review-notes proposal\n\
\x20                  (team findings record) for the weekly architecture review's triage and\n\
\x20                  team-next pauses a churning task with a design-<head8> ask, and team-tickets\n\
\x20                  --check requires the spec's ## Design section where the worktree keeps docs/adr/\n\
\x20                  (default false)\n\
\x20 notes_look       optional: true or false, whether the project's weekly notes look sorts its\n\
\x20                  reviews' plain notes (team findings record), a user note aside; --check\n\
\x20                  refuses a project that sets both it and design_watch (default false)\n\
Per project pool ([<name>.pool]), where task worktrees come from:\n\
\x20 provider         \"treehouse\" (leased pre-warmed slots) or \"git\" (plain git worktrees)\n\
\x20 lease, return    treehouse only: the lease and return commands, run from the primary\n\
\x20                  checkout: lease <holder> prints the leased slot's path; return <slot> hands\n\
\x20                  it back, and passes --force and --if-lease-holder <holder> on to treehouse\n\
\x20                  return (team-open forces back a slot its own lease dirtied)\n\
\x20 slots            the registered slot paths, taken first; for git, optional (default []), each\n\
\x20                  <primary>/.claude/worktrees/<n> is trusted too and made on demand when no\n\
\x20                  registered one is free; for treehouse, each other numbered slot in their\n\
\x20                  pool's folder, which treehouse makes\n\
Per project stack ([<name>.stack]), optional: the Docker stacks team-stack manages for the\n\
project's worktrees (sops/docker.md); a project without one has none:\n\
\x20 compose          the project's compose wrapper, which meets the wrapper contract\n\
\x20 seed             the command that seeds a stack, run with team-stack env's exports\n\
\x20 log_services     the services whose logs team-stack down saves\n\
\x20 images           optional: the shared image repositories the reaper manages (default none)\n\
\x20 legacy_images    optional: patterns of image repositories reap --legacy may remove\n\
\x20                  (default none)\n\
\x20 legacy_gate      optional: the pattern of the project names of gate stacks with no team\n\
\x20                  labels (default none)\n\
A pattern is an extended regular expression matched against a whole name, kept to what\n\
Python, jq and Bash read alike: literals, ., bracket expressions, *, +, ?, {n,m}, | and\n\
groups; --check refuses one that does not compile, a backslash class such as \\d, and a (?...)\n\
group such as a lookaround.\n\
Paths in the file are relative to $HOME, except pool.lease and pool.return (relative to the\n\
primary checkout) and task_dir, docs, stack.compose and stack.seed (relative to a worktree, so\n\
they stay relative).\n\
A new key goes in this list and in the reader's key lists. A retired key is refused by --check alone: merge_with_plan, retired by T276, since a PR\n\
merges once its gates pass; models, which moved to the team home's models.toml\n\
(sops/models.md), where every session category's model and effort is chosen (team models).\n\
\n\
Every command refuses a registry that fails --check, but for an unknown key, a retired key and a repo that moved owner, which only --check refuses.\n\
Exit 0 done, 1 refused or a check failed, 2 usage error.";

#[derive(Debug, Default)]
pub struct Settings {
    pub home: Option<PathBuf>,
}

impl Settings {
    #[must_use]
    pub fn from_process() -> Self {
        Self {
            home: std::env::var_os("HOME")
                .filter(|home| !home.is_empty())
                .map(PathBuf::from),
        }
    }
}

enum Form<'a> {
    Check,
    List,
    Find(&'a str, &'a str),
    Project(&'a str, Option<&'a str>),
}

fn form(words: &[String]) -> Option<Form<'_>> {
    match words {
        [word] if word == "--check" => Some(Form::Check),
        [word] if word == "--list" => Some(Form::List),
        [word, key, value] if word == "--find" => Some(Form::Find(key, value)),
        [name] if !name.starts_with('-') => Some(Form::Project(name, None)),
        [name, key] if !name.starts_with('-') => Some(Form::Project(name, Some(key))),
        _ => None,
    }
}

fn printed(value: Value) -> String {
    match value {
        Value::String(text) => format!("{text}\n"),
        other @ (Value::Null
        | Value::Bool(_)
        | Value::Number(_)
        | Value::Array(_)
        | Value::Object(_)) => format!("{}\n", python_json(&other, true)),
    }
}

fn moves() -> Result<RepoMoves, Error> {
    let path = crate::ask::lib().join("repo-moves.json");
    let read = match std::fs::read_to_string(&path) {
        Ok(text) => RepoMoves::parse(&text).map_err(|error| error.to_string()),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(RepoMoves::embedded().clone()),
        Err(error) => Err(error.to_string()),
    };
    read.map_err(|cause| Error::from(ConfigReason::RepoMovesUnreadable { path, cause }))
}

fn refuse(error: &Error, out: &mut Out<'_>) -> u8 {
    for line in error.to_string().lines() {
        let _ignored = writeln!(out.stderr, "team project: {line}");
    }
    error.exit_code()
}

pub fn run(
    settings: &Settings,
    platform: impl FnOnce() -> Result<Box<dyn Platform>, Error>,
    words: &[OsString],
    out: &mut Out<'_>,
) -> u8 {
    let words: Vec<String> = words
        .iter()
        .map(|word| word.to_string_lossy().into_owned())
        .collect();
    let Some(form) = form(&words) else {
        let _ignored = writeln!(out.stderr, "team project: {USAGE}");
        return 2;
    };
    match read(settings, platform, &form, out) {
        Ok(code) => code,
        Err(error) => refuse(&error, out),
    }
}

fn read(
    settings: &Settings,
    platform: impl FnOnce() -> Result<Box<dyn Platform>, Error>,
    form: &Form<'_>,
    out: &mut Out<'_>,
) -> Result<u8, Error> {
    let home = settings
        .home
        .clone()
        .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
    let platform = platform()?;
    let team_home = platform.team_home()?;
    let (path, text) = registry_text(platform.as_ref(), &team_home)?;
    let registry = match form {
        Form::Check => Registry::check(&path, &text, &moves()?),
        Form::List | Form::Find(..) | Form::Project(..) => Registry::parse(&path, &text),
    }
    .map_err(Error::from)?;
    let said = match form {
        Form::Check => format!(
            "{}: {} projects ok\n",
            path.display(),
            registry.projects.len()
        ),
        Form::List => format!("{}\n", registry.names().join("\n")),
        Form::Find(key, value) => {
            let same = |held: &str, wanted: &str| same_path(platform.as_ref(), held, wanted);
            let moves = if *key == "repo" {
                moves()?
            } else {
                RepoMoves::default()
            };
            let found = registry
                .find(&home, key, value, &moves, &same)
                .map_err(|key| Error::from(ConfigReason::NoProjectHasKey(key)))?;
            found.iter().map(|name| format!("{name}\n")).collect()
        }
        Form::Project(name, key) => {
            let project = registry.project(name)?;
            match key {
                None => printed(project.resolved(&home)),
                Some("test_commands") => project
                    .test_commands
                    .iter()
                    .map(|command| format!("{command}\n"))
                    .collect(),
                Some(key) => printed(project.lookup(&home, key).map_err(|missing| {
                    Error::from(ConfigReason::ProjectKeyMissing {
                        name: (*name).to_owned(),
                        key: (*key).to_owned(),
                        at: missing.at,
                        has: missing.has,
                    })
                })?),
            }
        }
    };
    out.stdout.write_all(said.as_bytes()).map_err(|error| {
        Error::from(PlatformReason::PathUnavailable {
            action: team_model::error::FileAction::Append,
            path: PathBuf::from("/dev/stdout"),
            cause: error.to_string(),
        })
    })?;
    Ok(0)
}
