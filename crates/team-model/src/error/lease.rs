use std::path::PathBuf;
use std::time::Duration;

use super::Age;
use super::STEAL_ACCEPTING;
use super::Short;
use super::Wait;
use crate::lease::Anchor;
use crate::lease::NotHolding;

reasons! {
    LeaseReason {
        MachineFenced { machine: String, since: String }
            as { machine, since }
            => "machine_fenced", Refused, |formatter| {
            write!(
                formatter,
                "{machine} is fenced since {since}: teamd appends nothing until a take clears the fence"
            )
        };
        AppendWithoutLease { machine: String, why: NotHolding }
            as { machine, why }
            => "append_without_lease", Refused, |formatter| {
            match why {
                NotHolding::Elsewhere { holder } => write!(
                    formatter,
                    "{machine} does not hold the lease: its lease record names {holder}; teamd appends nothing here until team-resume takes the lease on {machine}"
                ),
                NotHolding::Released => write!(
                    formatter,
                    "{machine} released the lease: teamd appends nothing here until team-resume, or team lease take, takes it again"
                ),
                NotHolding::Unreadable(path) => write!(
                    formatter,
                    "{machine} cannot tell whether it holds the lease: {} cannot be read, and teamd appends nothing while it cannot; if its text is damaged, team lease take writes it again, and if the file itself cannot be read, make it readable first",
                    path.display()
                ),
                NotHolding::Unnamed => formatter
                    .write_str("this machine has a lease record and no team name, so teamd cannot tell whether it holds the lease; write its name with: echo <name> > ~/.config/agent-team/machine"),
                NotHolding::NeverTaken => write!(
                    formatter,
                    "{machine} has never taken the lease, and origin holds one: teamd appends nothing here until team-resume takes it"
                ),
            }
        };
        LeaseMalformed { tip: String } as { tip } => "lease_malformed", Refused, |formatter| {
            write!(
                formatter,
                "origin's lease branch at {} holds no lease: lease.json is missing or malformed",
                Short(tip)
            )
        };
        LeaseHeld { holder: String, epoch: u64, age_minutes: Option<i64>, unchanged_minutes: i64, accepting: bool }
            as { holder, epoch, age_minutes, unchanged_minutes, accepting }
            => "lease_held", Conflict, |formatter| {
            write!(
                formatter,
                "the lease is held by {holder} (epoch {epoch}), fresh: renewed {}, seen unchanged here for {unchanged_minutes} minutes; release it there first (team lease release, or a handoff), or steal it with {} in your own terminal",
                Age(*age_minutes),
                if *accepting {
                    STEAL_ACCEPTING
                } else {
                    "team lease take --steal"
                }
            )
        };
        StealMistyped { typed: String, holder: String }
            as { typed, holder }
            => "steal_mistyped", Refused, |formatter| {
            write!(
                formatter,
                "'{typed}' is not the holder's name, {holder}; nothing stolen"
            )
        };
        StealNoTerminal(String) as (tty) => "steal_no_terminal", Refused, |formatter| {
            write!(
                formatter,
                "no terminal to confirm the steal on ({tty}); steal only from your own terminal"
            )
        };
        AcceptNoTerminal(String) as (tty) => "accept_no_terminal", Refused, |formatter| {
            write!(
                formatter,
                "no terminal to confirm the ledger on ({tty}); accept it only from your own terminal"
            )
        };
        AssistantRefused(String) as (does) => "assistant_refused", Refused, |formatter| {
            write!(
                formatter,
                "an assistant session {does}: that is the coordinator's; send it your message"
            )
        };
        LeaseUnconfirmed(String) as (cause) => "lease_unconfirmed", Unavailable, |formatter| {
            write!(
                formatter,
                "{cause}; showing the last known lease, unconfirmed"
            )
        };
        LeaseNoRemote(PathBuf) as (home) => "lease_no_remote", Refused, |formatter| {
            write!(
                formatter,
                "the team home {} has no git remote origin, where the lease lives",
                home.display()
            )
        };
        LeaseFenced { machine: String, why: String }
            as { machine, why }
            => "lease_fenced", Refused, |formatter| {
            write!(formatter, "{machine} is {why}; team lease take clears it")
        };
        LeaseReleased { holder: Option<String>, epoch: u64 }
            as { holder, epoch }
            => "lease_released", Refused, |formatter| {
            write!(
                formatter,
                "the lease is released (last held by {}, epoch {epoch}); take it with team lease take",
                holder.as_deref().unwrap_or("nobody")
            )
        };
        LeaseHeldElsewhere { machine: String, holder: String, epoch: u64, age_minutes: Option<i64>, was_mine: bool }
            as { machine, holder, epoch, age_minutes, was_mine }
            => "lease_held_elsewhere", Refused, |formatter| {
            write!(
                formatter,
                "{machine} {} the lease: {holder} holds it (epoch {epoch}, renewed {})",
                if *was_mine {
                    "no longer holds"
                } else {
                    "does not hold"
                },
                Age(*age_minutes)
            )
        };
        LeaseUnrecorded { machine: String, epoch: u64 }
            as { machine, epoch }
            => "lease_unrecorded", Refused, |formatter| {
            write!(
                formatter,
                "the lease names {machine} at epoch {epoch}, but this machine has no record of taking it; run team lease take to take it again"
            )
        };
        LeaseEpochUnwritten { machine: String, epoch: u64, written: u64 }
            as { machine, epoch, written }
            => "lease_epoch_unwritten", Refused, |formatter| {
            write!(
                formatter,
                "the lease names {machine} at epoch {epoch}, but this machine last wrote epoch {written}; run team lease take to take it again"
            )
        };
        LeaseLostFenced { machine: String, seen: String, outcome: String }
            as { machine, seen, outcome }
            => "lease_lost_fenced", Refused, |formatter| {
            write!(
                formatter,
                "{machine} no longer holds the lease: {seen}; fenced {machine}: {outcome}; team lease take clears the fence"
            )
        };
        AnchorNotExtended { commit: String, line: u64 }
            as { commit, line }
            => "anchor_not_extended", Refused, |formatter| {
            write!(
                formatter,
                "the ledger at {} does not extend the lease's anchor, line {line}",
                Short(commit)
            )
        };
        LedgerNotExtending { anchor: Anchor, ledger: Anchor, stealing: bool }
            as { anchor, ledger, stealing }
            => "ledger_not_extending", Refused, |formatter| {
            write!(
                formatter,
                "the team home's ledger does not extend the lease's anchor (line {}, head {}): it has {} lines, the last with head {}; pull the team home, or pass it with {} on Daniel's terminal",
                anchor.lines,
                Short(&anchor.head),
                ledger.lines,
                Short(&ledger.head),
                if *stealing {
                    STEAL_ACCEPTING
                } else {
                    "team lease take --accept-ledger"
                }
            )
        };
        AcceptLedgerMiscount { typed: String, lines: u64 }
            as { typed, lines }
            => "accept_ledger_miscount", Refused, |formatter| {
            write!(
                formatter,
                "'{typed}' is not the ledger's line count, {lines}; nothing taken"
            )
        };
        GithubUnreachable { reason: String, what: String }
            as { reason, what }
            => "github_unreachable", Unavailable, |formatter| {
            write!(formatter, "GitHub is unreachable ({reason}); {what}")
        };
        RecordsLoginRefused { reason: String, what: String }
            as { reason, what }
            => "records_login_refused", Refused, |formatter| {
            write!(
                formatter,
                "the records login was refused ({reason}); {what}; team-doctor names what to fix"
            )
        };
        LeaseMoved { attempts: u32, last: String }
            as { attempts, last }
            => "lease_moved", Unavailable, |formatter| {
            write!(
                formatter,
                "the lease moved under each of {attempts} attempts (last: {last}); nothing changed"
            )
        };
        LeaseLockHeld { path: PathBuf, wait: Duration }
            as { path, wait }
            => "lease_lock_held", Unavailable, |formatter| {
            write!(
                formatter,
                "another lease command has held {} for {}; try again",
                path.display(),
                Wait(*wait)
            )
        };
        LeaseRefusalFenced { machine: String, why: String, does: String }
            as { machine, why, does }
            => "lease_refusal_fenced", Refused, |formatter| {
            write!(formatter, "{machine} is {why}: a fenced machine {does}")
        };
        LeaseRefusalLost { machine: String, holder: String, state: String, epoch: u64, does: String }
            as { machine, holder, state, epoch, does }
            => "lease_refusal_lost", Refused, |formatter| {
            write!(
                formatter,
                "{machine} no longer holds the lease: origin names {holder} ({state}, epoch {epoch}): a machine that lost the lease {does}"
            )
        };
        LeaseRefusalUnread { machine: String, cause: String, does: String, remedy: String }
            as { machine, cause, does, remedy }
            => "lease_refusal_unread", Refused, |formatter| {
            write!(
                formatter,
                "{machine} cannot tell whether it still holds the lease ({cause}), and until it can it {does} {remedy}"
            )
        };
        NotLeaseHolder { machine: String, does: String }
            as { machine, does }
            => "not_lease_holder", Refused, |formatter| {
            write!(
                formatter,
                "{machine} does not hold the lease: a machine that does not hold it {does}"
            )
        };
        LeaseHeldStale { holder: String, epoch: u64, age_minutes: Option<i64>, unchanged_minutes: i64, accepting: bool }
            as { holder, epoch, age_minutes, unchanged_minutes, accepting }
            => "lease_held_stale", Refused, |formatter| {
            write!(
                formatter,
                "the lease is held by {holder} (epoch {epoch}), stale: renewed {}, seen unchanged here for {unchanged_minutes} minutes; release it there first (team lease release, or a handoff), or steal it with {} in your own terminal",
                Age(*age_minutes),
                if *accepting {
                    STEAL_ACCEPTING
                } else {
                    "team lease take --steal"
                }
            )
        };
    }
}
