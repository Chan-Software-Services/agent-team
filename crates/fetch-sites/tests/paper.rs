#![cfg(test)]

mod common;

use std::path::Path;

use common::{LINKEDOM, Machine, READABILITY};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::hosts::Reach;
use fetch_sites::paper::Paper;
use fetch_sites::stage::{Ending, Stage};
use serde_json::{Value, json};
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link};
use team_fetch::record::Fetched;
use team_fetch::text::Line;

const ABSTRACT_PAGE: &str = "https://arxiv.org/abs/2401.00001";
const DOI: &str = "https://doi.org/10.1234/kettles";
const LANDING: &str = "https://journal.example.org/kettles";
const HTML: &str = "text/html; charset=UTF-8";
const SUMMARY: &str = "We boil water in kettles.";
const WHOLE: &str = "1 Introduction\n\nA kettle boils water.";

struct Desk {
    machine: Machine,
}

impl Desk {
    fn new(answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self::on(Machine::whole(), answers)
    }

    fn on(machine: Machine, answers: impl IntoIterator<Item = Recorded>) -> Self {
        machine.put(READABILITY, r#"{"version": "0.6.0"}"#, 0o644);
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

    fn adapter<'a>(&'a self, work: &'a Path) -> Paper<'a> {
        Paper::new(&self.machine.runner, self.machine.capabilities(), work)
    }

    fn stages(&self) -> Vec<Stage> {
        self.machine.runner.stages()
    }

    fn programs(&self) -> Vec<String> {
        self.stages()
            .iter()
            .map(|stage| stage.program.file_name().unwrap().to_str().unwrap().into())
            .collect()
    }
}

impl Fetcher for Desk {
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

fn page_at(address: &str) -> Recorded {
    let link = Link::parse(address).unwrap();
    Recorded::printing(format!("200\n{address}\n{HTML}"))
        .leaving("page", "<p>the paper's page</p>")
        .reaching(link.host().as_str())
}

fn leading_to(address: &str) -> Recorded {
    Recorded::printing(format!("302 {address}")).reaching("doi.org")
}

fn refused_at(address: &str, status: u16) -> Recorded {
    let link = Link::parse(address).unwrap();
    Recorded::printing(format!("{status}\n{address}\n{HTML}"))
        .leaving("page", "")
        .reaching(link.host().as_str())
        .exiting(22)
}

fn registered() -> Value {
    json!({
        "type": "journal-article",
        "title": "Kettles, Registered",
        "author": [
            {"given": "Ann", "family": "Writer", "sequence": "first"},
            {"family": "The Kettle Team"},
            {"literal": "Bo Reader"},
        ],
        "issued": {"date-parts": [[2024, 1, 2]]},
        "abstract": "<jats:title>Abstract</jats:title><jats:p>We boil water.</jats:p>",
    })
}

fn registry(paper: &Value) -> Recorded {
    Recorded::printing(paper.to_string())
        .reaching("doi.org")
        .reaching("api.crossref.org")
}

fn read_as(text: &str) -> Recorded {
    said(&json!({"title": null, "citation": {}, "text": text}))
}

fn cited(pdf: Option<&str>) -> Value {
    json!({
        "title": "Kettles | A Journal",
        "author": "Writer, Ann; Reader, Bo",
        "published": "2024-01-02",
        "abstract": SUMMARY,
        "pdf": pdf,
        "text": "Kettles. Buy this article.",
        "citation": {"citation_title": ["Kettles, Reconsidered"]},
        "subscribers": false,
        "password": false,
    })
}

fn said(page: &Value) -> Recorded {
    Recorded::printing(page.to_string())
}

fn downloaded(host: &str) -> Recorded {
    Recorded::printing("")
        .leaving("paper.pdf", "%PDF-1.7")
        .reaching(host)
}

fn pdf_text() -> Recorded {
    Recorded::printing(WHOLE)
}

fn private() -> Failure {
    Host::parse("10.0.0.1").unwrap_err()
}

fn arguments(stage: &Stage) -> Vec<&str> {
    stage.args.iter().map(|arg| arg.to_str().unwrap()).collect()
}

fn hosts(fetched: &Fetched) -> Vec<&str> {
    fetched.hosts.iter().map(Host::as_str).collect()
}

fn missing(fetched: &Fetched) -> Vec<&'static str> {
    fetched.missing.iter().map(|part| part.name()).collect()
}

#[test]
fn every_arxiv_link_gives_the_abstract_pages_words_and_the_pdfs_text() {
    for (link, page, pdf) in [
        (
            ABSTRACT_PAGE,
            ABSTRACT_PAGE,
            "https://arxiv.org/pdf/2401.00001",
        ),
        (
            "https://arxiv.org/pdf/2401.00001v5.pdf",
            "https://arxiv.org/abs/2401.00001v5",
            "https://arxiv.org/pdf/2401.00001v5",
        ),
        (
            "https://arxiv.org/html/2401.00001",
            ABSTRACT_PAGE,
            "https://arxiv.org/pdf/2401.00001",
        ),
    ] {
        let desk = Desk::new([
            page_at(page),
            said(&cited(Some("https://arxiv.org/pdf/2401.00001"))),
            downloaded("arxiv.org"),
            pdf_text(),
        ]);

        let fetched = desk.fetch(link).unwrap();

        assert_eq!(fetched.kind, Kind::Paper);
        assert_eq!(
            fetched.title.as_ref().unwrap().as_str(),
            "Kettles, Reconsidered"
        );
        assert_eq!(
            fetched.author.as_ref().unwrap().as_str(),
            "Writer, Ann; Reader, Bo"
        );
        assert_eq!(fetched.published.as_ref().unwrap().as_str(), "2024-01-02");
        assert_eq!(fetched.text.as_str(), format!("{SUMMARY}\n\n{WHOLE}"));
        assert_eq!(fetched.source, "pdftotext");
        assert_eq!(missing(&fetched), [""; 0]);
        assert_eq!(hosts(&fetched), ["arxiv.org"]);
        assert_eq!(desk.programs(), ["curl", "node", "curl", "pdftotext"]);
        let stages = desk.stages();
        assert_eq!(arguments(&stages[0]).last(), Some(&page));
        assert_eq!(arguments(&stages[2]).last(), Some(&pdf));
    }
}

#[test]
fn arxiv_is_told_the_fetchers_own_name_and_a_big_pdf_is_never_taken_whole() {
    let desk = Desk::new([
        page_at(ABSTRACT_PAGE),
        said(&cited(None)),
        downloaded("arxiv.org"),
        pdf_text(),
    ]);
    desk.fetch(ABSTRACT_PAGE).unwrap();

    let stages = desk.stages();
    let holds = |stage: &Stage, pair: [&str; 2]| {
        let args = arguments(stage);
        assert!(
            args.windows(2).any(|two| two == pair),
            "{pair:?} in {args:?}"
        );
    };
    holds(&stages[0], ["--user-agent", "link-fetcher/1"]);
    holds(&stages[2], ["--user-agent", "link-fetcher/1"]);
    holds(&stages[2], ["--max-filesize", "52428800"]);
    assert_eq!(stages[2].network, Some(Reach::AnyPublicHost));
    assert_eq!(stages[3].network, None);
    assert_eq!(
        arguments(&stages[3]),
        ["-enc", "UTF-8", "-nopgbrk", "paper.pdf", "-"]
    );
}

#[test]
fn a_paper_whose_pdf_gives_no_text_gives_its_abstract_and_says_so() {
    let pdfs = [
        vec![downloaded("arxiv.org").exiting(22)],
        vec![downloaded("arxiv.org").exiting(63)],
        vec![downloaded("arxiv.org").ending(Ending::OverTime)],
        vec![downloaded("arxiv.org"), pdf_text().exiting(1)],
        vec![downloaded("arxiv.org"), pdf_text().ending(Ending::OverTime)],
        vec![downloaded("arxiv.org"), Recorded::printing(" \n\u{c}\n")],
    ];
    for pdf in pdfs {
        let page = [page_at(ABSTRACT_PAGE), said(&cited(None))];
        let desk = Desk::new(page.into_iter().chain(pdf));

        let fetched = desk.fetch(ABSTRACT_PAGE).unwrap();

        assert_eq!(fetched.text.as_str(), SUMMARY);
        assert_eq!(fetched.source, "curl");
        assert_eq!(missing(&fetched), ["body"]);
    }
}

#[test]
fn a_paper_with_no_abstract_and_no_text_in_its_pdf_is_unavailable() {
    let mut page = cited(None);
    page["abstract"] = Value::Null;
    let desk = Desk::new([
        page_at(ABSTRACT_PAGE),
        said(&page),
        downloaded("arxiv.org"),
        Recorded::printing("\n"),
    ]);
    assert_eq!(
        desk.fetch(ABSTRACT_PAGE).unwrap_err(),
        Failure::NothingReadable
    );
}

#[test]
fn a_site_that_keeps_the_text_for_subscribers_is_told_only_when_the_pdf_gave_none() {
    let mut page = cited(None);
    page["subscribers"] = true.into();
    for (pdf, lacks) in [
        (pdf_text(), vec![]),
        (pdf_text().exiting(1), vec!["body", "subscribers"]),
    ] {
        let desk = Desk::new([
            page_at(ABSTRACT_PAGE),
            said(&page),
            downloaded("arxiv.org"),
            pdf,
        ]);
        assert_eq!(missing(&desk.fetch(ABSTRACT_PAGE).unwrap()), lacks);
    }
}

#[test]
fn a_paper_with_no_abstract_gives_its_pages_own_text_when_that_is_long() {
    let mut page = cited(None);
    page["abstract"] = Value::Null;
    for (characters, text) in [(500, Some("x".repeat(500))), (499, None)] {
        page["text"] = "x".repeat(characters).into();
        let desk = Desk::new([
            page_at(ABSTRACT_PAGE),
            said(&page),
            downloaded("arxiv.org").exiting(22),
        ]);
        let fetched = desk.fetch(ABSTRACT_PAGE);
        if let Ok(fetched) = &fetched {
            assert_eq!(missing(fetched), ["body"]);
        }
        assert_eq!(fetched.ok().map(|it| it.text.as_str().to_owned()), text);
    }
}

#[test]
fn what_stops_the_machine_or_leads_into_a_private_network_decides_the_fetch() {
    let desk = Desk::new([
        page_at(ABSTRACT_PAGE),
        said(&cited(None)),
        downloaded("arxiv.org").exiting(56).refusing("10.0.0.1"),
    ]);
    assert_eq!(desk.fetch(ABSTRACT_PAGE).unwrap_err(), private());

    let desk = Desk::new([page_at(ABSTRACT_PAGE), said(&cited(None))]);
    let failure = desk.fetch(ABSTRACT_PAGE).unwrap_err();
    assert!(
        matches!(failure, Failure::SandboxNotStarted { .. }),
        "{failure}"
    );
}

#[test]
fn a_pdf_a_page_names_inside_a_private_network_is_never_asked_for() {
    for pdf in [
        "http://10.0.0.1/kettles.pdf",
        "http://localhost/kettles.pdf",
    ] {
        let desk = Desk::new([
            leading_to(LANDING),
            page_at(LANDING),
            said(&cited(Some(pdf))),
        ]);

        let fetched = desk.fetch(DOI).unwrap();

        assert_eq!(fetched.text.as_str(), SUMMARY);
        assert_eq!(missing(&fetched), ["body"]);
        assert_eq!(desk.programs(), ["curl", "curl", "node"]);
    }
}

#[test]
fn a_doi_gives_the_journals_words_and_the_pdf_its_page_names() {
    let pdf = "https://files.example.org/kettles.pdf";
    let desk = Desk::new([
        leading_to(LANDING),
        page_at(LANDING),
        said(&cited(Some(pdf))),
        downloaded("files.example.org"),
        pdf_text(),
    ]);

    let fetched = desk.fetch(DOI).unwrap();

    assert_eq!(fetched.kind, Kind::Paper);
    assert_eq!(fetched.link.address(), DOI);
    assert_eq!(
        fetched.title.as_ref().unwrap().as_str(),
        "Kettles, Reconsidered"
    );
    assert_eq!(fetched.text.as_str(), format!("{SUMMARY}\n\n{WHOLE}"));
    assert!(fetched.missing.is_empty());
    assert_eq!(
        hosts(&fetched),
        ["doi.org", "journal.example.org", "files.example.org"]
    );
    let asked: Vec<_> = desk
        .stages()
        .iter()
        .filter(|stage| stage.network.is_some())
        .map(|stage| {
            let args = arguments(stage);
            let name = args.iter().position(|arg| *arg == "--user-agent").unwrap() + 1;
            let name = args[name].split('/').next().unwrap().to_owned();
            (name, (*args.last().unwrap()).to_owned())
        })
        .collect();
    let chrome = "Mozilla";
    assert_eq!(
        asked,
        [("link-fetcher", DOI), (chrome, LANDING), (chrome, pdf)]
            .map(|(name, address)| (name.to_owned(), address.to_owned()))
    );
}

#[test]
fn a_doi_whose_page_refuses_gives_what_doi_org_says_of_the_paper() {
    let desk = Desk::new([
        leading_to(LANDING),
        refused_at(LANDING, 401),
        registry(&registered()),
        read_as("## Abstract\n\nWe boil water."),
    ]);

    let fetched = desk.fetch(DOI).unwrap();

    assert_eq!(fetched.kind, Kind::Paper);
    assert_eq!(
        fetched.title.as_ref().unwrap().as_str(),
        "Kettles, Registered"
    );
    assert_eq!(
        fetched.author.as_ref().unwrap().as_str(),
        "Writer, Ann; The Kettle Team; Bo Reader"
    );
    assert_eq!(fetched.published.as_ref().unwrap().as_str(), "2024-01-02");
    assert_eq!(fetched.text.as_str(), "## Abstract\n\nWe boil water.");
    assert_eq!(fetched.source, "doi.org");
    assert_eq!(missing(&fetched), ["body"]);
    assert_eq!(
        hosts(&fetched),
        ["doi.org", "journal.example.org", "api.crossref.org"]
    );
    let stages = desk.stages();
    let asked = arguments(&stages[2]);
    assert_eq!(asked.last(), Some(&DOI));
    for pair in [
        ["--user-agent", "link-fetcher/1"],
        [
            "--header",
            "Accept: application/vnd.citationstyles.csl+json",
        ],
    ] {
        assert!(asked.windows(2).any(|two| two == pair), "{asked:?}");
    }
    assert_eq!(stages[3].network, None);
    assert_eq!(
        String::from_utf8_lossy(&stages[3].input),
        "<h2>Abstract</h2><p>We boil water.</p>"
    );
}

#[test]
fn a_doi_with_no_abstract_at_doi_org_gives_what_its_page_gave() {
    let nothing_registered = || {
        let mut paper = registered();
        paper["abstract"] = Value::Null;
        [
            registry(&paper),
            registry(&registered()).exiting(22),
            Recorded::printing("<html>").reaching("doi.org"),
        ]
    };
    let long = "x".repeat(500);
    for registry in nothing_registered() {
        let desk = Desk::new([leading_to(LANDING), refused_at(LANDING, 401), registry]);
        assert_eq!(
            desk.fetch(DOI).unwrap_err(),
            Failure::LoginWall {
                host: Host::parse("journal.example.org").unwrap()
            }
        );
    }
    for registry in nothing_registered() {
        let desk = Desk::new([
            leading_to(LANDING),
            page_at(LANDING),
            read_as(&long),
            registry,
        ]);
        let fetched = desk.fetch(DOI).unwrap();
        assert_eq!(fetched.kind, Kind::Paper);
        assert_eq!(fetched.text.as_str(), long);
        assert_eq!(missing(&fetched), ["body"]);
    }
    for registry in nothing_registered() {
        let machine = Machine::without(&["bin/google-chrome"]);
        let page = [page_at(LANDING), read_as("Please turn on cookies.")];
        let answers = [leading_to(LANDING)].into_iter().chain(page);
        let desk = Desk::on(machine, answers.chain([registry]));
        assert_eq!(desk.fetch(DOI).unwrap_err(), Failure::NothingReadable);
    }
}

#[test]
fn a_doi_nobody_registered_or_one_that_leads_inside_ends_there() {
    let private = private();
    let inside = "https://10.0.0.1/kettles";
    let refusing = || Recorded::printing("").exiting(56).refusing("10.0.0.1");
    for (answers, why) in [
        (
            vec![Recorded::printing("404 ").reaching("doi.org")],
            Failure::NothingThere {
                host: Host::parse("doi.org").unwrap(),
                status: 404,
            },
        ),
        (vec![leading_to(inside)], private.clone()),
        (vec![leading_to(LANDING), refusing()], private.clone()),
        (
            vec![leading_to(LANDING), refused_at(LANDING, 401), refusing()],
            private,
        ),
    ] {
        let desk = Desk::new(answers);
        assert_eq!(desk.fetch(DOI).unwrap_err(), why);
    }
}

#[test]
fn a_registered_paper_gives_as_much_of_its_date_and_authors_as_it_has() {
    for (issued, date) in [
        (json!([[2017, 10, 18]]), Some("2017-10-18")),
        (json!([[2017, 4]]), Some("2017-04")),
        (json!([[2017]]), Some("2017")),
        (json!([[null]]), None),
        (Value::Null, None),
    ] {
        let mut paper = registered();
        paper["issued"]["date-parts"] = issued;
        paper["author"] = json!([]);
        let desk = Desk::new([
            leading_to(LANDING),
            refused_at(LANDING, 404),
            registry(&paper),
            read_as("We boil water."),
        ]);
        let fetched = desk.fetch(DOI).unwrap();
        assert_eq!(fetched.published.as_ref().map(Line::as_str), date);
        assert_eq!(fetched.author, None);
    }
}

#[test]
fn an_arxiv_page_that_cites_nothing_is_still_a_paper_with_no_body() {
    let long = "x".repeat(500);
    let desk = Desk::new([page_at(ABSTRACT_PAGE), read_as(&long)]);
    let fetched = desk.fetch(ABSTRACT_PAGE).unwrap();
    assert_eq!(fetched.kind, Kind::Paper);
    assert_eq!(missing(&fetched), ["body"]);
}

#[test]
fn each_missing_tool_is_named_before_anything_runs() {
    for (place, name) in [
        ("system/curl", "curl"),
        ("bin/node", "Node"),
        (READABILITY, "the npm package @mozilla/readability"),
        (LINKEDOM, "the npm package linkedom"),
    ] {
        let machine = Machine::without(&[place]);
        let paper = Paper::new(&machine.runner, machine.capabilities(), Path::new(""));
        let failure = paper.fetch(&Link::parse(DOI).unwrap()).unwrap_err();
        let tool = Tool {
            name,
            installable: false,
        };
        let kind = Kind::Paper;
        assert_eq!(failure, Failure::MissingTool { kind, tool }, "{place}");
        assert!(machine.runner.stages().is_empty());
    }
}

#[test]
fn a_link_of_another_kind_is_not_this_adapters() {
    let failure = Desk::new([]).fetch(LANDING).unwrap_err();
    assert_eq!(failure, Failure::KindNotRead(Kind::Web));
}

fn hostile(mut page: Value, names: &[&str]) -> Value {
    for name in names {
        page[name] = HOSTILE_TITLE.into();
    }
    page["abstract"] = HOSTILE_TEXT.into();
    page["text"] = HOSTILE_TEXT.into();
    page
}

fn every_argument(desk: &Desk, stages: usize) -> Vec<String> {
    assert_eq!(desk.stages().len(), stages);
    let stages = desk.stages();
    let all = stages.iter().flat_map(arguments);
    all.map(str::to_owned).collect()
}

mod an_arxiv_paper {
    use super::*;

    struct Preprints;

    impl Subject for Preprints {
        type Fetcher = Desk;

        fn link() -> Link {
            Link::parse(ABSTRACT_PAGE).unwrap()
        }

        fn fetcher(scene: Scene) -> Desk {
            let page = || page_at(ABSTRACT_PAGE);
            match scene {
                Scene::Readable | Scene::Looked | Scene::Changed => Desk::new([
                    page(),
                    said(&cited(None)),
                    downloaded("arxiv.org"),
                    pdf_text(),
                ]),
                Scene::Empty => {
                    let dom = Recorded::printing("<p></p>");
                    Desk::new([page(), read_as(""), dom, read_as("")])
                }
                Scene::LoginWall => Desk::new([refused_at(ABSTRACT_PAGE, 401)]),
                Scene::PrivateAddress => Desk::new([page().refusing("10.0.0.1")]),
                Scene::MissingTool => Desk::on(Machine::without(&["bin/node"]), []),
                Scene::Hostile => {
                    let mut said_of_it =
                        hostile(cited(None), &["title", "author", "published", "pdf"]);
                    said_of_it["citation"]["citation_title"] = json!([HOSTILE_TITLE]);
                    Desk::new([
                        page(),
                        said(&said_of_it),
                        downloaded("arxiv.org"),
                        Recorded::printing(HOSTILE_TEXT),
                    ])
                }
            }
        }

        fn arguments(desk: &Desk) -> Vec<String> {
            every_argument(desk, 4)
        }
    }

    team_fetch::contract_suite!(Preprints);
}

mod a_doi {
    use super::*;

    struct Journals;

    impl Subject for Journals {
        type Fetcher = Desk;

        fn link() -> Link {
            Link::parse(DOI).unwrap()
        }

        fn fetcher(scene: Scene) -> Desk {
            let refused = || [leading_to(LANDING), refused_at(LANDING, 401)].into_iter();
            match scene {
                Scene::Readable | Scene::Looked | Scene::Changed => Desk::new([
                    leading_to(LANDING),
                    page_at(LANDING),
                    said(&cited(Some("https://files.example.org/kettles.pdf"))),
                    downloaded("files.example.org"),
                    pdf_text(),
                ]),
                Scene::Empty => Desk::new([
                    leading_to(LANDING),
                    page_at(LANDING),
                    read_as(""),
                    Recorded::printing("<p></p>"),
                    read_as(""),
                    Recorded::printing("{}"),
                ]),
                Scene::LoginWall => Desk::new(refused().chain([Recorded::printing("{}")])),
                Scene::PrivateAddress => Desk::new([leading_to("https://10.0.0.1/kettles")]),
                Scene::MissingTool => Desk::on(Machine::without(&["bin/node"]), []),
                Scene::Hostile => {
                    let mut paper = hostile(registered(), &["title"]);
                    paper["author"] = json!([{"given": HOSTILE_TITLE, "family": HOSTILE_TITLE}]);
                    let read = read_as(HOSTILE_TEXT);
                    Desk::new(refused().chain([registry(&paper), read]))
                }
            }
        }

        fn arguments(desk: &Desk) -> Vec<String> {
            every_argument(desk, 4)
        }
    }

    team_fetch::contract_suite!(Journals);
}
