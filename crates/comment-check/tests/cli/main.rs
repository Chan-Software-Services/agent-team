#![cfg(test)]
#![cfg(unix)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

mod baseline;
mod cannot_run;
mod command_line;
mod counting;
mod list;
mod selection;
mod support;
