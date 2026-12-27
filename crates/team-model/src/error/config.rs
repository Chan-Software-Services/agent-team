use std::path::PathBuf;

reasons! {
    ConfigReason {
        RegistryMissing(PathBuf) as (path) => "registry_missing", Refused, |formatter| {
            write!(formatter, "no registry at {}", path.display())
        };
        RegistryUnreadable { path: PathBuf, cause: String }
            as { path, cause }
            => "registry_unreadable", Refused, |formatter| {
            write!(formatter, "cannot read the registry {}: {cause}", path.display())
        };
        RepoMovesUnreadable { path: PathBuf, cause: String }
            as { path, cause }
            => "repo_moves_unreadable", Refused, |formatter| {
            write!(formatter, "cannot read the repository moves {}: {cause}", path.display())
        };
        RegistryNotToml { path: PathBuf, line: usize, column: usize, why: String }
            as { path, line, column, why }
            => "registry_not_toml", Refused, |formatter| {
            write!(
                formatter,
                "{}: not valid TOML at line {line}, column {column}: {why}",
                path.display()
            )
        };
        RegistryProblems { path: PathBuf, problems: Vec<String> }
            as { path, problems }
            => "registry_problems", Refused, |formatter| {
            for problem in problems {
                writeln!(formatter, "{}: {problem}", path.display())?;
            }
            write!(
                formatter,
                "{}: {} problem{}",
                path.display(),
                problems.len(),
                if problems.len() > 1 { "s" } else { "" }
            )
        };
        ProjectUnknown { name: String, known: Vec<String> }
            as { name, known }
            => "project_unknown", Refused, |formatter| {
            write!(formatter, "unknown project '{name}'; known: {}", known.join(", "))
        };
        ProjectKeyMissing { name: String, key: String, at: String, has: Option<Vec<String>> }
            as { name, key, at, has }
            => "project_key_missing", Refused, |formatter| {
            match has {
                Some(has) => write!(
                    formatter,
                    "{name} has no key '{key}'; {at} has: {}",
                    has.join(", ")
                ),
                None => write!(formatter, "{name} has no key '{key}'; {at} is not a table"),
            }
        };
        NoProjectHasKey(String) as (key) => "no_project_has_key", Refused, |formatter| {
            write!(formatter, "no project has a key '{key}'")
        };
        ModelsMissing { path: PathBuf, home: Option<PathBuf> }
            as { path, home }
            => "models_missing", Refused, |formatter| {
            match home {
                Some(home) => write!(formatter, "no models.toml in {}", home.display()),
                None => write!(formatter, "no file {}", path.display()),
            }
        };
        ModelsNotToml { line: usize, column: usize, why: String }
            as { line, column, why }
            => "models_not_toml", Refused, |formatter| {
            write!(
                formatter,
                "models.toml: line {line}, column {column}: not valid TOML: {why}"
            )
        };
        ModelsProblems(Vec<String>) as (problems) => "models_problems", Refused, |formatter| {
            for (index, problem) in problems.iter().enumerate() {
                if index > 0 {
                    writeln!(formatter)?;
                }
                write!(formatter, "models.toml: {problem}")?;
            }
            Ok(())
        };
    }
}
