use std::ffi::OsString;
use std::path::PathBuf;

use serde_json::Value;
use team_model::error::{ConfigReason, Error, FileAction, PlatformReason, Reason};
use team_model::models::{self, CATEGORIES, FILE, Mode, Models, RESUMES, TEMPLATES, paths};
use team_model::registry::python_json;
use team_platform::Platform;

use crate::Out;

const USAGE: &str = "usage: team models --check [--file <path>] | resolve (--category <c> | --role <r> [--template <t>] [--load-check]) [--project <p>] [--path <p>] [--file <path>] | list [--json] [--project <p>] [--path <p>] [--file <path>] | templates";

pub const HELP: &str = r#"Forms:
team models --check [--file <path>]
                    check the file and name every problem; exit 0 and no output for a good file, else exit 1 with one line per problem on stderr, "models.toml: <key or line>: <problem>"; a missing file is exit 1, "team models: no models.toml in <team home>"
team models resolve (--category <c> | --role <r> [--template <t>] [--load-check]) [--project <p>] [--path <p>] [--file <path>]
                    one JSON object: category; present, whether the file exists; and for each axis its value and the key of the line that chose it, model and model_line, effort and effort_line, subagent_model and subagent_line, subagent_effort and subagent_effort_line, each null when no line names it; a missing file gives present false and every axis null (exit 0), an invalid one exit 1 with --check's lines, and an unknown category, role, template, project form or path exit 2
team models list [--json] [--project <p>] [--path <p>] [--file <path>]
                    every category in the table's order, resolved for the project and path given (none by default): a table of its model and effort and the line each came from, with its subagent fields where a line sets them; --json the array of resolve's objects
team models templates
                    each brief template of templates/briefs/ the table maps, with its category, "<template> <category>" one per line

The file is TOML: top-level keys only, each a quoted string naming a line, each value an inline table, one line per choice (sops/models.md):
  "default" = { model = "opus", effort = "high" }
  "reviewer.rereview" = { model = "sonnet" }
  "builder path=small" = { model = "sonnet", effort = "high" }
  "planner" = { subagent_model = "haiku" }
A key is a category, then optionally " project=<registry name>" and " path=<path>", in that
order, single spaces between; a path is a row of bin/lib/lifecycle.json's paths, as
team-open's header lists them. A bare dotted key (reviewer.rereview = ...) is TOML's nested table,
refused: quote the key.
A value's fields, each optional, at least one:
  model, subagent_model     an alias opus, sonnet, haiku or fable, or a name claude-<lowercase
                            letters, digits, dots and dashes>, either optionally followed by
                            [1m]; or default, meaning pass nothing, so the settings' word stands
  effort, subagent_effort   low, medium, high, xhigh or max, or default, as above
A session launches with --model and --effort from model and effort, and with subagent_model and
subagent_effort as CLAUDE_CODE_SUBAGENT_MODEL and CLAUDE_CODE_SUBAGENT_EFFORT in its settings'
env.

The categories, each falling back through its parent (the part before its last dot) to default:
  coordinator                  claude-coordinator
    coordinator.compaction-drill   tests/compaction-drill's session
  assistant                    claude-assistant
    assistant.load-check       claude-assistant --load-check
  planner                      memory-review, and a brief of no template
    planner.feature            planner-feature
    planner.research           planner-research
    planner.interview          planner-interview
    planner.walk               planner-walk
    planner.retro              retro
    planner.architecture       architecture
    planner.queue-audit        queue-audit
    planner.load-check         a planner of T0, the load check
  builder                      a builder whose brief has no template
    builder.ticket             builder-ticket
    builder.deliver            builder-deliver
    builder.fix                builder-fix
    builder.round              builder-round
    builder.merge-base         builder-merge-base
    builder.load-check         a builder of T0
  reviewer                     a reviewer whose brief has no template
    reviewer.review            reviewer
    reviewer.rereview          rereview
    reviewer.verify            verify
    reviewer.load-check        a reviewer of T0
  ops                          ops, and a brief of no template
    ops.load-check             ops of T0
  topic                        topic, a topic session (team-topic), and a brief of no template
    topic.load-check           a topic session of T0
  consultant                   the consultant subagent definition, filled in by team-config apply;
                               no launch, so no project or path, and no --role takes it
  classifier                   the classifier subagent definition, the same way
The templates resume and resume-crash take the category of the brief they resume, which
team-worker reads, so resolve refuses them; --role alone gives the role's own category, and
--load-check <role>.load-check, whatever template of that role is given. The coordinator, the
assistant, the consultant, the classifier and the load-check categories launch with no project
and no path, so a line naming either for them is refused, since it would never match.

Precedence: each axis (model, effort, subagent model, subagent effort) is resolved on its own,
to the most specific matching line that names it. A line matches a launch when its category is
the launch's or an ancestor of it (default included) and each qualifier it has equals the
launch's project or path; a launch with no project or path matches only lines without that
qualifier. Specificity is compared in order: the category's depth (default is 0), then having
project=, then having path=, so no two lines tie.

The file is $TEAM_HOME/models.toml, or the file --file names; a project= is checked against
team project --list of the team home's registry, which resolve and list read too.
A syntax error is named with its line and column and the parser's own words: "models.toml: line <n>, column <m>: not valid TOML: <the parser's words>".
An unknown field is refused by --check alone; resolve and list read past it.
Exit 0 done, 1 refused or a check failed, 2 a malformed command line."#;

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

struct Given(Vec<(String, Option<String>)>);

impl Given {
    fn has(&self, option: &str) -> bool {
        self.0.iter().any(|(name, _)| name == option)
    }

    fn value(&self, option: &str) -> Option<&str> {
        self.0
            .iter()
            .find(|(name, _)| name == option)
            .and_then(|(_, value)| value.as_deref())
    }
}

fn options(args: &[String], allowed: &[(&str, bool)]) -> Result<Given, String> {
    let mut known = vec![("--file", true), ("--project", true), ("--path", true)];
    known.extend_from_slice(allowed);
    let mut given = Given(Vec::new());
    let mut args = args.iter();
    while let Some(option) = args.next() {
        let option = option.as_str();
        let Some((_, takes)) = known.iter().find(|(name, _)| *name == option) else {
            return Err(format!("unknown option '{option}'"));
        };
        if given.has(option) {
            return Err(format!("{option} given twice"));
        }
        if *takes {
            match args.next() {
                Some(value) if !value.is_empty() => {
                    given.0.push((option.to_owned(), Some(value.clone())));
                }
                _ => return Err(format!("{option} needs a value")),
            }
        } else {
            given.0.push((option.to_owned(), None));
        }
    }
    if let Some(project) = given.value("--project")
        && !models::is_project_name(project)
    {
        return Err(format!("--project '{project}' is not a registry name"));
    }
    if let Some(path) = given.value("--path")
        && !paths().contains(&path)
    {
        return Err(format!(
            "--path '{path}' is not one of {}",
            paths().join(", ")
        ));
    }
    Ok(given)
}

fn launch_category(given: &Given) -> Result<String, String> {
    if given.has("--category") == given.has("--role") {
        return Err("give --category or --role, not both".to_owned());
    }
    if let Some(category) = given.value("--category") {
        if given.has("--template") || given.has("--load-check") {
            return Err("--template and --load-check go with --role, not --category".to_owned());
        }
        if !models::is_category(category) {
            return Err(format!(
                "unknown category '{category}'; known: {}",
                CATEGORIES.join(", ")
            ));
        }
        return Ok(category.to_owned());
    }
    let role = given.value("--role").unwrap_or_default();
    if !models::roles().any(|known| known == role) {
        return Err(format!(
            "unknown role '{role}'; one of {}",
            models::roles().collect::<Vec<_>>().join(", ")
        ));
    }
    let mut category = role.to_owned();
    let template = given.value("--template");
    if let Some(template) = template
        && RESUMES.contains(&template)
    {
        return Err(format!(
            "the template {template} takes the category of the brief it resumes: give that brief's template"
        ));
    }
    if let Some(template) = template {
        let Some(mapped) = models::template_category(template) else {
            return Err(format!(
                "unknown template '{template}'; known: {}",
                TEMPLATES
                    .iter()
                    .map(|(name, _)| *name)
                    .collect::<Vec<_>>()
                    .join(", ")
            ));
        };
        let root = mapped.split('.').next().unwrap_or_default();
        if root != role {
            return Err(format!(
                "the template {template} is a {root}'s, not a {role}'s"
            ));
        }
        category = mapped.to_owned();
    }
    if given.has("--load-check") {
        category = format!("{role}.load-check");
        if !models::is_category(&category) {
            return Err(format!("the role {role} has no load-check category"));
        }
    }
    Ok(category)
}

enum Command {
    Check(Given),
    Resolve(Given, String),
    List(Given),
    Templates,
}

fn command(words: &[String]) -> Result<Command, String> {
    let Some((command, rest)) = words.split_first() else {
        return Err("no command".to_owned());
    };
    match command.as_str() {
        "--check" => {
            let given = options(rest, &[])?;
            if given.has("--project") || given.has("--path") {
                return Err("--check takes only --file".to_owned());
            }
            Ok(Command::Check(given))
        }
        "resolve" => {
            let given = options(
                rest,
                &[
                    ("--category", true),
                    ("--role", true),
                    ("--template", true),
                    ("--load-check", false),
                ],
            )?;
            let category = launch_category(&given)?;
            Ok(Command::Resolve(given, category))
        }
        "list" => Ok(Command::List(options(rest, &[("--json", false)])?)),
        "templates" if rest.is_empty() => Ok(Command::Templates),
        "templates" => Err("templates takes no options".to_owned()),
        other => Err(format!("unknown command '{other}'")),
    }
}

fn is_the_files(error: &Error) -> bool {
    matches!(
        error.reason,
        Reason::Config(ConfigReason::ModelsNotToml { .. } | ConfigReason::ModelsProblems(_))
    )
}

fn refuse(error: &Error, out: &mut Out<'_>) -> u8 {
    let bare = is_the_files(error);
    for line in error.to_string().lines() {
        let _ignored = if bare {
            writeln!(out.stderr, "{line}")
        } else {
            writeln!(out.stderr, "team models: {line}")
        };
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
    let command = match command(&words) {
        Ok(command) => command,
        Err(message) => {
            let _ignored = writeln!(out.stderr, "team models: {message}\n{USAGE}");
            return 2;
        }
    };
    match read(settings, platform, &command, out) {
        Ok(code) => code,
        Err(error) => refuse(&error, out),
    }
}

fn strerror(cause: &str) -> String {
    cause
        .rsplit_once(" (os error ")
        .map_or(cause, |(words, _)| words)
        .to_owned()
}

fn load(
    platform: &dyn Platform,
    file: Option<&str>,
) -> Result<(PathBuf, Option<PathBuf>, Option<String>), Error> {
    let (path, home) = match file {
        Some(file) => (PathBuf::from(file), None),
        None => {
            let home = platform.team_home()?;
            (home.join(FILE), Some(home))
        }
    };
    let problem = |cause: String| {
        Error::from(ConfigReason::ModelsProblems(vec![format!(
            "cannot be read: {cause}"
        )]))
    };
    let bytes = match platform.read(&path) {
        Ok(Some(bytes)) => bytes,
        Ok(None) => return Ok((path, home, None)),
        Err(error) => {
            let cause = if let Reason::Platform(PlatformReason::PathUnavailable { cause, .. }) =
                &error.reason
            {
                cause.clone()
            } else {
                error.to_string()
            };
            return Err(problem(strerror(&cause)));
        }
    };
    let text = String::from_utf8(bytes).map_err(|_| problem("it is not UTF-8".to_owned()))?;
    Ok((path, home, Some(text)))
}

fn registry_names(platform: &dyn Platform) -> Result<Vec<String>, String> {
    let read = platform
        .team_home()
        .and_then(|home| team_platform::config::registry(platform, &home));
    match read {
        Ok(registry) => Ok(registry.names().into_iter().map(str::to_owned).collect()),
        Err(error) => {
            let text = error.to_string();
            let last = text.lines().last().unwrap_or_default();
            Err(format!("team project --list failed: team project: {last}"))
        }
    }
}

fn parse(platform: &dyn Platform, text: &str, mode: Mode) -> Result<Models, Error> {
    Models::parse(text, mode, &mut || registry_names(platform)).map_err(Error::from)
}

fn read(
    settings: &Settings,
    platform: impl FnOnce() -> Result<Box<dyn Platform>, Error>,
    command: &Command,
    out: &mut Out<'_>,
) -> Result<u8, Error> {
    let said = match command {
        Command::Templates => TEMPLATES
            .iter()
            .map(|(template, category)| format!("{template} {category}\n"))
            .collect::<String>(),
        Command::Check(given) => {
            let platform = start(settings, platform)?;
            let (path, home, text) = load(platform.as_ref(), given.value("--file"))?;
            let Some(text) = text else {
                return Err(Error::from(ConfigReason::ModelsMissing { path, home }));
            };
            parse(platform.as_ref(), &text, Mode::Check)?;
            String::new()
        }
        Command::Resolve(given, category) => {
            let platform = start(settings, platform)?;
            let (_, _, text) = load(platform.as_ref(), given.value("--file"))?;
            let models = match text {
                Some(text) => parse(platform.as_ref(), &text, Mode::Read)?,
                None => Models::absent(),
            };
            let resolved =
                models.resolve(category, given.value("--project"), given.value("--path"));
            format!("{}\n", python_json(&resolved.json(), false))
        }
        Command::List(given) => {
            let platform = start(settings, platform)?;
            let (path, _, text) = load(platform.as_ref(), given.value("--file"))?;
            let models = match &text {
                Some(text) => parse(platform.as_ref(), text, Mode::Read)?,
                None => Models::absent(),
            };
            let rows = models.list(given.value("--project"), given.value("--path"));
            if text.is_none() {
                let _ignored = writeln!(
                    out.stderr,
                    "team models: no {FILE} at {}: every category on the user settings' model and effort",
                    path.display()
                );
            }
            if given.has("--json") {
                let array = Value::Array(rows.iter().map(models::Resolved::json).collect());
                format!("{}\n", python_json(&array, false))
            } else {
                format!("{}\n", models::table(&rows))
            }
        }
    };
    out.stdout.write_all(said.as_bytes()).map_err(|error| {
        Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Append,
            path: PathBuf::from("/dev/stdout"),
            cause: error.to_string(),
        })
    })?;
    Ok(0)
}

fn start(
    settings: &Settings,
    platform: impl FnOnce() -> Result<Box<dyn Platform>, Error>,
) -> Result<Box<dyn Platform>, Error> {
    settings
        .home
        .as_ref()
        .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
    platform()
}
