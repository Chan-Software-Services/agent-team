use std::time::Duration;

use team_fetch::failure::Failure;
use team_fetch::link::{Host, Link, Place};

use crate::hosts::Reach;
use crate::inside::PROXY;
use crate::stage::{Ran, Stage};

pub const NAME: &str = "curl";
pub const AS_CHROME: &str = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36";
pub const AS_ITSELF: &str = "link-fetcher/1";

#[must_use]
pub fn user_agent(link: &Link) -> &'static str {
    match link.place() {
        Place::Arxiv { .. } | Place::Doi | Place::Repository { .. } => AS_ITSELF,
        Place::Reel { .. } | Place::ReelShare | Place::Video { .. } | Place::Web => AS_CHROME,
    }
}

#[must_use]
pub fn stage<'a>(
    reach: Reach,
    limit: Duration,
    user_agent: &'a str,
    args: impl IntoIterator<Item = &'a str>,
) -> Stage {
    let common = [
        "-q",
        "--globoff",
        "--silent",
        "--show-error",
        "--proxy",
        PROXY,
        "--connect-timeout",
        "20",
        "--user-agent",
        user_agent,
    ];
    Stage {
        args: common.into_iter().chain(args).map(Into::into).collect(),
        network: Some(reach),
        ..Stage::new("/usr/bin/curl", limit)
    }
}

#[must_use]
pub fn followed(most_bytes: &str) -> [&str; 12] {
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
        most_bytes,
        "--cookie",
        "",
    ]
}

#[must_use]
pub fn answering<'a>(accept: &'a str, most_bytes: &'a str) -> [&'a str; 9] {
    [
        "--location",
        "--max-redirs",
        "5",
        "--proto",
        "=https",
        "--max-filesize",
        most_bytes,
        "--header",
        accept,
    ]
}

#[must_use]
pub fn redirect(reach: Reach, limit: Duration, user_agent: &str, link: &Link) -> Stage {
    stage(
        reach,
        limit,
        user_agent,
        [
            "--proto",
            "=https",
            "--output",
            "/dev/null",
            "--write-out",
            "%{http_code} %{redirect_url}",
            "--",
            link.address(),
        ],
    )
}

#[must_use]
pub fn refusal(status: u16, host: &Host) -> Option<Failure> {
    let host = host.clone();
    match status {
        401 | 407 => Some(Failure::LoginWall { host }),
        404 | 410 => Some(Failure::NothingThere { host, status }),
        429 => Some(Failure::RateLimit { host }),
        _ => None,
    }
}

pub fn redirected(ran: &Ran, stage: &Stage, link: &Link) -> Result<Option<Link>, Failure> {
    ran.ended_well(stage, link.host(), NAME)?;
    let answer = String::from_utf8_lossy(&ran.output);
    let (status, address) = answer.split_once(' ').unwrap_or_default();
    if let Some(refusal) = status.parse().ok().and_then(|it| refusal(it, link.host())) {
        return Err(refusal);
    }
    match Link::parse(address) {
        Err(why @ Failure::PrivateAddress { .. }) => Err(why),
        parsed => Ok(parsed.ok()),
    }
}
