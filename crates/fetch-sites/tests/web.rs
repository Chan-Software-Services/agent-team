#![cfg(test)]

mod common;

use std::path::Path;

use common::{LINKEDOM, Machine, READABILITY};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::stage::{Ending, Stage};
use fetch_sites::web::Web;
use serde_json::{Value, json};
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link};
use team_fetch::record::{Fetched, Missing};
use team_fetch::text::MOST_CHARACTERS;

const PAGE: &str = "https://blog.example.org/kettles?id=4#top";
const ADDRESS: &str = "https://blog.example.org/kettles?id=4";
const HTML: &str = "text/html; charset=UTF-8";
const CHROME: &str = "bin/google-chrome";

struct Visit {
    machine: Machine,
}

impl Visit {
    fn new(answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self::on(Machine::whole(), answers)
    }

    fn without_chrome(answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self::on(Machine::without(&[CHROME]), answers)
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

    fn adapter<'a>(&'a self, work: &'a Path) -> Web<'a> {
        Web::new(&self.machine.runner, self.machine.capabilities(), work)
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

fn answered(status: u16, address: &str, content_type: &str, body: impl Into<Vec<u8>>) -> Recorded {
    let link = Link::parse(address);
    let host = link
        .as_ref()
        .map_or("blog.example.org", |link| link.host().as_str());
    Recorded::printing(format!("{status}\n{address}\n{content_type}"))
        .leaving("page", body)
        .reaching(host)
        .exiting(if status < 400 { 0 } else { 22 })
}

fn page() -> Recorded {
    answered(200, ADDRESS, HTML, "<p>kettles</p>")
}

fn refusal(status: u16) -> Recorded {
    answered(status, ADDRESS, HTML, "<p>no</p>")
}

fn dom() -> Recorded {
    Recorded::printing("<p>the whole page</p>").reaching("cdn.example.org")
}

fn extracted(text: &str) -> Value {
    json!({
        "title": "Kettles",
        "author": "A. Writer",
        "published": "2026-05-04",
        "text": text,
        "citation": {},
        "subscribers": false,
        "password": false,
    })
}

fn read(text: &str) -> Recorded {
    Recorded::printing(extracted(text).to_string())
}

fn asking_for_a_password() -> Recorded {
    let mut page = extracted("");
    page["password"] = true.into();
    Recorded::printing(page.to_string())
}

fn long(word: &str) -> String {
    [word].repeat(100).join(" ")
}

fn arguments(stage: &Stage) -> Vec<&str> {
    stage.args.iter().map(|arg| arg.to_str().unwrap()).collect()
}

fn host(name: &str) -> Host {
    Host::parse(name).unwrap()
}

fn login(name: &str) -> Failure {
    Failure::LoginWall { host: host(name) }
}

fn hosts(fetched: &Fetched) -> Vec<&str> {
    fetched.hosts.iter().map(Host::as_str).collect()
}

#[test]
fn an_article_gives_its_title_author_date_and_text() {
    let text = long("kettle");
    let visit = Visit::new([page(), read(&text)]);

    let fetched = visit.fetch(PAGE).unwrap();

    assert_eq!(fetched.kind, Kind::Web);
    assert_eq!(fetched.title.as_ref().unwrap().as_str(), "Kettles");
    assert_eq!(fetched.author.as_ref().unwrap().as_str(), "A. Writer");
    assert_eq!(fetched.published.as_ref().unwrap().as_str(), "2026-05-04");
    assert_eq!(fetched.text.as_str(), text);
    assert_eq!(fetched.source, "curl");
    assert_eq!(fetched.missing, []);
    assert_eq!(hosts(&fetched), ["blog.example.org"]);
    let tools = fetched.tools.iter().map(|(name, at)| (*name, at.as_str()));
    assert_eq!(tools.collect::<Vec<_>>(), [("readability", "0.6.0")]);
    assert_eq!(visit.programs(), ["curl", "node"]);
}

#[test]
fn the_page_is_asked_for_as_a_browser_that_keeps_no_cookie_and_names_no_one() {
    let visit = Visit::new([page(), read(&long("kettle"))]);
    visit.fetch(PAGE).unwrap();

    let stages = visit.stages();
    let args = arguments(&stages[0]);
    assert_eq!(args.last(), Some(&ADDRESS));
    for pair in [
        ["--max-redirs", "5"],
        ["--max-filesize", "20971520"],
        ["--cookie", ""],
        ["--proto", "=http,https"],
        ["--proto-redir", "=http,https"],
        ["--output", "page"],
    ] {
        assert!(
            args.windows(2).any(|two| two == pair),
            "{pair:?} in {args:?}"
        );
    }
    assert!(args.contains(&"--proxytunnel"), "{args:?}");
    assert!(!args.contains(&"--cookie-jar"), "{args:?}");
}

#[test]
fn the_page_is_read_in_a_stage_with_no_network_and_the_readers_own_files_alone() {
    let visit = Visit::new([page(), read(&long("kettle"))]);
    visit.fetch(PAGE).unwrap();

    let stages = visit.stages();
    assert_eq!(stages[1].network, None);
    assert_eq!(stages[1].input, b"<p>kettles</p>");
    assert_eq!(
        arguments(&stages[1]),
        ["/servers/fetch-extract.mjs", ADDRESS, "utf-8"]
    );
    let bound = stages[1].read_only.iter().map(|bound| {
        let to = bound.to.to_str().unwrap();
        (bound.from.clone(), to)
    });
    assert_eq!(
        bound.collect::<Vec<_>>(),
        [
            (visit.machine.at("bin/node"), "/opt/node"),
            (
                visit.machine.at("servers/fetch-extract.mjs"),
                "/servers/fetch-extract.mjs"
            ),
            (
                visit.machine.at("servers/node_modules"),
                "/servers/node_modules"
            ),
        ]
    );
}

#[test]
fn a_pages_charset_is_told_by_its_header_when_the_fetcher_knows_it() {
    for (content_type, told) in [
        ("text/html; charset=windows-1251", Some("windows-1251")),
        ("text/html; Charset=\"Shift_JIS\"; x=y", Some("shift_jis")),
        ("text/html; charset=hostile-marker", None),
        ("application/xhtml+xml", None),
    ] {
        let visit = Visit::new([
            answered(200, ADDRESS, content_type, "<p>x</p>"),
            read(&long("kettle")),
        ]);
        visit.fetch(PAGE).unwrap();
        let stages = visit.stages();
        let args = arguments(&stages[1]);
        assert_eq!(args.get(2).copied(), told, "{content_type}");
    }
}

#[test]
fn a_redirected_page_is_read_by_the_address_it_came_from() {
    let moved = "http://www.example.org/teapots/";
    let visit = Visit::new([
        answered(200, moved, HTML, "<p>x</p>"),
        read(&long("kettle")),
    ]);

    let fetched = visit.fetch(PAGE).unwrap();

    assert_eq!(arguments(&visit.stages()[1])[1], moved);
    assert_eq!(fetched.link.address(), ADDRESS);
}

#[test]
fn a_page_for_subscribers_says_so() {
    let mut page_read = extracted(&long("kettle"));
    page_read["subscribers"] = true.into();
    let visit = Visit::new([page(), Recorded::printing(page_read.to_string())]);

    let fetched = visit.fetch(PAGE).unwrap();

    let missing = fetched.missing.iter().map(|part| part.sentence());
    assert_eq!(
        missing.collect::<Vec<_>>(),
        ["the site says the full text is for subscribers"]
    );
}

#[test]
fn a_short_page_is_read_once_more_with_chrome_and_the_longer_text_wins() {
    let whole = long("whole");
    let visit = Visit::new([page(), read("Loading"), dom(), read(&whole)]);

    let fetched = visit.fetch(PAGE).unwrap();

    assert_eq!(fetched.text.as_str(), whole);
    assert_eq!(fetched.source, "Chrome");
    assert_eq!(hosts(&fetched), ["blog.example.org", "cdn.example.org"]);
    assert_eq!(visit.programs(), ["curl", "node", "google-chrome", "node"]);
    let stages = visit.stages();
    let args = arguments(&stages[2]);
    assert_eq!(args.last(), Some(&ADDRESS));
    for flag in [
        "--headless",
        "--no-sandbox",
        "--dump-dom",
        "--proxy-server=http://127.0.0.1:3128",
    ] {
        assert!(args.contains(&flag), "{flag} in {args:?}");
    }
    assert_eq!(stages[3].input, b"<p>the whole page</p>");
    assert_eq!(arguments(&stages[3])[2], "utf-8");
}

#[test]
fn a_page_of_500_characters_is_enough_and_one_of_499_is_not() {
    for (characters, programs) in [(500, 2), (499, 4)] {
        let text = "x".repeat(characters);
        let visit = Visit::new([page(), read(&text), dom(), read("less")]);
        let fetched = visit.fetch(PAGE).unwrap();
        assert_eq!(fetched.text.as_str(), text);
        assert_eq!(fetched.source, "curl");
        assert_eq!(visit.programs().len(), programs, "{characters}");
    }
}

#[test]
fn the_first_text_stands_when_chrome_is_missing_or_gives_nothing() {
    let missing = Visit::without_chrome([page(), read("Short.")]);
    let chromes = [
        dom().exiting(133),
        dom().ending(Ending::OverTime),
        dom().ending(Ending::OverBytes),
        Recorded::printing(""),
    ];
    let failing = chromes.map(|chrome| Visit::new([page(), read("Short."), chrome]));
    let unread = Visit::new([page(), read("Short."), dom(), read("").exiting(1)]);

    for visit in failing.into_iter().chain([missing, unread]) {
        let fetched = visit.fetch(PAGE).unwrap();
        assert_eq!(fetched.text.as_str(), "Short.");
        assert_eq!(fetched.source, "curl");
    }
}

#[test]
fn a_page_refused_to_curl_is_read_with_chrome() {
    let whole = long("whole");
    let visit = Visit::new([refusal(403), read("No."), dom(), read(&whole)]);

    let fetched = visit.fetch(PAGE).unwrap();

    assert_eq!(fetched.text.as_str(), whole);
    assert_eq!(fetched.source, "Chrome");
}

#[test]
fn a_refusals_own_words_are_never_the_pages_text() {
    let refused = Failure::NoUsableAnswer {
        host: host("blog.example.org"),
        tool: "curl",
        code: 22,
    };
    let sorry = long("sorry, you are blocked");
    let visits = [
        Visit::without_chrome([refusal(403), read(&sorry)]),
        Visit::new([refusal(403), read(&sorry), dom(), read(&sorry)]),
        Visit::new([refusal(403), read(""), dom(), read("Are you a robot?")]),
        Visit::new([refusal(403), read(""), dom().exiting(1)]),
        Visit::new([refusal(403), read("").exiting(1), dom().exiting(1)]),
        Visit::new([refusal(500)]),
        Visit::new([refusal(503)]),
    ];
    for visit in visits {
        assert_eq!(visit.fetch(PAGE).unwrap_err(), refused);
    }
}

#[test]
fn a_redirect_to_a_login_page_is_refused_as_a_login() {
    for (address, name) in [
        (
            "https://blog.example.org/login?next=%2Fkettles",
            "blog.example.org",
        ),
        (
            "https://blog.example.org/accounts/login/",
            "blog.example.org",
        ),
        ("https://blog.example.org/users/sign_in", "blog.example.org"),
        ("https://blog.example.org/wp-login.php", "blog.example.org"),
        (
            "https://accounts.example.org/v3/begin",
            "accounts.example.org",
        ),
        ("https://login.example.org/", "login.example.org"),
    ] {
        let visit = Visit::new([answered(200, address, HTML, "<p>x</p>")]);
        assert_eq!(visit.fetch(PAGE).unwrap_err(), login(name), "{address}");
    }
}

#[test]
fn a_page_about_logins_is_read_as_any_other() {
    for (link, address) in [
        (
            "https://blog.example.org/login",
            "https://blog.example.org/login/",
        ),
        (PAGE, "https://blog.example.org/blog/how-a-login-works"),
        (PAGE, "https://blog.example.org/authors/signe"),
    ] {
        let visit = Visit::new([
            answered(200, address, HTML, "<p>x</p>"),
            read(&long("kettle")),
        ]);
        assert!(visit.fetch(link).is_ok(), "{address}");
    }
}

#[test]
fn a_status_that_asks_for_a_login_is_refused_as_one() {
    for status in [401, 407] {
        let failure = Visit::new([refusal(status)]).fetch(PAGE).unwrap_err();
        assert_eq!(failure, login("blog.example.org"));
    }
}

#[test]
fn a_page_with_no_text_that_asks_for_a_password_is_refused_as_a_login() {
    for visit in [
        Visit::without_chrome([page(), asking_for_a_password()]),
        Visit::new([page(), asking_for_a_password(), dom(), read("")]),
        Visit::new([page(), read(""), dom(), asking_for_a_password()]),
        Visit::new([refusal(403), read(""), dom(), asking_for_a_password()]),
    ] {
        assert_eq!(visit.fetch(PAGE).unwrap_err(), login("blog.example.org"));
    }
}

#[test]
fn a_page_that_is_gone_and_a_limit_on_reads_get_their_own_words() {
    for (status, words) in [
        (
            404,
            "blog.example.org has nothing public at this link (404)",
        ),
        (
            410,
            "blog.example.org has nothing public at this link (410)",
        ),
        (
            429,
            "blog.example.org limits reads without a login for now: try again later",
        ),
    ] {
        let failure = Visit::new([refusal(status)]).fetch(PAGE).unwrap_err();
        assert_eq!(failure.to_string(), words);
    }
}

#[test]
fn a_page_with_no_text_at_all_is_unavailable() {
    for visit in [
        Visit::without_chrome([page(), read("")]),
        Visit::new([page(), read(" \n"), dom(), read("")]),
        Visit::new([page(), read(""), dom().exiting(1)]),
        Visit::new([answered(200, ADDRESS, "text/plain", " \n")]),
    ] {
        assert_eq!(visit.fetch(PAGE).unwrap_err(), Failure::NothingReadable);
    }
}

#[test]
fn plain_text_markdown_and_json_are_taken_as_they_are() {
    for content_type in [
        "text/plain",
        "text/plain; charset=utf-8",
        "Text/Markdown",
        "application/json",
        "application/feed+json",
        "",
    ] {
        let text = "# Kettles\n\n- a <b>list</b>, é";
        let visit = Visit::new([answered(200, ADDRESS, content_type, text)]);

        let fetched = visit.fetch(PAGE).unwrap();

        assert_eq!(fetched.text.as_str(), text, "{content_type}");
        assert_eq!(fetched.title, None);
        assert_eq!(fetched.source, "curl");
        assert!(fetched.tools.is_empty());
        assert_eq!(visit.programs(), ["curl"], "{content_type}");
    }
}

#[test]
fn plain_text_in_the_older_western_charset_keeps_its_accents() {
    for content_type in [
        "text/plain; charset=ISO-8859-1",
        "text/plain; charset=windows-1252",
    ] {
        let visit = Visit::new([answered(200, ADDRESS, content_type, b"caf\xe9".as_slice())]);
        assert_eq!(visit.fetch(PAGE).unwrap().text.as_str(), "café");
    }
}

#[test]
fn a_page_whose_header_names_no_type_is_known_by_how_it_begins() {
    let visit = Visit::new([
        answered(200, ADDRESS, "", "\n<!doctype html><p>x</p>"),
        read(&long("kettle")),
    ]);
    visit.fetch(PAGE).unwrap();
    assert_eq!(visit.programs(), ["curl", "node"]);
}

#[test]
fn a_file_it_cannot_read_is_refused_by_its_type() {
    for (content_type, body, file_type) in [
        ("image/png", "x", "picture"),
        ("video/mp4", "x", "video"),
        ("audio/mpeg", "x", "sound"),
        ("application/zip", "PK", "zip"),
        ("application/octet-stream", "x", "binary"),
        ("application/x-hostile-marker", "x", "binary"),
        ("text/plain", "a\0b", "binary"),
    ] {
        let visit = Visit::new([answered(200, ADDRESS, content_type, body)]);
        let failure = visit.fetch(PAGE).unwrap_err();
        assert_eq!(
            failure,
            Failure::UnreadableFile { file_type },
            "{content_type}"
        );
    }
}

#[test]
fn a_link_that_answers_with_a_pdf_is_read_as_a_paper() {
    for content_type in [
        "application/pdf",
        "Application/PDF; charset=binary",
        "application/octet-stream",
        "",
    ] {
        let pdf = answered(200, ADDRESS, content_type, "%PDF-1.7");
        let visit = Visit::new([pdf, Recorded::printing("A kettle boils water.")]);

        let fetched = visit.fetch(PAGE).unwrap();

        assert_eq!(fetched.kind, Kind::Paper, "{content_type}");
        assert_eq!(fetched.text.as_str(), "A kettle boils water.");
        assert_eq!(fetched.title, None);
        assert_eq!(fetched.source, "pdftotext");
        assert_eq!(fetched.missing, []);
        assert!(fetched.tools.is_empty());
        assert_eq!(visit.programs(), ["curl", "pdftotext"]);
        let stages = visit.stages();
        assert_eq!(stages[1].network, None);
        assert_eq!(
            arguments(&stages[1]),
            ["-enc", "UTF-8", "-nopgbrk", "page", "-"]
        );
    }
}

#[test]
fn a_pdf_larger_than_a_page_may_be_is_taken_by_a_papers_own_limits() {
    let too_big = || Recorded::printing(format!("200\n{ADDRESS}\napplication/pdf")).exiting(63);
    let taken = Recorded::printing("").leaving("paper.pdf", "%PDF-1.7");
    let visit = Visit::new([too_big(), taken, Recorded::printing("A long paper.")]);

    let fetched = visit.fetch(PAGE).unwrap();

    assert_eq!(fetched.kind, Kind::Paper);
    assert_eq!(fetched.text.as_str(), "A long paper.");
    let stages = visit.stages();
    let args = arguments(&stages[1]);
    assert_eq!(args.last(), Some(&ADDRESS));
    assert!(
        args.windows(2)
            .any(|two| two == ["--max-filesize", "52428800"]),
        "{args:?}"
    );

    let visit = Visit::new([too_big(), Recorded::printing("").exiting(63)]);
    assert_eq!(
        visit.fetch(PAGE).unwrap_err().to_string(),
        "blog.example.org gave no usable answer (curl exited 63)"
    );
}

#[test]
fn a_pdf_with_no_text_or_one_this_machine_cannot_read_is_unavailable() {
    let pdf = || answered(200, ADDRESS, "application/pdf", "%PDF-1.7");
    let pictures = Visit::new([pdf(), Recorded::printing("\n\u{c}\n")]);
    assert_eq!(pictures.fetch(PAGE).unwrap_err(), Failure::NothingReadable);

    let visit = Visit::on(Machine::without(&["system/pdftotext"]), [pdf()]);
    assert_eq!(
        visit.fetch(PAGE).unwrap_err(),
        Failure::MissingTool {
            kind: Kind::Paper,
            tool: Tool {
                name: "pdftotext",
                installable: false
            },
        }
    );
}

fn a_papers_page() -> Recorded {
    let mut page = extracted(&long("kettle"));
    page["citation"] = json!({"citation_title": ["Kettles, Reconsidered"]});
    page["abstract"] = "We boil water.".into();
    page["pdf"] = "https://cdn.example.org/kettles.pdf".into();
    Recorded::printing(page.to_string())
}

#[test]
fn a_page_that_cites_itself_as_a_paper_becomes_one() {
    let taken = Recorded::printing("")
        .leaving("paper.pdf", "%PDF-1.7")
        .reaching("cdn.example.org");
    let text = Recorded::printing("A kettle boils water.");
    let visit = Visit::new([page(), a_papers_page(), taken, text]);

    let fetched = visit.fetch(PAGE).unwrap();

    assert_eq!(fetched.kind, Kind::Paper);
    assert_eq!(
        fetched.title.as_ref().unwrap().as_str(),
        "Kettles, Reconsidered"
    );
    assert_eq!(
        fetched.text.as_str(),
        "We boil water.\n\nA kettle boils water."
    );
    assert_eq!(hosts(&fetched), ["blog.example.org", "cdn.example.org"]);
    let stages = visit.stages();
    assert_eq!(
        arguments(&stages[2]).last(),
        Some(&"https://cdn.example.org/kettles.pdf")
    );
}

#[test]
fn a_papers_text_too_long_to_keep_is_known_to_be_cut_with_or_without_an_abstract() {
    for summary in [Value::Null, "We boil water.".into()] {
        let mut said = extracted(&long("kettle"));
        said["citation"] = json!({"citation_title": ["Kettles, Reconsidered"]});
        said["abstract"] = summary;
        said["pdf"] = "https://cdn.example.org/kettles.pdf".into();
        let taken = Recorded::printing("")
            .leaving("paper.pdf", "%PDF-1.7")
            .reaching("cdn.example.org");
        let text = Recorded::printing("k".repeat(MOST_CHARACTERS + 1));
        let visit = Visit::new([page(), Recorded::printing(said.to_string()), taken, text]);

        let fetched = visit.fetch(PAGE).unwrap();

        assert_eq!(fetched.source, "pdftotext");
        assert_eq!(fetched.text.as_str().chars().count(), MOST_CHARACTERS);
        assert!(fetched.text.was_cut());
    }
}

#[test]
fn without_pdftotext_a_papers_page_gives_its_abstract_and_takes_no_pdf() {
    let machine = Machine::without(&["system/pdftotext"]);
    let visit = Visit::on(machine, [page(), a_papers_page()]);

    let fetched = visit.fetch(PAGE).unwrap();

    assert_eq!(fetched.kind, Kind::Paper);
    assert_eq!(fetched.text.as_str(), "We boil water.");
    assert_eq!(fetched.missing, [Missing::Body]);
    assert_eq!(visit.programs(), ["curl", "node"]);
}

#[test]
fn a_redirect_to_a_private_address_is_refused_with_its_words() {
    let words = "10.0.0.1 is an address of this machine or a private network, which the fetcher never reads";
    let blocked = Recorded::printing("000\nhttp://10.0.0.1/\n")
        .exiting(56)
        .reaching("blog.example.org")
        .refusing("10.0.0.1");
    let in_a_browser = dom().refusing("10.0.0.1");
    for visit in [
        Visit::new([blocked]),
        Visit::new([page(), read(""), in_a_browser]),
        Visit::new([answered(200, "http://10.0.0.1/", HTML, "x")]),
    ] {
        assert_eq!(visit.fetch(PAGE).unwrap_err().to_string(), words);
    }
}

#[test]
fn a_site_that_is_slow_or_gives_no_answer_is_named() {
    let slow = page().ending(Ending::OverTime);
    assert_eq!(
        Visit::new([slow]).fetch(PAGE).unwrap_err().to_string(),
        "blog.example.org took longer than 60 seconds"
    );
    let unreached = Recorded::printing("000\nhttps://blog.example.org/kettles?id=4\n").exiting(7);
    assert_eq!(
        Visit::new([unreached]).fetch(PAGE).unwrap_err().to_string(),
        "blog.example.org gave no usable answer (curl exited 7)"
    );
    for broken in [read("x").exiting(1), Recorded::printing("no JSON")] {
        let failure = Visit::new([page(), broken]).fetch(PAGE).unwrap_err();
        let Failure::NoUsableAnswer { tool, .. } = failure else {
            panic!("{failure}");
        };
        assert_eq!(tool, "node");
    }
}

#[test]
fn a_page_that_sends_no_body_is_a_page_with_no_text() {
    let nothing = Recorded::printing(format!("200\n{ADDRESS}\n")).reaching("blog.example.org");
    let failure = Visit::new([nothing]).fetch(PAGE).unwrap_err();
    assert_eq!(failure, Failure::NothingReadable);
}

#[test]
fn each_missing_tool_is_named_and_only_chrome_may_be() {
    for (place, name) in [
        ("system/curl", "curl"),
        ("bin/node", "Node"),
        (READABILITY, "the npm package @mozilla/readability"),
        (LINKEDOM, "the npm package linkedom"),
    ] {
        let machine = Machine::without(&[place]);
        let failure = machine_fetches(&machine).unwrap_err();
        let tool = Tool {
            name,
            installable: false,
        };
        let kind = Kind::Web;
        assert_eq!(failure, Failure::MissingTool { kind, tool }, "{place}");
        assert!(machine.runner.stages().is_empty());
    }
}

fn machine_fetches(machine: &Machine) -> Result<Fetched, Failure> {
    let web = Web::new(&machine.runner, machine.capabilities(), Path::new(""));
    web.fetch(&Link::parse(PAGE)?)
}

#[test]
fn a_link_of_another_kind_is_not_this_adapters() {
    let visit = Visit::new([]);
    let failure = visit.fetch("https://arxiv.org/abs/1706.03762").unwrap_err();
    assert_eq!(failure, Failure::KindNotRead(Kind::Paper));
}

struct Webs;

impl Subject for Webs {
    type Fetcher = Visit;

    fn link() -> Link {
        Link::parse(PAGE).unwrap()
    }

    fn fetcher(scene: Scene) -> Visit {
        match scene {
            Scene::Readable => Visit::new([page(), read(&long("kettle"))]),
            Scene::Empty => Visit::new([page(), read(""), dom(), read("")]),
            Scene::LoginWall => Visit::new([refusal(401)]),
            Scene::PrivateAddress => Visit::new([page().refusing("10.0.0.1")]),
            Scene::MissingTool => Visit::on(Machine::without(&["bin/node"]), []),
            Scene::Hostile => {
                let mut hostile = extracted(HOSTILE_TEXT);
                for name in ["title", "author", "published"] {
                    hostile[name] = HOSTILE_TITLE.into();
                }
                let hostile = || Recorded::printing(hostile.to_string());
                let content_type = format!("text/html; charset={HOSTILE_TITLE}");
                Visit::new([
                    answered(200, ADDRESS, &content_type, HOSTILE_TEXT),
                    hostile(),
                    Recorded::printing(HOSTILE_TEXT),
                    hostile(),
                ])
            }
        }
    }

    fn arguments(visit: &Visit) -> Vec<String> {
        let stages = visit.stages();
        assert_eq!(stages.len(), 4);
        stages
            .iter()
            .flat_map(arguments)
            .map(str::to_owned)
            .collect()
    }
}

team_fetch::contract_suite!(Webs);
