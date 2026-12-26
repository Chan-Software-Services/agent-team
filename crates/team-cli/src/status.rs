use std::fmt::Write;
use std::path::Path;

use serde::Serialize;

use team_api::client::{Client, ClientError};
use team_api::wire::{Hello, LeaseAnchor, Status};
use team_model::error::{LeaseReason, TeamdReason};
use team_model::lease::Anchor;
use team_platform::Platform;

pub fn run(platform: &dyn Platform, json: bool) -> Result<String, ClientError> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let status = client.status()?;
    if json {
        return json_line(&client, &status);
    }
    Ok(lines(client.hello(), client.socket(), &status))
}

pub fn json_line(client: &Client, answer: &impl Serialize) -> Result<String, ClientError> {
    serde_json::to_string(answer)
        .map(|text| text + "\n")
        .map_err(|error| {
            ClientError::local(TeamdReason::TeamdAnswerUnreadable {
                socket: client.socket().to_owned(),
                problem: error.to_string(),
            })
        })
}

pub fn lines(hello: &Hello, socket: &Path, status: &Status) -> String {
    let serving = if status.serving {
        "serving"
    } else {
        "not serving"
    };
    let fenced = status.fenced.as_ref().map_or_else(
        || "no".to_owned(),
        |fenced| format!("since {}", fenced.since),
    );
    let head = status.ledger.chain_head.as_deref().map_or_else(
        || "no chain head".to_owned(),
        |head| format!("chain head {head}"),
    );
    let versions = if status.replay.versions.is_empty() {
        "no versions".to_owned()
    } else {
        let counts: Vec<String> = status
            .replay
            .versions
            .iter()
            .map(|(version, count)| format!("{version}: {count}"))
            .collect();
        format!("versions {}", counts.join(", "))
    };
    let schedule = match (&status.schedule.last_run, status.schedule.last_exit) {
        (None, _) => "never run".to_owned(),
        (Some(run), None) => format!("last run {run}, no exit known"),
        (Some(run), Some(exit)) => format!("last run {run}, exit {exit}"),
    };
    let mut text = String::new();
    let unextended = status.unextended.as_ref().map(|held| {
        (
            "anchor",
            ClientError::local(LeaseReason::LedgerNotExtending {
                anchor: anchor(&held.anchor),
                ledger: anchor(&held.ledger),
                stealing: false,
            })
            .to_string(),
        )
    });
    let rows = [
        (
            "teamd",
            format!(
                "{serving}, pid {} on {}, version {}, started {}",
                hello.pid, hello.machine, hello.version, status.started_at
            ),
        ),
        ("home", hello.team_home.display().to_string()),
        ("socket", socket.display().to_string()),
        ("fenced", fenced),
        ("ledger", format!("{} lines, {head}", status.ledger.lines)),
        (
            "replay",
            format!(
                "{} events, {} bad, {} chain breaks, {} unreadable, {versions}",
                status.replay.total,
                status.replay.bad,
                status.replay.breaks,
                status.replay.unreadable
            ),
        ),
        ("effects", format!("{} standing", status.effects.standing)),
        ("schedule", schedule),
    ];
    for (name, value) in rows.into_iter().chain(unextended) {
        let _infallible = writeln!(text, "{:9} {value}", format!("{name}:"));
    }
    text
}

fn anchor(wire: &LeaseAnchor) -> Anchor {
    Anchor {
        lines: wire.lines,
        head: wire.head.clone(),
    }
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use team_api::wire::{
        API_VERSION, EffectsStatus, Fenced, LedgerStatus, ReplayStatus, ScheduleStatus, Unextended,
    };

    use super::*;

    fn hello() -> Hello {
        Hello {
            api: API_VERSION,
            team_home: PathBuf::from("/records"),
            machine: "test-pc".to_owned(),
            pid: 7,
            started_at: "2026-12-02T10:00:00Z".to_owned(),
            version: "0.1.0".to_owned(),
        }
    }

    fn status() -> Status {
        Status {
            serving: true,
            fenced: None,
            ledger: LedgerStatus {
                lines: 3,
                chain_head: Some("ab12".to_owned()),
            },
            replay: ReplayStatus {
                total: 3,
                bad: 1,
                versions: [("1".to_owned(), 2), ("2".to_owned(), 1)]
                    .into_iter()
                    .collect(),
                breaks: 2,
                unreadable: 5,
            },
            effects: EffectsStatus { standing: 4 },
            schedule: ScheduleStatus {
                last_run: Some("2026-12-02T09:00:00Z".to_owned()),
                last_exit: Some(0),
            },
            started_at: "2026-12-02T10:00:00Z".to_owned(),
            unextended: None,
        }
    }

    #[test]
    fn lines_name_each_part_of_the_status_one_to_a_line() {
        assert_eq!(
            lines(
                &hello(),
                Path::new("/run/teamd-0123456789ab.sock"),
                &status()
            ),
            "\
teamd:    serving, pid 7 on test-pc, version 0.1.0, started 2026-12-02T10:00:00Z
home:     /records
socket:   /run/teamd-0123456789ab.sock
fenced:   no
ledger:   3 lines, chain head ab12
replay:   3 events, 1 bad, 2 chain breaks, 5 unreadable, versions 1: 2, 2: 1
effects:  4 standing
schedule: last run 2026-12-02T09:00:00Z, exit 0
"
        );
    }

    #[test]
    fn lines_say_a_fence_an_empty_ledger_and_a_schedule_never_run() {
        let mut status = status();
        status.serving = false;
        status.fenced = Some(Fenced {
            since: "2026-12-01T08:00:00Z".to_owned(),
        });
        status.ledger = LedgerStatus {
            lines: 0,
            chain_head: None,
        };
        status.replay = ReplayStatus {
            total: 0,
            bad: 0,
            versions: std::collections::BTreeMap::new(),
            breaks: 0,
            unreadable: 0,
        };
        status.schedule.last_run = None;
        let text = lines(&hello(), Path::new("/run/s.sock"), &status);
        for line in [
            "teamd:    not serving, pid 7",
            "fenced:   since 2026-12-01T08:00:00Z\n",
            "ledger:   0 lines, no chain head\n",
            "replay:   0 events, 0 bad, 0 chain breaks, 0 unreadable, no versions\n",
            "schedule: never run\n",
        ] {
            assert!(text.contains(line), "{line}: {text}");
        }
        status.schedule = ScheduleStatus {
            last_run: Some("2026-12-02T09:00:00Z".to_owned()),
            last_exit: None,
        };
        assert!(
            lines(&hello(), Path::new("/run/s.sock"), &status)
                .contains("schedule: last run 2026-12-02T09:00:00Z, no exit known\n")
        );
    }

    #[test]
    fn lines_say_appends_are_refused_while_the_ledger_does_not_extend_the_anchor() {
        let mut status = status();
        status.unextended = Some(Unextended {
            anchor: LeaseAnchor {
                lines: 5,
                head: "a".repeat(64),
            },
            ledger: LeaseAnchor {
                lines: 3,
                head: "b".repeat(64),
            },
        });
        assert!(
            lines(&hello(), Path::new("/run/s.sock"), &status).ends_with(
                "anchor:   the team home's ledger does not extend the lease's anchor (line 5, head aaaaaaaaaaaa): it has 3 lines, the last with head bbbbbbbbbbbb; pull the team home, or pass it with team lease take --accept-ledger on Daniel's terminal\n"
            )
        );
    }
}
