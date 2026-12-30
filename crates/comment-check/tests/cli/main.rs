#![cfg(test)]
#![cfg(unix)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

mod adr;
mod base;
mod baseline;
mod cannot_run;
mod command_line;
mod counting;
mod css;
mod directives;
mod fix;
mod list;
mod python;
mod script;
mod selection;
mod shell;
mod support;
mod vue;
mod width;
