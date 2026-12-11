use std::time::Duration;

use team_fetch::link::{Link, Place};

use crate::hosts::Reach;
use crate::inside::PROXY;
use crate::stage::Stage;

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
