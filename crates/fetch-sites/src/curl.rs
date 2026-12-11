use std::time::Duration;

use team_fetch::failure::Failure;
use team_fetch::link::{Link, Place};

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

pub fn redirected(ran: &Ran, stage: &Stage, link: &Link) -> Result<Option<Link>, Failure> {
    ran.ended_well(stage, link.host(), NAME)?;
    let host = || link.host().clone();
    let answer = String::from_utf8_lossy(&ran.output);
    let (status, address) = answer.split_once(' ').unwrap_or_default();
    match status.parse() {
        Ok(401 | 407) => return Err(Failure::LoginWall { host: host() }),
        Ok(429) => return Err(Failure::RateLimit { host: host() }),
        Ok(status @ (404 | 410)) => {
            return Err(Failure::NothingThere {
                host: host(),
                status,
            });
        }
        _ => {}
    }
    match Link::parse(address) {
        Err(why @ Failure::PrivateAddress { .. }) => Err(why),
        parsed => Ok(parsed.ok()),
    }
}
