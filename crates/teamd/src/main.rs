#![forbid(unsafe_code)]

use std::io::Write;
use std::process::ExitCode;

fn main() -> ExitCode {
    let mut stderr = std::io::stderr();
    let _ = writeln!(
        stderr,
        "usage: teamd ledger append|check|check-contract|check-lifecycle|fold, or teamd generate contract|lifecycle"
    );
    ExitCode::from(2)
}
