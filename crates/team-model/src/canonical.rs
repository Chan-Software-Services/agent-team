use std::collections::HashMap;
use std::sync::LazyLock;

use regex::{Regex, RegexBuilder};
use serde::Deserialize;
use serde_json::Value;

pub const REPO_MOVES_JSON: &str = include_str!("../../../bin/lib/repo-moves.json");

const GITHUB: &str = "https://github.com/";

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct RepoMove {
    pub from: String,
    pub to: String,
    pub on: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Deserialize)]
pub struct RepoMoves {
    pub moves: Vec<RepoMove>,
}

static EMBEDDED: LazyLock<RepoMoves> =
    LazyLock::new(|| RepoMoves::parse(REPO_MOVES_JSON).unwrap_or_default());

static GITHUB_URL: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"\Ahttps://github\.com/(?<repo>[A-Za-z0-9-]+/[A-Za-z0-9._-]+?)(?<rest>(\.git)?([/?#].*)?)\z",
    )
    .ok()
});

impl RepoMoves {
    pub fn parse(text: &str) -> Result<RepoMoves, serde_json::Error> {
        serde_json::from_str(text)
    }

    #[must_use]
    pub fn embedded() -> &'static RepoMoves {
        &EMBEDDED
    }

    #[must_use]
    pub fn canonical_repo(&self, repo: &str) -> String {
        let to: HashMap<String, &str> = self
            .moves
            .iter()
            .map(|one| (one.from.to_ascii_lowercase(), one.to.as_str()))
            .collect();
        let mut current = repo.to_owned();
        for _ in &self.moves {
            if let Some(next) = to.get(&current.to_ascii_lowercase()) {
                (*next).clone_into(&mut current);
            }
        }
        current
    }

    #[must_use]
    pub fn canonical_url(&self, url: &str) -> String {
        if !url.starts_with(GITHUB) {
            return url.to_owned();
        }
        let Some(pattern) = GITHUB_URL.as_ref() else {
            return url.to_owned();
        };
        let Some(found) = pattern.captures(url) else {
            return url.to_owned();
        };
        let repo = found.name("repo").map_or("", |part| part.as_str());
        let rest = found.name("rest").map_or("", |part| part.as_str());
        format!("{GITHUB}{}{rest}", self.canonical_repo(repo))
    }

    #[must_use]
    pub fn canonical_text(&self, text: &str) -> String {
        let mut current = text.to_owned();
        for one in &self.moves {
            let to = self.canonical_repo(&one.to);
            let Ok(pattern) = RegexBuilder::new(&format!(
                r"https://github\.com/{}",
                regex::escape(&one.from)
            ))
            .case_insensitive(true)
            .build() else {
                continue;
            };
            let mut rewritten = String::with_capacity(current.len());
            let mut copied = 0;
            for found in pattern.find_iter(&current) {
                if !ends_a_repo(&current[found.end()..]) {
                    continue;
                }
                rewritten.push_str(&current[copied..found.start()]);
                rewritten.push_str(GITHUB);
                rewritten.push_str(&to);
                copied = found.end();
            }
            rewritten.push_str(&current[copied..]);
            current = rewritten;
        }
        current
    }

    #[must_use]
    pub fn canonical_event(&self, event: &Value) -> Value {
        let mut event = event.clone();
        if let Value::Object(fields) = &mut event
            && let Some(Value::String(url)) = fields.get_mut("url")
        {
            *url = self.canonical_url(url);
        }
        event
    }
}

fn repo_char(character: char) -> bool {
    character.is_ascii_alphanumeric() || matches!(character, '_' | '.' | '-')
}

fn ends_a_repo(after: &str) -> bool {
    let mut characters = after.chars();
    let Some(first) = characters.next() else {
        return true;
    };
    if first == '.' {
        let rest = characters.as_str();
        if rest
            .get(..3)
            .is_some_and(|git| git.eq_ignore_ascii_case("git"))
            && !rest[3..].chars().next().is_some_and(repo_char)
        {
            return true;
        }
        return !rest
            .chars()
            .next()
            .is_some_and(|next| repo_char(next) && next != '.');
    }
    !repo_char(first)
}

#[must_use]
pub fn canonical_repo(repo: &str) -> String {
    RepoMoves::embedded().canonical_repo(repo)
}

#[must_use]
pub fn canonical_url(url: &str) -> String {
    RepoMoves::embedded().canonical_url(url)
}

#[must_use]
pub fn canonical_text(text: &str) -> String {
    RepoMoves::embedded().canonical_text(text)
}

#[must_use]
pub fn canonical_event(event: &Value) -> Value {
    RepoMoves::embedded().canonical_event(event)
}
