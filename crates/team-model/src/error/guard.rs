use crate::authority::Principal;
use crate::authority::Verb;

reasons! {
    GuardReason {
        VerbNotGranted { principal: Principal, verb: Verb }
            as { principal, verb }
            => "verb_not_granted", Refused, |formatter| {
            write!(formatter, "{principal} may not call {verb}")
        };
        OfflineHold { clock: String, assistant: bool }
            as { clock, assistant }
            => "offline_hold", Refused, |formatter| {
            write!(
                formatter,
                "GitHub is unreachable (since {clock}); the team is holding: {}",
                if *assistant {
                    "keep talking with Daniel, and touch no GitHub (no gh, gh-axi or git push) until your Bash calls stop being held."
                } else {
                    "commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait."
                }
            )
        };
        GuardHomeless { machine: String, homeless: String }
            as { machine, homeless }
            => "guard_homeless", Refused, |formatter| {
            write!(
                formatter,
                "team guard fence cannot tell whether {machine} holds the lease, since {homeless}; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
            )
        };
        GuardLeaseUnread { machine: String, cause: String, blocked: bool }
            as { machine, cause, blocked }
            => "guard_lease_unread", Refused, |formatter| {
            write!(
                formatter,
                "team guard fence cannot read the lease ({cause}), so it cannot tell whether {machine} still holds it; a guard that cannot decide refuses, so {}",
                if *blocked {
                    "report it as BLOCKED and do not reach it another way."
                } else {
                    "wait for GitHub to answer and do not reach it another way."
                }
            )
        };
    }
}
