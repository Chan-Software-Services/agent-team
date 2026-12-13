use std::path::PathBuf;
use std::time::Duration;

use super::{FileAction, Wait};

reasons! {
    LedgerReason {
        NewerSchema { line: usize, version: u64 }
            as { line, version }
            => "newer_schema", Unavailable, |formatter| {
            write!(
                formatter,
                "line {line} is schema version {version}, newer than this team-model's {}: build the current teamd",
                crate::upcast::CURRENT_VERSION
            )
        };
        UnreadableLine { line: usize, problem: String }
            as { line, problem }
            => "unreadable_line", Bug, |formatter| {
            write!(
                formatter,
                "line {line} does not read as an event: {problem}"
            )
        };
        NotAJsonObject(String) as (input) => "not_a_json_object", Refused, |formatter| {
            write!(formatter, "not a JSON object for the ledger: {input}")
        };
        NotOneJsonObject(String) as (input) => "not_one_json_object", Refused, |formatter| {
            write!(formatter, "not one JSON object for the ledger: {input}")
        };
        EventRefused(Vec<String>) as (problems) => "event_refused", Refused, |formatter| {
            write!(
                formatter,
                "refusing a ledger event: {}",
                problems.join("; ")
            )
        };
        LifecycleRefused(Vec<String>) as (problems) => "lifecycle_refused", Refused, |formatter| {
            write!(
                formatter,
                "refusing a ledger event: lifecycle: {}",
                problems.join("; ")
            )
        };
        LedgerLockHeld(Option<Duration>) as (waited) => "ledger_lock_held", Conflict, |formatter| {
            match waited {
                Some(wait) => write!(
                    formatter,
                    "could not take the ledger's lock within {}",
                    Wait(*wait)
                ),
                None => formatter.write_str("could not take the ledger's lock"),
            }
        };
        LedgerLockOutwaited(Option<Duration>) as (waited) => "ledger_lock_outwaited", Unavailable, |formatter| {
            match waited {
                Some(wait) => write!(
                    formatter,
                    "could not take the ledger's lock within {}",
                    Wait(*wait)
                ),
                None => formatter.write_str("could not take the ledger's lock"),
            }
        };
        CallerGone => "caller_gone", Conflict, |formatter| {
            formatter.write_str("the caller hung up before the ledger's lock was taken, so nothing was appended")
        };
        LedgerTorn(u64) as (byte) => "ledger_torn", Bug, |formatter| {
            write!(
                formatter,
                "the ledger's last line is torn at byte {byte}: nothing is appended until teamd starts again (teamd service stop, then teamd service start), which cuts the line and keeps its bytes"
            )
        };
        LedgerUnwritable { action: FileAction, path: PathBuf, cause: String }
            as { action, path, cause }
            => "ledger_unwritable", Unavailable, |formatter| {
            write!(
                formatter,
                "could not append the event to the ledger under its lock: could not {action} {}: {cause}",
                path.display()
            )
        };
        EventsPastTheLedger { after: u64, lines: u64 }
            as { after, lines }
            => "events_past_the_ledger", Refused, |formatter| {
            write!(
                formatter,
                "the ledger has {lines} lines, so there is no line {after} to stream after"
            )
        };
        WriterStopped => "writer_stopped", Bug, |formatter| {
            formatter.write_str("the ledger writer stopped")
        };
    }
}
