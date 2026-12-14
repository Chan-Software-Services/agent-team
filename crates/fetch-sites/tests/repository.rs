#![cfg(test)]

mod common;

use std::path::Path;

use common::{Machine, arguments, missing, value_of};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::hosts::Reach;
use fetch_sites::repository::Repository;
use fetch_sites::stage::{Ending, Stage};
use serde_json::{Value, json};
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link};
use team_fetch::record::Fetched;

const LINK: &str = "https://github.com/some-owner/paper-boat";
const README: &str = "# Paper boat\n\nFold the sheet in half, then fold it again.\n";
const WHOLE: &str = "some-owner/paper-boat

Description: Folds a paper boat from one sheet
Stars: 2145
Licence: MIT License
Topics: origami, paper
Languages, most code first: Rust, Shell, Dockerfile
Last push: 2026-12-10
Latest release: v1.4.0 on 2026-12-01
Top-level files: .github/, Cargo.toml, README.md, src/

README:

# Paper boat

Fold the sheet in half, then fold it again.";

struct Visit {
    machine: Machine,
}

impl Visit {
    fn new(answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self::on(Machine::whole(), answers)
    }

    fn on(machine: Machine, answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self {
            machine: Machine {
                runner: FakeRunner::new(answers),
                ..machine
            },
        }
    }

    fn fetch(&self, link: &str) -> Result<Fetched, Failure> {
        Fetcher::fetch(self, &Link::parse(link)?)
    }

    fn adapter<'a>(&'a self, work: &'a Path) -> Repository<'a> {
        Repository::new(&self.machine.runner, self.machine.capabilities(), work)
    }

    fn stages(&self) -> Vec<Stage> {
        self.machine.runner.stages()
    }
}

impl Fetcher for Visit {
    fn kind(&self) -> Kind {
        self.adapter(Path::new("")).kind()
    }

    fn capability(&self) -> Capability {
        self.adapter(Path::new("")).capability()
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        let work = tempfile::tempdir().unwrap();
        self.adapter(work.path()).fetch(link)
    }
}

fn host() -> Host {
    Link::parse(LINK).unwrap().host().clone()
}

fn unusable(code: i32) -> Failure {
    Failure::NoUsableAnswer {
        host: host(),
        tool: "curl",
        code,
    }
}

fn answering(status: &str, body: impl AsRef<str>) -> Recorded {
    let body = body.as_ref();
    Recorded::printing(format!("{body}\n{status}")).reaching("api.github.com")
}

fn told(body: impl AsRef<str>) -> Recorded {
    answering("200 59", body)
}

fn repository() -> Value {
    serde_json::from_str(include_str!("fixtures/repository/repository.json")).unwrap()
}

fn languages() -> Value {
    json!({"Dockerfile": 287, "Rust": 10_171, "Shell": 2_875})
}

fn release() -> Recorded {
    told(include_str!("fixtures/repository/release.json"))
}

fn contents() -> Recorded {
    told(include_str!("fixtures/repository/contents.json"))
}

fn whole() -> [Recorded; 5] {
    [
        told(repository().to_string()),
        told(README),
        told(languages().to_string()),
        release(),
        contents(),
    ]
}

#[test]
fn a_repository_gives_what_it_is_how_active_it_is_and_its_readme() {
    for link in [
        LINK,
        "https://github.com/some-owner/paper-boat/tree/main/src",
    ] {
        let visit = Visit::new(whole());
        let fetched = visit.fetch(link).unwrap();
        assert_eq!(fetched.text.as_str(), WHOLE, "{link}");
        assert_eq!(fetched.kind, Kind::Repository);
        assert_eq!(fetched.title.unwrap().to_string(), "some-owner/paper-boat");
        assert_eq!(fetched.author.unwrap().to_string(), "some-owner");
        assert_eq!(fetched.published, None);
        assert_eq!(fetched.source, "api.github.com");
    }
}

#[test]
fn each_part_is_asked_of_githubs_api_by_the_fetchers_own_name() {
    let visit = Visit::new(whole());
    let fetched = visit.fetch(LINK).unwrap();
    let hosts = fetched.hosts.iter().map(Host::as_str).collect::<Vec<_>>();
    assert_eq!(hosts, ["api.github.com"]);
    assert!(fetched.tools.is_empty());
    assert!(missing(&fetched).is_empty());

    let stages = visit.stages();
    let asked = stages.iter().map(|stage| {
        let accept = value_of(stage, "--header");
        (accept, *arguments(stage).last().unwrap())
    });
    let json = "Accept: application/vnd.github+json";
    let raw = "Accept: application/vnd.github.raw+json";
    assert_eq!(
        asked.collect::<Vec<_>>(),
        [
            (json, "https://api.github.com/repos/some-owner/paper-boat"),
            (
                raw,
                "https://api.github.com/repos/some-owner/paper-boat/readme"
            ),
            (
                json,
                "https://api.github.com/repos/some-owner/paper-boat/languages"
            ),
            (
                json,
                "https://api.github.com/repos/some-owner/paper-boat/releases/latest"
            ),
            (
                json,
                "https://api.github.com/repos/some-owner/paper-boat/contents"
            ),
        ]
    );
    for stage in &stages {
        assert_eq!(stage.program, Path::new("/usr/bin/curl"));
        assert_eq!(stage.network, Some(Reach::Sites(&["api.github.com"])));
        assert_eq!(arguments(stage)[0], "-q");
        assert_eq!(value_of(stage, "--user-agent"), "link-fetcher/1");
        assert_eq!(value_of(stage, "--proto"), "=https");
        assert!(arguments(stage).contains(&"--fail-with-body"));
        assert!(arguments(stage).contains(&"--location"));
        assert_eq!(value_of(stage, "--max-redirs"), "5");
        assert_eq!(value_of(stage, "--max-filesize"), "20971520");
    }
}

#[test]
fn a_repository_says_what_it_does_not_have() {
    let not_found = || answering("404 58", r#"{"message": "Not Found"}"#).exiting(22);
    let mut bare = repository();
    bare["description"] = Value::Null;
    bare["license"] = Value::Null;
    bare["topics"] = json!([]);
    bare["stargazers_count"] = 0.into();
    let visit = Visit::new([
        told(bare.to_string()),
        not_found(),
        told("{}"),
        not_found(),
        not_found(),
    ]);
    let fetched = visit.fetch(LINK).unwrap();
    assert_eq!(
        fetched.text.as_str(),
        "some-owner/paper-boat

Description: none
Stars: 0
Licence: none
Topics: none
Languages, most code first: none
Last push: 2026-12-10
Latest release: none
Top-level files: none

README: none"
    );
    assert!(missing(&fetched).is_empty());
}

#[test]
fn a_readme_with_no_words_is_none() {
    let mut answers = whole();
    answers[1] = told(" \n\n");
    let text = Visit::new(answers).fetch(LINK).unwrap().text;
    assert!(text.as_str().ends_with("src/\n\nREADME: none"));
}

#[test]
fn an_answer_that_is_not_json_is_no_usable_answer() {
    for part in [0, 2, 3, 4] {
        let mut answers = whole();
        answers[part] = told("<p>Unicorn!</p>");
        let failure = Visit::new(answers).fetch(LINK).unwrap_err();
        assert_eq!(failure, unusable(0), "{part}");
    }
}

#[test]
fn an_archived_repository_says_so() {
    let mut archived = repository();
    archived["archived"] = true.into();
    let mut answers = whole();
    answers[0] = told(archived.to_string());
    let text = Visit::new(answers).fetch(LINK).unwrap().text;
    let push = "Last push: 2026-12-10 (archived, so read-only)\n";
    assert!(text.as_str().contains(push), "{}", text.as_str());
}

#[test]
fn githubs_refusal_of_any_part_ends_the_fetch_in_the_failures_own_words() {
    let limited = || Failure::RateLimit { host: host() };
    let refused = |status| answering(status, r#"{"message": "no"}"#).exiting(22);
    for (answer, failure) in [
        (refused("403 0"), limited()),
        (refused("429 0"), limited()),
        (refused("429 "), limited()),
        (refused("403 12"), unusable(22)),
        (refused("401 59"), Failure::LoginWall { host: host() }),
        (refused("500 59"), unusable(22)),
        (Recorded::printing("\n000 ").exiting(7), unusable(7)),
        (
            Recorded::printing("").ending(Ending::OverTime),
            Failure::TookTooLong {
                host: host(),
                seconds: 60,
            },
        ),
    ] {
        for part in 0..5 {
            let mut answers = whole();
            answers[part] = answer.clone();
            let visit = Visit::new(answers);
            assert_eq!(visit.fetch(LINK).unwrap_err(), failure, "{part}");
            assert_eq!(visit.stages().len(), part + 1);
        }
    }
    let limit = limited().to_string();
    let words = "github.com limits reads without a login for now: try again later";
    assert!(limit.contains(words), "{limit}");
}

#[test]
fn a_repository_that_is_gone_or_private_is_nothing_public() {
    for status in [404, 410] {
        let gone = answering(&format!("{status} 59"), r#"{"message": "Not Found"}"#).exiting(22);
        let visit = Visit::new([gone]);
        let failure = visit.fetch(LINK).unwrap_err();
        let host = host();
        assert_eq!(failure, Failure::NothingThere { host, status });
        assert_eq!(visit.stages().len(), 1);
    }
}

#[test]
fn a_link_of_another_kind_is_not_this_adapters() {
    let visit = Visit::new([]);
    let issue = "https://github.com/some-owner/paper-boat/issues/12";
    let failure = visit.fetch(issue).unwrap_err();
    assert_eq!(failure, Failure::KindNotRead(Kind::Web));
}

#[test]
fn a_machine_without_curl_names_it_before_anything_runs() {
    let visit = Visit::on(Machine::without(&["system/curl"]), []);
    let failure = visit.fetch(LINK).unwrap_err();
    let tool = Tool {
        name: "curl",
        installable: false,
    };
    let kind = Kind::Repository;
    assert_eq!(failure, Failure::MissingTool { kind, tool });
    assert!(visit.stages().is_empty());
}

struct Repositories;

impl Subject for Repositories {
    type Fetcher = Visit;

    fn link() -> Link {
        Link::parse(LINK).unwrap()
    }

    fn fetcher(scene: Scene) -> Visit {
        match scene {
            Scene::Readable | Scene::Looked | Scene::Changed => Visit::new(whole()),
            Scene::Empty => Visit::new(["{}", "", "{}", "{}", "[]"].map(told)),
            Scene::LoginWall => Visit::new([answering("401 59", "{}").exiting(22)]),
            Scene::PrivateAddress => Visit::new([told("{}").refusing("10.0.0.1")]),
            Scene::MissingTool => Visit::on(Machine::without(&["system/curl"]), []),
            Scene::Hostile => {
                let mut repository = repository();
                for name in ["full_name", "pushed_at"] {
                    repository[name] = HOSTILE_TITLE.into();
                }
                repository["description"] = HOSTILE_TEXT.into();
                repository["owner"]["login"] = HOSTILE_TITLE.into();
                repository["license"]["name"] = HOSTILE_TITLE.into();
                repository["topics"] = json!([HOSTILE_TITLE]);
                let release = json!({"tag_name": HOSTILE_TITLE, "published_at": HOSTILE_TITLE});
                let contents = json!([{"name": HOSTILE_TITLE, "type": HOSTILE_TITLE}]);
                Visit::new([
                    told(repository.to_string()),
                    told(HOSTILE_TEXT),
                    told(json!({ HOSTILE_TITLE: 1 }).to_string()),
                    told(release.to_string()),
                    told(contents.to_string()),
                ])
            }
        }
    }

    fn arguments(visit: &Visit) -> Vec<String> {
        let stages = visit.stages();
        assert_eq!(stages.len(), 5);
        let all = stages.iter().flat_map(arguments);
        all.map(str::to_owned).collect()
    }
}

team_fetch::contract_suite!(Repositories);
