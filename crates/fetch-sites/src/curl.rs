use std::time::Duration;

use crate::hosts::Reach;
use crate::inside::PROXY;
use crate::stage::Stage;

pub const NAME: &str = "curl";
pub const AS_CHROME: &str = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36";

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
