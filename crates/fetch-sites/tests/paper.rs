#![cfg(test)]

mod common;

use std::path::Path;

use common::{Machine, READABILITY};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::hosts::Reach;
use fetch_sites::paper::Paper;
use fetch_sites::stage::{Ending, Stage};
use serde_json::{Value, json};
use team_fetch::failure::Failure;
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link};
use team_fetch::record::Fetched;

const ABSTRACT_PAGE: &str = "https://arxiv.org/abs/2401.00001";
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
    let private = Failure::PrivateAddress {
        host: match Host::parse("10.0.0.1") {
            Err(Failure::PrivateAddress { host }) => host,
            other => panic!("{other:?}"),
        },
    };
    let desk = Desk::new([
        page_at(ABSTRACT_PAGE),
        said(&cited(None)),
        downloaded("arxiv.org").exiting(56).refusing("10.0.0.1"),
    ]);
    assert_eq!(desk.fetch(ABSTRACT_PAGE).unwrap_err(), private);

    let desk = Desk::new([page_at(ABSTRACT_PAGE), said(&cited(None))]);
    let failure = desk.fetch(ABSTRACT_PAGE).unwrap_err();
    assert!(
        matches!(failure, Failure::SandboxNotStarted { .. }),
        "{failure}"
    );
}
