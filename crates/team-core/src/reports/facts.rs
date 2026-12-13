use std::cell::OnceCell;

use serde_json::Value;
use team_model::canonical::RepoMoves;
use team_model::error::{ConfigReason, Error};
use team_model::ids::TaskId;
use team_model::registry::{CodeCheckout, OWN, Registry};
use team_model::report::ReviewWord;
use team_platform::config::{registry, same_path};
use team_vcs::types::Capabilities;

use super::Context;
use crate::ledger::{ledger_path, task_events};

const GITHUB: &str = "https://github.com/";

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Registered {
    pub apps: Vec<String>,
    pub pr_project: String,
}

pub fn registered(
    context: &Context<'_>,
    task: &TaskId,
    word: ReviewWord,
    target: &str,
) -> Result<Registered, Error> {
    let moves = RepoMoves::embedded();
    let events: Vec<Value> =
        task_events(context.platform, &ledger_path(context.home), task.as_str())?
            .iter()
            .map(|event| moves.canonical_event(event))
            .collect();
    let reader = Reader {
        context,
        moves,
        registry: OnceCell::new(),
        capabilities: OnceCell::new(),
        checkout: OnceCell::new(),
    };
    let target = target.strip_suffix('/').unwrap_or(target);
    let pr_project = match (word, pull_repo(target, true)) {
        (ReviewWord::Pass, Some(repo)) => reader.named_by(&events, target, &repo)?,
        (ReviewWord::Pass | ReviewWord::Findings, _) => String::new(),
    };
    let mut apps: Vec<String> = Vec::new();
    let mut seen: Vec<String> = Vec::new();
    for reviewed in reviewed_in(&events, &pr_project) {
        let project = match reviewed {
            Reviewed::Project(project) => project,
            Reviewed::Repo(repo) => reader.first_with_repo(&repo)?,
        };
        if project.is_empty() || seen.contains(&project) {
            continue;
        }
        seen.push(project.clone());
        if reader.posts(&project)? {
            apps.push(project);
        }
    }
    Ok(Registered { apps, pr_project })
}

enum Reviewed {
    Project(String),
    Repo(String),
}

fn reviewed_in(events: &[Value], pr_project: &str) -> Vec<Reviewed> {
    let prs = events
        .iter()
        .filter(|event| event["event"] == "pr")
        .filter_map(|event| match event.get("project") {
            Some(Value::String(project)) => Some(Reviewed::Project(project.clone())),
            Some(Value::Null | Value::Bool(false)) | None => event
                .get("url")
                .and_then(Value::as_str)
                .and_then(|url| pull_repo(url, false))
                .map(Reviewed::Repo),
            Some(_) => None,
        });
    let reviewers = events
        .iter()
        .filter(|event| event["event"] == "launch" && event["role"] == "reviewer")
        .filter_map(|event| event.get("project").and_then(Value::as_str))
        .map(|project| Reviewed::Project(project.to_owned()));
    prs.chain(reviewers)
        .chain([Reviewed::Project(pr_project.to_owned())])
        .collect()
}

fn pull_repo(url: &str, whole: bool) -> Option<String> {
    let rest = url.strip_prefix(GITHUB)?;
    let mut parts = rest.splitn(4, '/');
    let (owner, name, pull, tail) = (parts.next()?, parts.next()?, parts.next()?, parts.next()?);
    let tail_ok = if whole {
        !tail.is_empty() && tail.chars().all(|one| one.is_ascii_digit())
    } else {
        true
    };
    (!owner.is_empty() && !name.is_empty() && pull == "pull" && tail_ok)
        .then(|| format!("{owner}/{name}"))
}

struct Reader<'a> {
    context: &'a Context<'a>,
    moves: &'static RepoMoves,
    registry: OnceCell<Result<Registry, Error>>,
    capabilities: OnceCell<Result<Capabilities, Error>>,
    checkout: OnceCell<Result<CodeCheckout, Error>>,
}

impl Reader<'_> {
    fn registry(&self) -> Result<&Registry, Error> {
        self.registry
            .get_or_init(|| registry(self.context.platform, self.context.home))
            .as_ref()
            .map_err(Error::clone)
    }

    fn capabilities(&self) -> Result<&Capabilities, Error> {
        self.capabilities
            .get_or_init(|| self.context.vcs.capabilities())
            .as_ref()
            .map_err(Error::clone)
    }

    fn checkout(&self) -> Result<&CodeCheckout, Error> {
        self.checkout
            .get_or_init(|| {
                let code = self.context.code;
                Ok(CodeCheckout {
                    dir: code.to_string_lossy().into_owned(),
                    main_worktree: self
                        .context
                        .vcs
                        .main_worktree(code)?
                        .map(|main| main.to_string_lossy().into_owned()),
                    origin: self.context.vcs.origin(code)?,
                })
            })
            .as_ref()
            .map_err(Error::clone)
    }

    fn first_with_repo(&self, repo: &str) -> Result<String, Error> {
        let platform = self.context.platform;
        let same = |held: &str, wanted: &str| same_path(platform, held, wanted);
        let found = self
            .registry()?
            .find(self.context.home, "repo", repo, self.moves, &same)
            .map_err(|key| Error::from(ConfigReason::NoProjectHasKey(key)))?;
        Ok(found
            .first()
            .map(|name| (*name).to_owned())
            .unwrap_or_default())
    }

    fn named_by(&self, events: &[Value], url: &str, repo: &str) -> Result<String, Error> {
        let named = events
            .iter()
            .filter(|event| event["event"] == "pr")
            .filter(|event| {
                event["url"]
                    .as_str()
                    .is_some_and(|held| held.strip_suffix('/').unwrap_or(held) == url)
            })
            .filter_map(|event| event["project"].as_str())
            .next_back();
        match named {
            Some(project) if !project.is_empty() => Ok(project.to_owned()),
            Some(_) | None => self.first_with_repo(repo),
        }
    }

    fn posts(&self, project: &str) -> Result<bool, Error> {
        let capabilities = self.capabilities()?;
        if project == OWN {
            return Ok(capabilities.reviewer_app.is_some());
        }
        let registry = self.registry()?;
        let Some(held) = registry.get(project) else {
            return Err(Error::from(ConfigReason::ProjectUnknown {
                name: project.to_owned(),
                known: registry.names().into_iter().map(str::to_owned).collect(),
            }));
        };
        if capabilities.reviewer_app.is_none() {
            return Ok(false);
        }
        let platform = self.context.platform;
        let same = |held: &str, wanted: &str| same_path(platform, held, wanted);
        if registry.own(
            project,
            self.context.home,
            self.checkout()?,
            self.moves,
            &same,
        ) {
            return Ok(true);
        }
        let repo = self.moves.canonical_repo(&held.repo).to_lowercase();
        Ok(capabilities
            .reviewer_app_repos
            .iter()
            .any(|listed| self.moves.canonical_repo(listed).to_lowercase() == repo))
    }
}
