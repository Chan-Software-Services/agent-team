use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_fetch::failure::Failure;
use team_fetch::link::{Host, Kind, Link, Place};
use team_fetch::record::{Fetched, Missing};
use team_fetch::text::{Line, Text};

use crate::capability::{Capabilities, NODE_PROGRAM};
use crate::hosts::Reach;
use crate::inside::PROXY;
use crate::stage::{Ending, Ran, ReadOnly, Runner, Stage, local_error};
use crate::{curl, pdf, work};

const PAGE_LIMIT: Duration = Duration::from_secs(60);
const BROWSER_LIMIT: Duration = Duration::from_secs(120);
const READER_LIMIT: Duration = Duration::from_secs(120);
const MOST_PAGE_BYTES: &str = "20971520";
const MOST_PAGE_BYTES_READ: u64 = 20 * 1024 * 1024;
const OVER_MOST_BYTES: i32 = 63;
const ENOUGH_CHARACTERS: usize = 500;
const PAGE: &str = "page";
const BY_CURL: &str = "curl";
const BY_CHROME: &str = "Chrome";
const NODE_INSIDE: &str = "/opt/node";
const READER: &str = "fetch-extract.mjs";
const PACKAGES: &str = "node_modules";
const SERVERS_INSIDE: &str = "/servers";
const CHROMES_OWN_FILES: &str = "/opt/google/chrome";
const UTF_8: &str = "utf-8";
const WESTERN: [&str; 4] = ["iso-8859-1", "latin1", "us-ascii", "windows-1252"];
const CHARSETS: [&str; 31] = [
    UTF_8,
    "big5",
    "euc-jp",
    "euc-kr",
    "gb18030",
    "gb2312",
    "gbk",
    "iso-2022-jp",
    "iso-8859-1",
    "iso-8859-2",
    "iso-8859-5",
    "iso-8859-7",
    "iso-8859-9",
    "iso-8859-15",
    "koi8-r",
    "koi8-u",
    "latin1",
    "shift_jis",
    "us-ascii",
    "utf-16",
    "utf-16be",
    "utf-16le",
    "utf8",
    "windows-1250",
    "windows-1251",
    "windows-1252",
    "windows-1253",
    "windows-1254",
    "windows-1255",
    "windows-1256",
    "windows-1257",
];
const LOGIN_PATHS: [&str; 9] = [
    "authorize",
    "log-in",
    "log_in",
    "login",
    "logon",
    "sign-in",
    "sign_in",
    "signin",
    "wp-login",
];
const LOGIN_HOSTS: [&str; 5] = ["accounts", "auth", "login", "signin", "sso"];

#[derive(Debug)]
pub struct Page {
    pub kind: Kind,
    pub title: Option<Line>,
    pub author: Option<Line>,
    pub published: Option<Line>,
    pub text: Text,
    pub source: &'static str,
    pub missing: Vec<Missing>,
    pub tools: BTreeMap<&'static str, Line>,
}

impl Page {
    pub(crate) fn into_paper(self) -> Result<Self, Failure> {
        if self.kind == Kind::Paper {
            return Ok(self);
        }
        if !is_long(&self.text) {
            return Err(Failure::NothingReadable);
        }
        Ok(Self {
            kind: Kind::Paper,
            missing: [Missing::Body].into_iter().chain(self.missing).collect(),
            ..self
        })
    }
}

pub struct Reader<'a> {
    runner: &'a dyn Runner,
    capabilities: &'a Capabilities<'a>,
    work: &'a Path,
    hosts: Vec<Host>,
}

impl<'a> Reader<'a> {
    #[must_use]
    pub fn new(runner: &'a dyn Runner, capabilities: &'a Capabilities<'a>, work: &'a Path) -> Self {
        Self {
            runner,
            capabilities,
            work,
            hosts: Vec::new(),
        }
    }

    #[must_use]
    pub fn fetched(self, link: &Link, page: Page) -> Fetched {
        Fetched {
            link: link.clone(),
            kind: page.kind,
            title: page.title,
            author: page.author,
            published: page.published,
            text: page.text,
            source: page.source,
            missing: page.missing,
            hosts: self.hosts,
            tools: page.tools,
        }
    }

    pub fn read(&mut self, link: &Link) -> Result<Page, Failure> {
        let answer = self.ask(link)?;
        let html = match answer.contents {
            Contents::Html(html) => html,
            Contents::Plain(text) => {
                return bare(Kind::Web, Text::read(&text), BY_CURL);
            }
            Contents::Pdf { is_whole } => {
                if let Some(tool) = self.capabilities.pdftotext_missing() {
                    return Err(Failure::MissingTool {
                        kind: Kind::Paper,
                        tool,
                    });
                }
                let text = if is_whole {
                    self.text_of(PAGE, &answer.at)?
                } else {
                    self.pdf(link)?
                };
                return bare(Kind::Paper, text, pdf::NAME);
            }
        };
        let first = match (
            self.extract(html, &answer.at, answer.charset)?,
            &answer.refused,
        ) {
            (Err(why), None) => return Err(why),
            (first, _) => first.unwrap_or_default(),
        };
        if answer.refused.is_none() && first.is_enough() {
            return self.page(first, BY_CURL);
        }
        let browsed = self.browse(link, &answer.at)?.unwrap_or_default();
        let asks_for_a_password = first.password || browsed.password;
        if browsed.tells_a_paper()
            || browsed.characters() > first.characters()
                && (answer.refused.is_none() || browsed.is_enough())
        {
            return self.page(browsed, BY_CHROME);
        }
        if first.text.is_some() && answer.refused.is_none() {
            return self.page(first, BY_CURL);
        }
        Err(if asks_for_a_password {
            login_wall(&answer.at)
        } else {
            answer.refused.unwrap_or(Failure::NothingReadable)
        })
    }

    fn page(&mut self, said: Extracted, source: &'static str) -> Result<Page, Failure> {
        let body = match &said.pdf {
            Some(pdf) if said.is_paper && self.capabilities.pdftotext_missing().is_none() => {
                if_had(self.pdf(pdf))?.flatten()
            }
            _ => None,
        };
        let for_subscribers = said.subscribers.then_some(Missing::Subscribers);
        let page_text = said.text.filter(|text| !said.is_paper || is_long(text));
        let (kind, text, source, missing) = match (said.is_paper, body) {
            (false, _) => (
                Kind::Web,
                page_text,
                source,
                for_subscribers.into_iter().collect(),
            ),
            (true, None) => (
                Kind::Paper,
                said.summary.or(page_text),
                source,
                [Missing::Body].into_iter().chain(for_subscribers).collect(),
            ),
            (true, Some(body)) => {
                let parts = [said.summary.as_ref(), Some(&body)].into_iter().flatten();
                let whole = parts.map(Text::as_str).collect::<Vec<_>>().join("\n\n");
                (Kind::Paper, Text::read(&whole), pdf::NAME, Vec::new())
            }
        };
        Ok(Page {
            kind,
            title: said.title,
            author: said.author,
            published: said.published,
            text: text.ok_or(Failure::NothingReadable)?,
            source,
            missing,
            tools: self.tools(),
        })
    }

    fn pdf(&mut self, link: &Link) -> Result<Option<Text>, Failure> {
        let stage = pdf::download(link);
        self.run(&stage)?
            .ended_well(&stage, link.host(), curl::NAME)?;
        self.text_of(pdf::DOWNLOAD, link)
    }

    fn text_of(&mut self, file: &str, link: &Link) -> Result<Option<Text>, Failure> {
        let stage = pdf::text_of(file);
        let ran = self.run(&stage)?;
        ran.ended_well(&stage, link.host(), pdf::NAME)?;
        Ok(Text::read(&String::from_utf8_lossy(&ran.output)))
    }

    fn ask(&mut self, link: &Link) -> Result<Answer, Failure> {
        let stage = curl::stage(
            Reach::AnyPublicHost,
            PAGE_LIMIT,
            curl::user_agent(link),
            [
                "--proxytunnel",
                "--location",
                "--max-redirs",
                "5",
                "--proto",
                "=http,https",
                "--proto-redir",
                "=http,https",
                "--max-filesize",
                MOST_PAGE_BYTES,
                "--cookie",
                "",
                "--compressed",
                "--fail-with-body",
                "--output",
                PAGE,
                "--write-out",
                "%{http_code}\n%{url_effective}\n%{content_type}",
                "--",
                link.address(),
            ],
        );
        let ran = self.run(&stage)?;
        let told = String::from_utf8_lossy(&ran.output);
        let mut told = told.splitn(3, '\n');
        let status = told.next().and_then(|status| status.parse().ok());
        let at = match Link::parse(told.next().unwrap_or_default()) {
            Err(why @ Failure::PrivateAddress { .. }) => return Err(why),
            Err(_) => link.clone(),
            Ok(at) => at,
        };
        let content_type = ContentType::read(told.next().unwrap_or_default());
        let ended = ran.ended_well(&stage, at.host(), curl::NAME);
        if !matches!(ran.ending, Ending::Exited(_)) {
            ended?;
            return Err(Failure::NothingReadable);
        }
        if is_a_login(&at) && !is_a_login(link) {
            return Err(login_wall(&at));
        }
        let is_a_bigger_pdf =
            ran.ending == Ending::Exited(OVER_MOST_BYTES) && content_type.is_pdf();
        let host = || at.host().clone();
        let refused = match status {
            Some(401 | 407) => return Err(login_wall(&at)),
            Some(429) => return Err(Failure::RateLimit { host: host() }),
            Some(status @ (404 | 410)) => {
                return Err(Failure::NothingThere {
                    host: host(),
                    status,
                });
            }
            Some(403) => ended.err(),
            _ if is_a_bigger_pdf => None,
            _ => {
                ended?;
                None
            }
        };
        let contents = if refused.is_some() {
            Contents::Html(self.body()?)
        } else if is_a_bigger_pdf {
            Contents::Pdf { is_whole: false }
        } else {
            content_type.contents(self.body()?)?
        };
        Ok(Answer {
            at,
            charset: content_type.charset,
            contents,
            refused,
        })
    }

    fn body(&self) -> Result<Vec<u8>, Failure> {
        match work::read(self.work, Path::new(PAGE), MOST_PAGE_BYTES_READ) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Vec::new()),
            read => read.map_err(local_error),
        }
    }

    fn extract(
        &mut self,
        html: Vec<u8>,
        at: &Link,
        charset: Option<&'static str>,
    ) -> Result<Result<Extracted, Failure>, Failure> {
        if html.is_empty() {
            return Ok(Ok(Extracted::default()));
        }
        let servers = self.capabilities.servers();
        let inside = Path::new(SERVERS_INSIDE);
        let node = self
            .capabilities
            .node()
            .unwrap_or_else(|| NODE_PROGRAM.into());
        let args = [inside.join(READER).into_os_string(), at.address().into()];
        let stage = Stage {
            args: args.into_iter().chain(charset.map(Into::into)).collect(),
            read_only: vec![
                ReadOnly {
                    from: node,
                    to: NODE_INSIDE.into(),
                },
                ReadOnly {
                    from: servers.join(READER),
                    to: inside.join(READER),
                },
                ReadOnly {
                    from: servers.join(PACKAGES),
                    to: inside.join(PACKAGES),
                },
            ],
            input: html,
            ..Stage::new(NODE_INSIDE, READER_LIMIT)
        };
        let ran = self.run(&stage)?;
        Ok(ran
            .ended_well(&stage, at.host(), NODE_PROGRAM)
            .and_then(|()| {
                serde_json::from_slice(&ran.output).map_err(|_| Failure::NoUsableAnswer {
                    host: at.host().clone(),
                    tool: NODE_PROGRAM,
                    code: 0,
                })
            })
            .map(|answer| Extracted::read(&answer, at)))
    }

    pub(crate) fn text_in(&mut self, html: Vec<u8>, at: &Link) -> Result<Option<Text>, Failure> {
        Ok(self.extract(html, at, Some(UTF_8))??.text)
    }

    pub(crate) fn tools(&self) -> BTreeMap<&'static str, Line> {
        self.capabilities.package_versions()
    }

    fn browse(&mut self, link: &Link, at: &Link) -> Result<Option<Extracted>, Failure> {
        let Some(chrome) = self.capabilities.chrome() else {
            return Ok(None);
        };
        let proxy = format!("--proxy-server={PROXY}");
        let user_agent = format!("--user-agent={}", curl::user_agent(link));
        let own = PathBuf::from(CHROMES_OWN_FILES);
        let stage = Stage {
            args: [
                "--headless",
                "--no-sandbox",
                "--dump-dom",
                &proxy,
                &user_agent,
                "--virtual-time-budget=10000",
                "--disable-background-networking",
                "--disable-component-update",
                "--disable-extensions",
                "--disable-features=AimEnabled,NetworkTimeServiceQuerying,PreconnectToSearch,SafeBrowsingHashPrefixRealTimeLookups",
                "--disable-gpu",
                "--disable-sync",
                "--no-first-run",
                "--component-updater=url-source=http://127.0.0.1:1/",
                "--gaia-url=http://127.0.0.1:1/",
                link.address(),
            ]
            .map(Into::into)
            .into(),
            read_only: if own.is_dir() {
                vec![ReadOnly {
                    from: own.clone(),
                    to: own,
                }]
            } else {
                Vec::new()
            },
            network: Some(Reach::AnyPublicHost),
            ..Stage::new(chrome, BROWSER_LIMIT)
        };
        let ran = self.run(&stage)?;
        if ran.ending != Ending::Exited(0) {
            return Ok(None);
        }
        Ok(self.extract(ran.output, at, Some(UTF_8))?.ok())
    }

    pub(crate) fn run(&mut self, stage: &Stage) -> Result<Ran, Failure> {
        let ran = self.runner.run(stage, self.work)?;
        for host in &ran.traffic.hosts {
            if !self.hosts.contains(host) {
                self.hosts.push(host.clone());
            }
        }
        Ok(ran)
    }
}

struct Answer {
    at: Link,
    charset: Option<&'static str>,
    contents: Contents,
    refused: Option<Failure>,
}

enum Contents {
    Html(Vec<u8>),
    Plain(String),
    Pdf { is_whole: bool },
}

struct ContentType {
    name: String,
    charset: Option<&'static str>,
}

impl ContentType {
    fn read(header: &str) -> Self {
        let header = header.to_ascii_lowercase();
        let mut parts = header.split(';').map(str::trim);
        let name = parts.next().unwrap_or_default().to_owned();
        let charset = parts
            .find_map(|part| part.strip_prefix("charset="))
            .map(|charset| charset.trim_matches(['"', '\'', ' ']))
            .and_then(|charset| CHARSETS.into_iter().find(|known| *known == charset));
        Self { name, charset }
    }

    fn is_pdf(&self) -> bool {
        self.name == "application/pdf"
    }

    fn contents(&self, body: Vec<u8>) -> Result<Contents, Failure> {
        let (family, form) = self.name.split_once('/').unwrap_or_default();
        let is_plain = family.is_empty() || family == "text" || form.ends_with("json");
        let file_type = match (family, form) {
            ("text", "html") | ("application", "xhtml+xml") => return Ok(Contents::Html(body)),
            _ if self.is_pdf() => return Ok(Contents::Pdf { is_whole: true }),
            (_, "octet-stream") | ("", _) if body.starts_with(b"%PDF-") => {
                return Ok(Contents::Pdf { is_whole: true });
            }
            ("", _) if body.trim_ascii_start().starts_with(b"<") => {
                return Ok(Contents::Html(body));
            }
            _ if is_plain && !body.contains(&0) => {
                return Ok(Contents::Plain(self.decoded(body)));
            }
            ("image", _) => "picture",
            ("video", _) => "video",
            ("audio", _) => "sound",
            ("application", "zip") => "zip",
            _ => "binary",
        };
        Err(Failure::UnreadableFile { file_type })
    }

    fn decoded(&self, body: Vec<u8>) -> String {
        if self
            .charset
            .is_some_and(|charset| WESTERN.contains(&charset))
        {
            return String::from_utf8(body).unwrap_or_else(|error| {
                error
                    .as_bytes()
                    .iter()
                    .map(|byte| char::from(*byte))
                    .collect()
            });
        }
        String::from_utf8_lossy(&body).into_owned()
    }
}

#[derive(Default)]
struct Extracted {
    title: Option<Line>,
    author: Option<Line>,
    published: Option<Line>,
    summary: Option<Text>,
    pdf: Option<Link>,
    text: Option<Text>,
    is_paper: bool,
    subscribers: bool,
    password: bool,
}

impl Extracted {
    fn read(answer: &Value, at: &Link) -> Self {
        let words = |name| answer.get(name).and_then(Value::as_str);
        let line = |name| words(name).and_then(Line::read);
        let cited = answer
            .pointer("/citation/citation_title/0")
            .and_then(Value::as_str)
            .and_then(Line::read);
        let says = |name| answer.get(name).and_then(Value::as_bool).unwrap_or(false);
        Self {
            is_paper: cited.is_some(),
            title: cited.or_else(|| line("title")),
            author: line("author"),
            published: line("published"),
            summary: words("abstract").and_then(Text::read),
            pdf: if let Place::Arxiv { .. } = at.place() {
                Some(at.clone())
            } else {
                words("pdf").and_then(|pdf| Link::parse(pdf).ok())
            },
            text: words("text").and_then(Text::read),
            subscribers: says("subscribers"),
            password: says("password"),
        }
    }

    fn characters(&self) -> usize {
        self.text.as_ref().map_or(0, Text::characters)
    }

    fn is_enough(&self) -> bool {
        self.tells_a_paper() || self.text.as_ref().is_some_and(is_long)
    }

    fn tells_a_paper(&self) -> bool {
        self.is_paper && (self.summary.is_some() || self.pdf.is_some())
    }
}

fn is_long(text: &Text) -> bool {
    text.characters() >= ENOUGH_CHARACTERS
}

pub(crate) fn decides(why: &Failure) -> bool {
    matches!(
        why,
        Failure::PrivateAddress { .. }
            | Failure::SandboxNotStarted { .. }
            | Failure::LocalError { .. }
            | Failure::NoSandboxHere { .. }
    )
}

pub(crate) fn if_had<T>(got: Result<T, Failure>) -> Result<Option<T>, Failure> {
    match got {
        Err(why) if decides(&why) => Err(why),
        got => Ok(got.ok()),
    }
}

fn bare(kind: Kind, text: Option<Text>, source: &'static str) -> Result<Page, Failure> {
    Ok(Page {
        kind,
        title: None,
        author: None,
        published: None,
        text: text.ok_or(Failure::NothingReadable)?,
        source,
        missing: Vec::new(),
        tools: BTreeMap::new(),
    })
}

fn login_wall(at: &Link) -> Failure {
    Failure::LoginWall {
        host: at.host().clone(),
    }
}

fn is_a_login(link: &Link) -> bool {
    let first_label = link.host().as_str().split('.').next().unwrap_or_default();
    let path = link
        .address()
        .split_once("://")
        .map_or("", |(_, rest)| rest)
        .split('?')
        .next()
        .unwrap_or_default();
    LOGIN_HOSTS.contains(&first_label)
        || path.split('/').skip(1).any(|segment| {
            let name = segment.split('.').next().unwrap_or_default();
            LOGIN_PATHS.contains(&name.to_ascii_lowercase().as_str())
        })
}
