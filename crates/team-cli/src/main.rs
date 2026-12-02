#![forbid(unsafe_code)]

pub mod mcp;
pub mod report;
pub mod sessions;
pub mod status;

use std::io::Write;
use std::process::ExitCode;

fn main() -> ExitCode {
    let _ignored = writeln!(std::io::stderr(), "team: not built yet");
    ExitCode::from(70)
}
