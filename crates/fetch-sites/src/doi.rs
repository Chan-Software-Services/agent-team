use std::time::Duration;

use serde_json::Value;
use team_fetch::failure::Failure;
use team_fetch::link::{Kind, Link};
use team_fetch::record::Missing;
use team_fetch::text::Line;

use crate::curl;
use crate::hosts::Reach;
use crate::page::{MOST_PAGE_BYTES, Page, Reader, ends_the_fetch, unless_it_ends};

const LIMIT: Duration = Duration::from_secs(60);
const NAME: &str = "doi.org";
const ACCEPT: &str = "Accept: application/vnd.citationstyles.csl+json";
const JATS_AS_HTML: [(&str, &str); 4] = [
    ("<jats:title", "<h2"),
    ("</jats:title", "</h2"),
    ("<jats:", "<"),
    ("</jats:", "</"),
];

pub(crate) fn read(reader: &mut Reader<'_>, doi: &Link) -> Result<Page, Failure> {
    let stage = curl::redirect(Reach::of(Kind::Paper), LIMIT, curl::user_agent(doi), doi);
    let ran = reader.run(&stage)?;
    let landing = match curl::redirected(&ran, &stage, doi)? {
        Some(landing) => reader.read(&landing),
        None => Err(Failure::NothingReadable),
    };
    match landing {
        Ok(page) if page.kind == Kind::Paper => Ok(page),
        Err(why) if ends_the_fetch(&why) => Err(why),
        landing => match unless_it_ends(registered(reader, doi))? {
            Some(page) => Ok(page),
            None => landing.and_then(Page::into_paper),
        },
    }
}

fn registered(reader: &mut Reader<'_>, doi: &Link) -> Result<Page, Failure> {
    let stage = curl::stage(
        Reach::of(Kind::Paper),
        LIMIT,
        curl::user_agent(doi),
        [
            "--location",
            "--max-redirs",
            "5",
            "--proto",
            "=https",
            "--max-filesize",
            MOST_PAGE_BYTES,
            "--fail",
            "--header",
            ACCEPT,
            "--",
            doi.address(),
        ],
    );
    let ran = reader.run(&stage)?;
    ran.ended_well(&stage, doi.host(), curl::NAME)?;
    let paper: Value = serde_json::from_slice(&ran.output).unwrap_or_default();
    let words = |name| paper.get(name).and_then(Value::as_str);
    let markup = JATS_AS_HTML.iter().fold(
        words("abstract").unwrap_or_default().to_owned(),
        |markup, (jats, html)| markup.replace(jats, html),
    );
    let text = reader.text_in(markup.into_bytes(), doi)?;
    Ok(Page {
        kind: Kind::Paper,
        title: words("title").and_then(Line::read),
        author: authors(&paper),
        published: issued(&paper),
        text: text.ok_or(Failure::NothingReadable)?,
        source: NAME,
        missing: vec![Missing::Body],
        tools: reader.tools(),
    })
}

fn authors(paper: &Value) -> Option<Line> {
    let names = paper
        .get("author")?
        .as_array()?
        .iter()
        .filter_map(|author| {
            let part = |name| author.get(name).and_then(Value::as_str);
            match (part("family"), part("given")) {
                (Some(family), Some(given)) => Some(format!("{family}, {given}")),
                (family, given) => family
                    .or_else(|| part("literal"))
                    .or_else(|| part("name"))
                    .or(given)
                    .map(str::to_owned),
            }
        });
    Line::read(&names.collect::<Vec<_>>().join("; "))
}

fn issued(paper: &Value) -> Option<Line> {
    let parts = paper.pointer("/issued/date-parts/0")?.as_array()?;
    let parts = parts.iter().map_while(Value::as_u64);
    let padded = parts.map(|part| format!("{part:02}"));
    Line::read(&padded.collect::<Vec<_>>().join("-"))
}
