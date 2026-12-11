use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_fetch::failure::Failure;
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Kind, Link, Place};
use team_fetch::record::Fetched;
use team_fetch::text::{Line, Text};

use crate::capability::Capabilities;
use crate::curl;
use crate::hosts::Reach;
use crate::page::MOST_PAGE_BYTES;
use crate::stage::{Runner, Runs};

const LIMIT: Duration = Duration::from_secs(60);
const NAME: &str = "api.github.com";
const NONE: &str = "none";
const AS_JSON: &str = "Accept: application/vnd.github+json";
const AS_WRITTEN: &str = "Accept: application/vnd.github.raw+json";

pub struct Repository<'a> {
    runner: &'a dyn Runner,
    capabilities: Capabilities<'a>,
    work: PathBuf,
}

impl<'a> Repository<'a> {
    #[must_use]
    pub fn new(runner: &'a dyn Runner, capabilities: Capabilities<'a>, work: &Path) -> Self {
        Self {
            runner,
            capabilities,
            work: work.to_path_buf(),
        }
    }
}

impl Fetcher for Repository<'_> {
    fn kind(&self) -> Kind {
        Kind::Repository
    }

    fn capability(&self) -> Capability {
        self.capabilities.of(Kind::Repository)
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        let Place::Repository { owner, name } = link.place() else {
            return Err(Failure::KindNotRead(link.kind()));
        };
        self.runner.ready()?;
        self.capabilities.suffice_for(Kind::Repository)?;
        let mut api = Api {
            runs: Runs::new(self.runner, &self.work),
            link,
            address: format!("https://{NAME}/repos/{owner}/{name}"),
        };
        let repository = api.json("")?;
        let readme = if_there(api.ask("/readme", AS_WRITTEN))?;
        let languages = api.json("/languages")?;
        let release = if_there(api.json("/releases/latest"))?;
        let contents = if_there(api.json("/contents"))?;
        let full_name = word(&repository, "full_name").ok_or(Failure::NothingReadable)?;
        let facts = [
            ("Description", word(&repository, "description")),
            ("Stars", stars(&repository)),
            ("Licence", licence(&repository)),
            ("Topics", topics(&repository)),
            ("Languages, most code first", by_size(&languages)),
            ("Last push", last_push(&repository)),
            ("Latest release", release.as_ref().and_then(released)),
            ("Top-level files", contents.as_ref().and_then(files)),
        ];
        let facts = facts.map(|(name, fact)| {
            let fact = fact.unwrap_or_else(|| NONE.to_owned());
            format!("{name}: {fact}")
        });
        let readme = String::from_utf8_lossy(readme.as_deref().unwrap_or_default());
        let readme = if readme.trim().is_empty() {
            format!(" {NONE}")
        } else {
            format!("\n\n{readme}")
        };
        let text = format!("{full_name}\n\n{}\n\nREADME:{readme}", facts.join("\n"));
        Ok(Fetched {
            link: link.clone(),
            kind: Kind::Repository,
            title: Line::read(&full_name),
            author: repository
                .pointer("/owner/login")
                .and_then(Value::as_str)
                .and_then(Line::read),
            published: None,
            text: Text::read(&text).ok_or(Failure::NothingReadable)?,
            source: NAME,
            missing: Vec::new(),
            hosts: api.runs.hosts,
            tools: BTreeMap::new(),
        })
    }
}

struct Api<'a> {
    runs: Runs<'a>,
    link: &'a Link,
    address: String,
}

impl Api<'_> {
    fn json(&mut self, part: &str) -> Result<Value, Failure> {
        let body = self.ask(part, AS_JSON)?;
        serde_json::from_slice(&body).map_err(|_| Failure::NoUsableAnswer {
            host: self.link.host().clone(),
            tool: curl::NAME,
            code: 0,
        })
    }

    fn ask(&mut self, part: &str, accept: &str) -> Result<Vec<u8>, Failure> {
        let address = format!("{}{part}", self.address);
        let stage = curl::stage(
            Reach::of(Kind::Repository),
            LIMIT,
            curl::user_agent(self.link),
            [
                "--location",
                "--max-redirs",
                "5",
                "--proto",
                "=https",
                "--max-filesize",
                MOST_PAGE_BYTES,
                "--fail-with-body",
                "--header",
                accept,
                "--write-out",
                "\n%{http_code} %header{x-ratelimit-remaining}",
                "--",
                &address,
            ],
        );
        let ran = self.runs.run(&stage)?;
        let end = ran.output.iter().rposition(|byte| *byte == b'\n');
        let (body, told) = ran.output.split_at(end.unwrap_or_default());
        let told = String::from_utf8_lossy(told);
        let (status, left) = told.trim_start().split_once(' ').unwrap_or_default();
        let status = status.parse().ok();
        let host = self.link.host();
        if status == Some(403) && left == "0" {
            return Err(Failure::RateLimit { host: host.clone() });
        }
        if let Some(refusal) = status.and_then(|status| curl::refusal(status, host)) {
            return Err(refusal);
        }
        ran.ended_well(&stage, host, curl::NAME)?;
        Ok(body.to_vec())
    }
}

fn if_there<T>(answer: Result<T, Failure>) -> Result<Option<T>, Failure> {
    match answer {
        Err(Failure::NothingThere { .. }) => Ok(None),
        answer => answer.map(Some),
    }
}

fn word(answer: &Value, name: &str) -> Option<String> {
    Some(answer.get(name)?.as_str()?.to_owned())
}

fn day(answer: &Value, name: &str) -> Option<String> {
    let time = word(answer, name)?;
    time.split('T').next().map(str::to_owned)
}

fn last_push(repository: &Value) -> Option<String> {
    let day = day(repository, "pushed_at")?;
    let is_archived = repository.get("archived").and_then(Value::as_bool) == Some(true);
    let archived = if is_archived {
        " (archived, so read-only)"
    } else {
        ""
    };
    Some(format!("{day}{archived}"))
}

fn stars(repository: &Value) -> Option<String> {
    let stars = repository.get("stargazers_count")?.as_u64()?;
    Some(stars.to_string())
}

fn licence(repository: &Value) -> Option<String> {
    word(repository.get("license")?, "name")
}

fn topics(repository: &Value) -> Option<String> {
    let topics = repository.get("topics")?.as_array()?;
    listed(topics.iter().filter_map(Value::as_str))
}

fn by_size(languages: &Value) -> Option<String> {
    let mut languages = languages.as_object()?.iter().collect::<Vec<_>>();
    languages.sort_by_key(|(_, bytes)| std::cmp::Reverse(bytes.as_u64()));
    listed(languages.into_iter().map(|(name, _)| name.as_str()))
}

fn released(release: &Value) -> Option<String> {
    let tag = word(release, "tag_name")?;
    let day = day(release, "published_at")?;
    Some(format!("{tag} on {day}"))
}

fn files(contents: &Value) -> Option<String> {
    let files = contents.as_array()?.iter().filter_map(|file| {
        let name = word(file, "name")?;
        let is_directory = word(file, "type").as_deref() == Some("dir");
        Some(if is_directory {
            format!("{name}/")
        } else {
            name
        })
    });
    listed(files)
}

fn listed(names: impl Iterator<Item = impl AsRef<str>>) -> Option<String> {
    let names = names.filter_map(|name| Line::read(name.as_ref()));
    let names = names.map(|name| name.to_string()).collect::<Vec<_>>();
    (!names.is_empty()).then(|| names.join(", "))
}
