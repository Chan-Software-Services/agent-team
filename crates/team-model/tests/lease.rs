#![cfg(test)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    clippy::string_slice,
    reason = "a test fails loudly on a fixture it cannot build"
)]

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use proptest::prelude::*;
use serde_json::{Value, json};
use team_model::error::{Class, Error, GuardReason, Reason};
use team_model::lease::{
    ANSWERS, ARCHIVES, ASSISTANT_POSTS, ASSISTANT_PUSHES, Act, Anchor, Ask, COORDINATOR_PUSHES,
    Call, Check, Event, FENCED_PUSHES, FenceInput, Fenced, Holding, Judged, Kind, Lease, LeaseView,
    LocalLease, LocalRecords, NotHolding, Offline, Outcome, POSTS, Probe, Reading, Role, Seen,
    State, Status, TABLE, TTL_MINUTES, Time, Typed, Unread, Verdict, WAITS, accept_ledger,
    accept_ledger_ask, anchor, append_refusal, decide, fence_verdict, observe, release, renew,
    steal, steal_accepting, table_row, take,
};
use team_model::zone::Shown;

static PARIS: LazyLock<Shown> = LazyLock::new(|| Shown::named("Europe/Paris").expect("a zone"));

const ME: &str = "box";
const OTHER: &str = "mac";
const NOW: &str = "2026-12-04T12:00:00Z";
const COMMIT: &str = "0123456789abcdef0123456789abcdef01234567";
const BASE: &[u8] = b"{\"seq\":1}\n{\"seq\":2}\n";

fn time(text: &str) -> Time {
    Time::parse(text).unwrap_or_else(|| panic!("not a time: {text}"))
}

fn now() -> Time {
    time(NOW)
}

fn minutes_ago(minutes: i64) -> String {
    Time::from_seconds(now().seconds() - minutes * 60).iso()
}

fn held(holder: &str, epoch: u64, renewed_minutes_ago: i64) -> Lease {
    Lease {
        holder: Some(holder.to_owned()),
        epoch,
        state: State::Held,
        taken_at: Some(minutes_ago(renewed_minutes_ago + 10)),
        renewed_at: Some(minutes_ago(renewed_minutes_ago)),
        ttl_minutes: TTL_MINUTES,
        stolen_from: None,
        anchor: None,
    }
}

fn released_by(holder: &str, epoch: u64) -> Lease {
    Lease {
        state: State::Released,
        ..held(holder, epoch, 5)
    }
}

fn record(holder: &str, epoch: u64, state: State) -> LocalLease {
    LocalLease {
        commit: COMMIT.to_owned(),
        holder: Some(holder.to_owned()),
        epoch,
        state,
        taken_at: Some(minutes_ago(15)),
        written_at: minutes_ago(5),
    }
}

fn fenced_at(epoch: u64) -> Fenced {
    Fenced {
        since: minutes_ago(2),
        holder: Some(OTHER.to_owned()),
        epoch: Some(epoch),
    }
}

fn seen(lease: Lease, written: Option<LocalLease>) -> Seen {
    Seen {
        machine: ME.to_owned(),
        now: now(),
        lease,
        unchanged_seconds: 0,
        written,
        fenced: None,
    }
}

fn unrenewed(minutes: i64, seen: Seen) -> Seen {
    Seen {
        unchanged_seconds: minutes * 60,
        ..seen
    }
}

fn mine(epoch: u64) -> Seen {
    seen(held(ME, epoch, 5), Some(record(ME, epoch, State::Held)))
}

fn grown() -> Vec<u8> {
    [BASE, b"{\"seq\":3}\n"].concat()
}

fn rewritten() -> Vec<u8> {
    b"{\"seq\":9}\n{\"seq\":8}\n{\"seq\":7}\n".to_vec()
}

fn written(result: &Result<Outcome, Error>) -> (&Lease, &str, &str) {
    match result {
        Ok(Outcome::Write {
            lease,
            message,
            done,
            ..
        }) => (lease, message, done),
        other => panic!("not a write: {other:?}"),
    }
}

fn refusal(result: &Result<Outcome, Error>) -> (Class, String) {
    match result {
        Err(error) => (error.class, error.to_string()),
        Ok(outcome) => panic!("not a refusal: {outcome:?}"),
    }
}
#[test]
fn a_lease_from_team_lease_parses_and_serializes_back_byte_for_byte() {
    let text = r#"{"holder":"box","epoch":7,"state":"held","taken_at":"2026-12-04T11:00:00Z","renewed_at":"2026-12-04T11:30:00Z","ttl_minutes":60,"stolen_from":null}"#;
    let lease = Lease::parse(COMMIT, text.as_bytes()).expect("today's lease parses");
    assert_eq!(lease.holder.as_deref(), Some(ME));
    assert_eq!(lease.anchor, None);
    assert_eq!(serde_json::to_string(&lease).expect("serializes"), text);
    let stolen = r#"{"holder":"mac","epoch":8,"state":"released","taken_at":"2026-12-04T11:00:00Z","renewed_at":null,"ttl_minutes":60,"stolen_from":"box"}"#;
    let lease = Lease::parse(COMMIT, stolen.as_bytes()).expect("a stolen released lease parses");
    assert_eq!(serde_json::to_string(&lease).expect("serializes"), stolen);
}

#[test]
fn the_released_lease_is_lease_at_s_empty_tip_shape() {
    assert_eq!(
        serde_json::to_string(&Lease::released()).expect("serializes"),
        r#"{"holder":null,"epoch":0,"state":"released","taken_at":null,"renewed_at":null,"ttl_minutes":60,"stolen_from":null}"#
    );
}

#[test]
fn a_malformed_lease_is_refused_with_lease_at_s_words() {
    let good = json!({"holder": ME, "epoch": 1, "state": "held", "taken_at": NOW, "renewed_at": NOW, "ttl_minutes": 60, "stolen_from": null});
    let with = |key: &str, value: Value| {
        let mut lease = good.clone();
        lease[key] = value;
        lease.to_string()
    };
    for text in [
        with("holder", Value::Null),
        with("taken_at", json!("yesterday")),
        with("renewed_at", json!("2026-13-01T00:00:00Z")),
        with("renewed_at", json!("2026-02-31T10:00:00Z")),
        with("taken_at", json!("2026-12-04T12:00:60Z")),
        with("state", json!("lost")),
        with("epoch", json!("one")),
        "[]".to_owned(),
        "not json".to_owned(),
        String::new(),
    ] {
        let error = Lease::parse(COMMIT, text.as_bytes()).expect_err(&text);
        assert_eq!(error.class, Class::Refused, "{text}");
        assert_eq!(
            error.to_string(),
            "origin's lease branch at 0123456789ab holds no lease: lease.json is missing or malformed"
        );
    }
}

#[test]
fn the_local_lease_record_round_trips_team_lease_s_shape() {
    let text = r#"{"commit":"0123456789abcdef0123456789abcdef01234567","holder":"box","epoch":3,"state":"held","taken_at":"2026-12-04T11:45:00Z","written_at":"2026-12-04T11:55:00Z"}"#;
    let reading: Reading<LocalLease> = Reading::of(Some(text.as_bytes()));
    let parsed = reading.read().expect("today's record parses");
    assert_eq!(parsed, &record(ME, 3, State::Held));
    assert_eq!(serde_json::to_string(parsed).expect("serializes"), text);
    assert_eq!(
        LocalLease::of(&held(ME, 3, 5), COMMIT, now()),
        LocalLease {
            written_at: NOW.to_owned(),
            ..record(ME, 3, State::Held)
        }
    );
    assert_eq!(Reading::<LocalLease>::of(None), Reading::Absent);
    assert_eq!(
        Reading::<LocalLease>::of(Some(b"{\"commit\":1}")),
        Reading::Unreadable
    );
    assert_eq!(Reading::<LocalLease>::of(Some(b"[]")), Reading::Unreadable);
}

#[test]
fn the_probe_s_lease_is_optional_and_an_unreachable_probe_has_no_tip() {
    let today = r#"{"checked_at":"2026-12-04T12:00:00Z","reachable":true,"tip":"0123456789abcdef0123456789abcdef01234567"}"#;
    let probe = Reading::<Probe>::of(Some(today.as_bytes()));
    let probe = probe.read().expect("today's probe parses");
    assert_eq!(probe.lease, None);
    assert_eq!(probe.unchanged_seconds, 0, "an older build's probe");
    assert_eq!(probe.tip.as_deref(), Some(COMMIT));
    let null = r#"{"checked_at":"2026-12-04T12:00:00Z","reachable":true,"tip":"0123456789abcdef0123456789abcdef01234567","lease":null,"unchanged_seconds":0}"#;
    assert_eq!(
        Reading::<Probe>::of(Some(null.as_bytes())).read(),
        Some(probe)
    );
    assert_eq!(serde_json::to_string(probe).expect("serializes"), null);
    let with_lease = Probe {
        lease: Some(held(ME, 3, 5)),
        unchanged_seconds: 240,
        ..probe.clone()
    };
    let text = serde_json::to_string(&with_lease).expect("serializes");
    assert_eq!(
        Reading::<Probe>::of(Some(text.as_bytes())).read(),
        Some(&with_lease)
    );
    let unreachable = Probe {
        checked_at: NOW.to_owned(),
        reachable: false,
        tip: None,
        lease: None,
        unchanged_seconds: 0,
    };
    assert_eq!(
        serde_json::to_string(&unreachable).expect("serializes"),
        r#"{"checked_at":"2026-12-04T12:00:00Z","reachable":false,"lease":null,"unchanged_seconds":0}"#
    );
    assert_eq!(
        Reading::<Probe>::of(Some(
            br#"{"checked_at":"2026-12-04T12:00:00Z","reachable":false}"#
        ))
        .read(),
        Some(&unreachable)
    );
}

fn read_at(seconds: i64, tip: Option<&str>) -> Probe {
    Probe {
        checked_at: Time::from_seconds(now().seconds() + seconds).iso(),
        reachable: true,
        tip: tip.map(str::to_owned),
        lease: None,
        unchanged_seconds: 0,
    }
}

#[test]
fn a_probe_counts_how_long_this_machine_has_seen_the_same_tip() {
    let previous = Probe {
        unchanged_seconds: 600,
        ..read_at(0, Some(COMMIT))
    };
    let counted = |next: Probe| next.counted_from(Some(&previous)).unchanged_seconds;
    let hours = 8 * 3600;
    assert_eq!(
        [0, 60, 180, 181, hours, -60, -hours]
            .map(|seconds| counted(read_at(seconds, Some(COMMIT)))),
        [600, 660, 780, 780, 780, 600, 600],
        "a reading adds the time since the one before, 180 seconds at most and never less than 0"
    );
    assert_eq!(counted(read_at(60, Some("another"))), 0);
    assert_eq!(counted(read_at(60, None)), 0);
    assert_eq!(
        counted(Probe {
            reachable: false,
            ..read_at(60, Some(COMMIT))
        }),
        600,
        "an outage leaves the count still"
    );
    assert_eq!(
        read_at(60, Some(COMMIT))
            .counted_from(None)
            .unchanged_seconds,
        0
    );
    let undated = Probe {
        checked_at: "a while ago".to_owned(),
        ..previous.clone()
    };
    assert_eq!(
        read_at(60, Some(COMMIT))
            .counted_from(Some(&undated))
            .unchanged_seconds,
        0
    );
    let absent = read_at(0, None);
    assert_eq!(
        read_at(60, None)
            .counted_from(Some(&absent))
            .unchanged_seconds,
        0,
        "no lease is not an unchanged one"
    );
}

#[test]
fn the_fenced_and_offline_files_read_as_today_with_the_file_time_for_a_missing_since() {
    let mtime = time("2026-12-04T10:00:00Z");
    let text = r#"{"since":"2026-12-04T11:00:00Z","holder":"mac","epoch":4}"#;
    let fenced = Fenced::read(text.as_bytes(), mtime);
    assert_eq!(
        fenced,
        Fenced {
            since: "2026-12-04T11:00:00Z".to_owned(),
            holder: Some(OTHER.to_owned()),
            epoch: Some(4),
        }
    );
    assert_eq!(serde_json::to_string(&fenced).expect("serializes"), text);
    assert_eq!(
        Fenced::read(b"", mtime),
        Fenced {
            since: "2026-12-04T10:00:00Z".to_owned(),
            holder: None,
            epoch: None,
        }
    );
    assert_eq!(
        Fenced::read(br#"{"since":5,"holder":7,"epoch":"4"}"#, mtime),
        Fenced {
            since: "2026-12-04T10:00:00Z".to_owned(),
            holder: None,
            epoch: None,
        }
    );
    let offline = r#"{"since":"2026-12-04T11:30:00Z"}"#;
    assert_eq!(
        serde_json::to_string(&Offline::read(offline.as_bytes(), mtime)).expect("serializes"),
        offline
    );
    assert_eq!(
        Offline::read(b"{", mtime).since,
        "2026-12-04T10:00:00Z".to_owned()
    );
}

#[test]
fn the_view_is_status_s_json() {
    let mut view_seen = unrenewed(
        75,
        seen(held(OTHER, 5, 90), Some(record(ME, 4, State::Held))),
    );
    view_seen.fenced = Some(fenced_at(5));
    let offline = Offline {
        since: minutes_ago(1),
    };
    let view = LeaseView::of(&view_seen, Some(&offline), true);
    assert_eq!(
        serde_json::to_value(&view).expect("serializes"),
        json!({
            "holder": OTHER, "epoch": 5, "state": "held",
            "taken_at": minutes_ago(100), "renewed_at": minutes_ago(90),
            "ttl_minutes": 60, "stolen_from": null,
            "stale": true, "age_minutes": 90, "unchanged_minutes": 75, "mine": false, "lost": true,
            "fenced": minutes_ago(2), "offline_since": minutes_ago(1), "confirmed": true
        })
    );
    let free = LeaseView::of(
        &unrenewed(75, seen(released_by(OTHER, 5), None)),
        None,
        true,
    );
    assert_eq!((free.stale, free.unchanged_minutes), (false, None));
}

#[test]
fn the_local_records_give_the_last_known_lease_unconfirmed() {
    let probe = Probe {
        checked_at: minutes_ago(3),
        reachable: true,
        tip: Some(COMMIT.to_owned()),
        lease: Some(held(OTHER, 5, 90)),
        unchanged_seconds: 61 * 60,
    };
    let records = LocalRecords {
        record: Some(serde_json::to_vec(&record(ME, 4, State::Held)).expect("serializes")),
        probe: Some(serde_json::to_vec(&probe).expect("serializes")),
        fenced: Some((
            serde_json::to_vec(&fenced_at(5)).expect("serializes"),
            now(),
        )),
        offline: Some((b"{}".to_vec(), time("2026-12-04T11:59:00Z"))),
    };
    let mut expected_seen = unrenewed(
        61,
        seen(held(OTHER, 5, 90), Some(record(ME, 4, State::Held))),
    );
    expected_seen.fenced = Some(fenced_at(5));
    let offline = Offline {
        since: minutes_ago(1),
    };
    assert_eq!(
        records.last_known(ME, now()),
        LeaseView::of(&expected_seen, Some(&offline), false)
    );
    assert_eq!(
        records.seen(ME, now(), held(ME, 6, 1)),
        Seen {
            lease: held(ME, 6, 1),
            ..expected_seen
        }
    );
    assert_eq!(records.offline(), Some(offline));
    for probe in [None, Some(b"{".to_vec())] {
        let bare = LocalRecords {
            probe,
            ..LocalRecords::default()
        };
        assert_eq!(
            bare.last_known(ME, now()),
            LeaseView::of(&seen(Lease::released(), None), None, false)
        );
    }
}

#[test]
fn take_of_a_released_lease_raises_the_epoch_unless_this_machine_held_it_last() {
    let result = take(&seen(released_by(OTHER, 4), None), BASE);
    let (lease, message, done) = written(&result);
    assert_eq!(
        (lease.epoch, lease.holder.as_deref(), lease.state),
        (5, Some(ME), State::Held)
    );
    assert_eq!(lease.taken_at.as_deref(), Some(NOW));
    assert_eq!(message, "lease: box take, epoch 5");
    assert_eq!(done, "box holds the lease, epoch 5");
    let result = take(&seen(released_by(ME, 4), None), BASE);
    assert_eq!(written(&result).0.epoch, 4);
    let result = take(&seen(Lease::released(), None), b"");
    assert_eq!(written(&result).0.epoch, 1);
}

#[test]
fn take_of_its_own_lease_renews_it_at_the_same_epoch() {
    let before = mine(3);
    let result = take(&before, BASE);
    let (lease, _, done) = written(&result);
    assert_eq!(lease.epoch, 3);
    assert_eq!(lease.taken_at, before.lease.taken_at);
    assert_eq!(lease.renewed_at.as_deref(), Some(NOW));
    assert_eq!(done, "box holds the lease, epoch 3");
}

#[test]
fn take_of_a_lease_held_elsewhere_is_retried_when_fresh_and_refused_when_stale() {
    let fresh = take(&seen(held(OTHER, 4, 5), None), BASE);
    assert_eq!(
        refusal(&fresh),
        (
            Class::Conflict,
            "the lease is held by mac (epoch 4), fresh: renewed 5 minutes ago, seen unchanged here for 0 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal in your own terminal".to_owned()
        )
    );
    let stale = take(&unrenewed(61, seen(held(OTHER, 4, 5), None)), BASE);
    assert_eq!(
        refusal(&stale),
        (
            Class::Refused,
            "the lease is held by mac (epoch 4), stale: renewed 5 minutes ago, seen unchanged here for 61 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal in your own terminal".to_owned()
        )
    );
    assert_eq!(Kind::of(&fresh), Kind::Retry);
    assert_eq!(Kind::of(&stale), Kind::Refuse);
}

#[test]
fn a_held_lease_is_stale_by_this_machine_s_count_whatever_its_stamp_says() {
    for renewed in [-480, -8, 0, 5, 90, 1440] {
        for holder in [ME, OTHER] {
            let counted = |seconds: i64| Seen {
                unchanged_seconds: seconds,
                ..seen(held(holder, 4, renewed), None)
            };
            assert_eq!(
                [0, 3600, 3601].map(|seconds| counted(seconds).stale()),
                [false, false, true],
                "renewed {renewed} minutes ago by {holder}"
            );
        }
    }
    assert!(
        !unrenewed(90, seen(released_by(OTHER, 4), None)).stale(),
        "only a held lease is stale"
    );
}

#[test]
fn a_lease_stamped_ahead_shows_the_stamp_and_this_machine_s_count() {
    let ahead = seen(held(OTHER, 4, -480), None);
    assert_eq!(
        refusal(&take(&ahead, BASE)),
        (
            Class::Conflict,
            "the lease is held by mac (epoch 4), fresh: renewed 480 minutes ahead of this machine's clock, seen unchanged here for 0 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal in your own terminal".to_owned()
        )
    );
    assert_eq!(
        refusal(&renew(&ahead)).1,
        "box does not hold the lease: mac holds it (epoch 4, renewed 480 minutes ahead of this machine's clock)"
    );
    assert_eq!(
        Ask::steal(&unrenewed(75, ahead)).prompt(),
        "The lease: holder: mac, epoch 4, renewed 2026-12-04T20:00:00Z (480 minutes ahead of this machine's clock, seen unchanged here for 75 minutes, stale).\nType the holder's name to steal the lease: "
    );
}

#[test]
fn take_refuses_a_ledger_that_does_not_extend_the_anchor() {
    let mut lease = released_by(OTHER, 4);
    lease.anchor = Some(Anchor::of(BASE));
    let anchor = Anchor::of(BASE);
    let ledger = Anchor::of(&rewritten());
    assert_eq!(
        refusal(&take(&seen(lease.clone(), None), &rewritten())),
        (
            Class::Refused,
            format!(
                "the team home's ledger does not extend the lease's anchor (line 2, head {}): it has 3 lines, the last with head {}; pull the team home, or pass it with team lease take --accept-ledger on Daniel's terminal",
                &anchor.head[..12],
                &ledger.head[..12]
            )
        )
    );
    let result = take(&seen(lease, None), &grown());
    assert_eq!(
        written(&result).0.anchor,
        Some(Anchor::of(BASE)),
        "take carries the anchor over"
    );
}

#[test]
fn steal_asks_then_takes_the_typed_holder_s_lease() {
    let before = seen(held(OTHER, 4, 5), None);
    let asked = Ask::steal(&before);
    assert_eq!(
        asked.prompt(),
        format!(
            "The lease: holder: mac, epoch 4, renewed {} (5 minutes ago, seen unchanged here for 0 minutes, fresh).\nType the holder's name to steal the lease: ",
            minutes_ago(5)
        )
    );
    assert!(matches!(&asked, Ask::Steal { holder, .. } if holder == OTHER));
    assert_eq!(steal(&before, BASE, None), Ok(Outcome::Ask(asked)));
    let typed = Typed {
        shown: OTHER.to_owned(),
        typed: OTHER.to_owned(),
    };
    let result = steal(&before, BASE, Some(&typed));
    let (lease, message, done) = written(&result);
    assert_eq!(
        (
            lease.epoch,
            lease.stolen_from.as_deref(),
            lease.holder.as_deref()
        ),
        (5, Some(OTHER), Some(ME))
    );
    assert_eq!(message, "lease: box steal from mac, epoch 5");
    assert_eq!(done, "box holds the lease, epoch 5, stolen from mac");
}

#[test]
fn a_mistyped_steal_is_refused() {
    let before = seen(held(OTHER, 4, 90), None);
    let typed = Typed {
        shown: OTHER.to_owned(),
        typed: "mca".to_owned(),
    };
    assert_eq!(
        refusal(&steal(&before, BASE, Some(&typed))),
        (
            Class::Refused,
            "'mca' is not the holder's name, mac; nothing stolen".to_owned()
        )
    );
}

#[test]
fn a_steal_whose_holder_changed_since_the_prompt_asks_again() {
    let before = seen(held("pi", 6, 5), None);
    let typed = Typed {
        shown: OTHER.to_owned(),
        typed: OTHER.to_owned(),
    };
    let result = steal(&before, BASE, Some(&typed));
    assert_eq!(result, Ok(Outcome::Ask(Ask::steal(&before))));
    assert!(
        Ask::steal(&before)
            .prompt()
            .starts_with("The lease: holder: pi, epoch 6")
    );
}

fn typing(shown: &str, typed: &str) -> Typed {
    Typed {
        shown: shown.to_owned(),
        typed: typed.to_owned(),
    }
}

fn held_off_the_anchor(holder: &str, epoch: u64, minutes: i64) -> Seen {
    let mut lease = held(holder, epoch, minutes);
    lease.anchor = Some(Anchor::of(BASE));
    seen(lease, None)
}

#[test]
fn a_steal_that_accepts_the_ledger_asks_for_the_holder_then_the_count_and_writes_on_both() {
    let before = held_off_the_anchor(OTHER, 4, 90);
    let ledger = rewritten();
    let holder = typing(OTHER, OTHER);
    assert_eq!(
        steal_accepting(&before, &ledger, None, None),
        Ok(Outcome::Ask(Ask::steal(&before)))
    );
    assert_eq!(
        steal_accepting(&before, &ledger, None, Some("3")),
        Ok(Outcome::Ask(Ask::steal(&before))),
        "a count alone never takes another machine's lease"
    );
    assert_eq!(
        steal_accepting(&before, &ledger, Some(&holder), None),
        Ok(Outcome::Ask(Ask::accept_ledger(&before, &ledger)))
    );
    match steal_accepting(&before, &ledger, Some(&holder), Some("3")) {
        Ok(Outcome::Write {
            lease,
            message,
            done,
            accepted: Some(accepted),
        }) => {
            assert_eq!(
                lease,
                Lease {
                    holder: Some(ME.to_owned()),
                    epoch: 5,
                    state: State::Held,
                    taken_at: Some(NOW.to_owned()),
                    renewed_at: Some(NOW.to_owned()),
                    ttl_minutes: TTL_MINUTES,
                    stolen_from: Some(OTHER.to_owned()),
                    anchor: Some(Anchor::of(&ledger)),
                }
            );
            assert_eq!(
                message,
                "lease: box steal from mac, epoch 5, accepting the ledger at line 3"
            );
            assert_eq!(
                done,
                "box holds the lease, epoch 5, stolen from mac, accepting the ledger at line 3"
            );
            assert_eq!(
                serde_json::to_value(accepted).expect("serializes"),
                json!({
                    "machine": ME, "epoch": 5,
                    "anchor": {"lines": 2, "head": Anchor::of(BASE).head},
                    "ledger": {"lines": 3, "head": Anchor::of(&ledger).head}
                })
            );
        }
        other => panic!("not an accepting write: {other:?}"),
    }
}

#[test]
fn a_steal_that_accepts_the_ledger_writes_nothing_on_a_wrong_name_or_count() {
    let before = held_off_the_anchor(OTHER, 4, 90);
    let ledger = rewritten();
    for lines in [None, Some("3")] {
        assert_eq!(
            refusal(&steal_accepting(
                &before,
                &ledger,
                Some(&typing(OTHER, "mca")),
                lines
            )),
            (
                Class::Refused,
                "'mca' is not the holder's name, mac; nothing stolen".to_owned()
            )
        );
    }
    let holder = typing(OTHER, OTHER);
    for (typed, why) in [
        ("2", "the anchor's count"),
        ("", "an empty answer"),
        ("3 ", "a count with a trailing space"),
    ] {
        assert_eq!(
            refusal(&steal_accepting(
                &before,
                &ledger,
                Some(&holder),
                Some(typed)
            )),
            (
                Class::Refused,
                format!("'{typed}' is not the ledger's line count, 3; nothing taken")
            ),
            "{why}"
        );
    }
    let mut grew = ledger;
    grew.extend_from_slice(b"{\"seq\":4}\n");
    assert_eq!(
        refusal(&steal_accepting(&before, &grew, Some(&holder), Some("3"))).1,
        "'3' is not the ledger's line count, 4; nothing taken",
        "a ledger that grew since the prompt"
    );
}

#[test]
fn a_steal_that_accepts_the_ledger_asks_again_for_a_holder_that_changed() {
    let before = held_off_the_anchor("pi", 6, 5);
    for lines in [None, Some("3")] {
        assert_eq!(
            steal_accepting(&before, &rewritten(), Some(&typing(OTHER, OTHER)), lines),
            Ok(Outcome::Ask(Ask::steal(&before)))
        );
    }
}

#[test]
fn a_steal_that_accepts_the_ledger_is_an_accept_when_no_other_machine_holds_the_lease() {
    let ledger = rewritten();
    let mut free = released_by(OTHER, 4);
    free.anchor = Some(Anchor::of(BASE));
    let mut own = mine(3);
    own.lease.anchor = Some(Anchor::of(BASE));
    let gone = typing(OTHER, OTHER);
    for before in [seen(free, None), own] {
        for holder in [None, Some(&gone)] {
            assert_eq!(
                steal_accepting(&before, &ledger, holder, None),
                accept_ledger_ask(&before, &ledger)
            );
            for typed in ["3", "2"] {
                assert_eq!(
                    steal_accepting(&before, &ledger, holder, Some(typed)),
                    accept_ledger(&before, &ledger, typed)
                );
            }
        }
    }
}

#[test]
fn each_flag_alone_names_both_when_the_other_is_needed_too() {
    let before = unrenewed(90, held_off_the_anchor(OTHER, 4, 90));
    let ledger = rewritten();
    assert_eq!(
        refusal(&steal(&before, &ledger, None)),
        (
            Class::Refused,
            format!(
                "the team home's ledger does not extend the lease's anchor (line 2, head {}): it has 3 lines, the last with head {}; pull the team home, or pass it with team lease take --steal --accept-ledger on Daniel's terminal",
                &Anchor::of(BASE).head[..12],
                &Anchor::of(&ledger).head[..12]
            )
        )
    );
    assert_eq!(
        refusal(&accept_ledger(&before, &ledger, "3")),
        (
            Class::Refused,
            "the lease is held by mac (epoch 4), stale: renewed 90 minutes ago, seen unchanged here for 90 minutes; release it there first (team lease release, or a handoff), or steal it with team lease take --steal --accept-ledger in your own terminal".to_owned()
        )
    );
    let mut free = released_by(OTHER, 4);
    free.anchor = Some(Anchor::of(BASE));
    let free = seen(free, None);
    assert_eq!(
        steal(&free, &ledger, None),
        take(&free, &ledger),
        "a steal with no other holder is a plain take"
    );
}

#[test]
fn renew_renews_its_own_lease_and_refuses_another_s() {
    let result = renew(&mine(3));
    let (lease, message, done) = written(&result);
    assert_eq!((lease.epoch, lease.renewed_at.as_deref()), (3, Some(NOW)));
    assert_eq!(message, "lease: box renew, epoch 3");
    assert_eq!(done, "box renewed the lease, epoch 3");
    assert_eq!(
        refusal(&renew(&seen(held(OTHER, 4, 5), None))),
        (
            Class::Refused,
            "box does not hold the lease: mac holds it (epoch 4, renewed 5 minutes ago)".to_owned()
        )
    );
    assert_eq!(
        refusal(&renew(&seen(held(ME, 4, 5), None))),
        (
            Class::Refused,
            "the lease names box at epoch 4, but this machine has no record of taking it; run team lease take to take it again".to_owned()
        )
    );
    let mut fenced = mine(3);
    fenced.fenced = Some(fenced_at(4));
    assert_eq!(
        refusal(&renew(&fenced)),
        (
            Class::Refused,
            format!(
                "box is fenced since {} (holder seen mac, epoch 4); team lease take clears it",
                minutes_ago(2)
            )
        )
    );
}

#[test]
fn renew_of_a_lost_lease_fences_this_machine() {
    let lost = seen(held(OTHER, 4, 5), Some(record(ME, 3, State::Held)));
    match renew(&lost) {
        Ok(Outcome::Fence { fenced, seen }) => {
            assert_eq!(seen, "mac holds it (epoch 4)");
            assert_eq!(
                fenced,
                Fenced {
                    since: NOW.to_owned(),
                    holder: Some(OTHER.to_owned()),
                    epoch: Some(4),
                }
            );
        }
        other => panic!("not a fence: {other:?}"),
    }
    let released = seen(released_by(OTHER, 4), Some(record(ME, 3, State::Held)));
    match renew(&released) {
        Ok(Outcome::Fence { seen, .. }) => assert_eq!(seen, "mac released it (epoch 4)"),
        other => panic!("not a fence: {other:?}"),
    }
}

#[test]
fn every_read_of_a_lost_lease_that_writes_nothing_fences_this_machine() {
    let lost = seen(held(OTHER, 4, 5), Some(record(ME, 3, State::Held)));
    let stale = unrenewed(
        90,
        seen(held(OTHER, 4, 90), Some(record(ME, 3, State::Held))),
    );
    let released = seen(released_by(OTHER, 4), Some(record(ME, 3, State::Held)));
    let mut anchored = released_by(OTHER, 4);
    anchored.anchor = Some(Anchor::of(BASE));
    let off_anchor = seen(anchored, Some(record(ME, 3, State::Held)));
    let mistyped = Typed {
        shown: OTHER.to_owned(),
        typed: "mca".to_owned(),
    };
    let fences = [
        ("a take retried while the holder drains", take(&lost, BASE)),
        ("a take refused as stale", take(&stale, BASE)),
        ("a take off the anchor", take(&off_anchor, &rewritten())),
        ("a mistyped steal", steal(&lost, BASE, Some(&mistyped))),
        (
            "a steal off the anchor",
            steal(&off_anchor, &rewritten(), None),
        ),
        ("a release of another's lease", release(&lost, None)),
        ("a release already released", release(&released, None)),
        ("an anchored release", release(&lost, Some((COMMIT, BASE)))),
        ("an accept retried", accept_ledger(&lost, BASE, "2")),
        ("a miscounted accept", accept_ledger(&released, BASE, "9")),
        (
            "a mistyped accepting steal",
            steal_accepting(&lost, BASE, Some(&mistyped), None),
        ),
        (
            "a miscounted accepting steal",
            steal_accepting(&lost, BASE, Some(&typing(OTHER, OTHER)), Some("9")),
        ),
        ("a check", observe(&lost)),
    ];
    for (read, result) in fences {
        match result {
            Ok(Outcome::Fence { fenced, .. }) => {
                assert_eq!(fenced.epoch, Some(4), "{read}");
                assert_eq!(fenced.holder.as_deref(), Some(OTHER), "{read}");
            }
            other => panic!("{read} did not fence: {other:?}"),
        }
    }
    let prompts = [
        (
            "a steal's prompt",
            steal(&lost, BASE, None),
            Ask::steal(&lost),
        ),
        (
            "an accept's prompt",
            accept_ledger_ask(&lost, BASE),
            Ask::accept_ledger(&lost, BASE),
        ),
        (
            "an accepting steal's first prompt",
            steal_accepting(&lost, BASE, None, None),
            Ask::steal(&lost),
        ),
        (
            "an accepting steal's second prompt",
            steal_accepting(&lost, BASE, Some(&typing(OTHER, OTHER)), None),
            Ask::accept_ledger(&lost, BASE),
        ),
    ];
    for (read, result, asked) in prompts {
        match result {
            Ok(Outcome::FenceAndAsk { fenced, ask, .. }) => {
                assert_eq!(fenced.epoch, Some(4), "{read}");
                assert_eq!(fenced.holder.as_deref(), Some(OTHER), "{read}");
                assert_eq!(ask, asked, "{read} still asks");
            }
            other => panic!("{read} did not fence and ask: {other:?}"),
        }
    }
    let typed = Typed {
        shown: OTHER.to_owned(),
        typed: OTHER.to_owned(),
    };
    assert_eq!(written(&steal(&lost, BASE, Some(&typed))).0.epoch, 5);
    assert_eq!(written(&take(&released, BASE)).0.epoch, 5);
    assert_eq!(
        written(&accept_ledger(&released, BASE, "2")).0.epoch,
        5,
        "a lost machine may still take a released lease"
    );
}
#[test]
fn release_releases_its_own_lease_and_says_an_already_released_one() {
    let result = release(&mine(3), None);
    let (lease, message, done) = written(&result);
    assert_eq!((lease.state, lease.epoch), (State::Released, 3));
    assert_eq!(message, "lease: box release, epoch 3");
    assert_eq!(done, "box released the lease, epoch 3");
    let result = release(&mine(3), Some((COMMIT, BASE)));
    let (lease, message, done) = written(&result);
    assert_eq!(lease.anchor, Some(Anchor::of(BASE)));
    assert_eq!(message, "lease: box release, epoch 3, line 2");
    assert_eq!(done, "box released the lease, epoch 3, anchored at line 2");
    assert_eq!(
        release(&seen(released_by(OTHER, 4), None), None),
        Ok(Outcome::Nothing(
            "the lease is already released (last held by mac, epoch 4)".to_owned()
        ))
    );
    assert_eq!(
        release(&seen(Lease::released(), None), None),
        Ok(Outcome::Nothing(
            "the lease is already released (never taken)".to_owned()
        ))
    );
}

#[test]
fn anchor_says_an_unchanged_anchor_moves_forward_and_refuses_backwards() {
    let mut at_base = mine(3);
    at_base.lease.anchor = Some(Anchor::of(BASE));
    assert_eq!(
        anchor(&at_base, COMMIT, BASE),
        Ok(Outcome::Nothing(
            "the lease is already anchored at line 2".to_owned()
        ))
    );
    let result = anchor(&at_base, COMMIT, &grown());
    let (lease, message, done) = written(&result);
    assert_eq!(lease.anchor, Some(Anchor::of(&grown())));
    assert_eq!(lease.renewed_at.as_deref(), Some(NOW));
    assert_eq!(message, "lease: box anchor, epoch 3, line 3");
    assert_eq!(done, "box anchored the lease at line 3, epoch 3");
    let mut at_grown = mine(3);
    at_grown.lease.anchor = Some(Anchor::of(&grown()));
    for ledger in [BASE.to_vec(), rewritten()] {
        assert_eq!(
            refusal(&anchor(&at_grown, COMMIT, &ledger)),
            (
                Class::Refused,
                "the ledger at 0123456789ab does not extend the lease's anchor, line 3".to_owned()
            )
        );
    }
    assert_eq!(
        anchor(&mine(3), COMMIT, b""),
        Ok(Outcome::Nothing(
            "the lease is already anchored at line 0".to_owned()
        ))
    );
}

#[test]
fn the_accept_prompt_says_whether_the_ledger_extends_the_anchor() {
    let mut lease = held(OTHER, 4, 90);
    lease.anchor = Some(Anchor::of(BASE));
    let before = seen(lease, None);
    let ledger = grown();
    let head = &Anchor::of(BASE).head[..12];
    let holder = typing(OTHER, OTHER);
    let steal = steal_accepting(&before, &ledger, Some(&holder), None);
    let Ok(Outcome::Ask(ask)) = steal else {
        panic!("the steal did not ask for the count: {steal:?}");
    };
    assert_eq!(
        ask.prompt(),
        format!(
            "The team home's ledger has 3 lines and extends the lease's anchor (line 2, head {head}).\nType its line count to accept it as the team's record: "
        )
    );
    assert_eq!(
        Ask::accept_ledger(&before, &rewritten()).prompt(),
        format!(
            "The team home's ledger has 3 lines and does not extend the lease's anchor (line 2, head {head}).\nType its line count to accept it as the team's record: "
        )
    );
}

#[test]
fn accept_ledger_takes_the_lease_at_the_typed_count_and_refuses_a_wrong_one() {
    let mut lease = released_by(OTHER, 4);
    lease.anchor = Some(Anchor::of(BASE));
    let before = seen(lease, None);
    let ledger = rewritten();
    assert_eq!(
        Ask::accept_ledger(&before, &ledger).prompt(),
        format!(
            "The team home's ledger has 3 lines and does not extend the lease's anchor (line 2, head {}).\nType its line count to accept it as the team's record: ",
            &Anchor::of(BASE).head[..12]
        )
    );
    assert_eq!(
        accept_ledger_ask(&before, &ledger),
        Ok(Outcome::Ask(Ask::accept_ledger(&before, &ledger)))
    );
    let result = accept_ledger(&before, &ledger, "3");
    match &result {
        Ok(Outcome::Write {
            lease,
            message,
            done,
            accepted: Some(accepted),
        }) => {
            assert_eq!(
                (lease.epoch, lease.anchor.clone()),
                (5, Some(Anchor::of(&ledger)))
            );
            assert_eq!(
                message,
                "lease: box take, epoch 5, accepting the ledger at line 3"
            );
            assert_eq!(
                done,
                "box holds the lease, epoch 5, accepting the ledger at line 3"
            );
            assert_eq!(
                serde_json::to_value(accepted).expect("serializes"),
                json!({
                    "machine": ME, "epoch": 5,
                    "anchor": {"lines": 2, "head": Anchor::of(BASE).head},
                    "ledger": {"lines": 3, "head": Anchor::of(&ledger).head}
                })
            );
        }
        other => panic!("not an accepting write: {other:?}"),
    }
    assert_eq!(
        refusal(&accept_ledger(&before, &ledger, "2")),
        (
            Class::Refused,
            "'2' is not the ledger's line count, 3; nothing taken".to_owned()
        )
    );
    let mut own = mine(3);
    own.lease.anchor = Some(Anchor::of(BASE));
    let result = accept_ledger(&own, &ledger, "3");
    let (lease, _, _) = written(&result);
    assert_eq!(
        (lease.epoch, lease.anchor.clone()),
        (3, Some(Anchor::of(&ledger)))
    );
}

#[test]
fn the_anchor_is_the_whole_line_count_and_the_last_whole_line_s_hash() {
    let empty = Anchor::of(b"");
    assert_eq!(empty, Anchor::unanchored());
    assert!(empty.extends(b""));
    assert!(empty.extends(BASE));
    let one = Anchor::of(b"{\"seq\":1}\n");
    assert_eq!(one.lines, 1);
    assert_eq!(one.head, team_model::chain::sha256_hex(b"{\"seq\":1}"));
    assert!(one.extends(b"{\"seq\":1}\n"));
    assert!(one.extends(BASE));
    assert!(!one.extends(b""));
    let torn = Anchor::of(b"{\"seq\":1}\n{\"seq\":2");
    assert_eq!(torn, one, "a torn last line is not a line");
    assert!(one.extends(b"{\"seq\":1}\n{\"seq\":2"));
    let base = Anchor::of(BASE);
    assert_eq!(base.lines, 2);
    assert!(base.extends(BASE));
    assert!(base.extends(&grown()));
    assert!(!base.extends(b"{\"seq\":1}\n"));
    assert!(!base.extends(b"{\"seq\":1}\n{\"seq\":2"));
    assert!(!base.extends(b"{\"seq\":1}\n{\"seq\":7}\n{\"seq\":3}\n"));
    assert!(!Anchor::of(&grown()).extends(&rewritten()));
    assert!(
        base.extends(b"{\"seq\":0}\n{\"seq\":2}\n"),
        "only the anchor's own line is compared"
    );
}

fn configs() -> Vec<Seen> {
    let mut leases = vec![Lease::released()];
    for holder in [ME, OTHER] {
        for renewed in [5, 90, -480] {
            for anchored in [false, true] {
                for state in [State::Held, State::Released] {
                    let mut lease = held(holder, 3, renewed);
                    lease.state = state;
                    lease.anchor = anchored.then(|| Anchor::of(BASE));
                    leases.push(lease);
                }
            }
        }
    }
    let records = [
        None,
        Some(record(ME, 3, State::Held)),
        Some(record(ME, 2, State::Held)),
        Some(record(ME, 3, State::Released)),
        Some(record(OTHER, 3, State::Held)),
    ];
    let mut configs = Vec::new();
    for lease in &leases {
        for written in &records {
            for fenced in [None, Some(fenced_at(3))] {
                for unchanged_seconds in [0, 90 * 60] {
                    configs.push(Seen {
                        fenced: fenced.clone(),
                        unchanged_seconds,
                        ..seen(lease.clone(), written.clone())
                    });
                }
            }
        }
    }
    configs
}

fn ledgers() -> Vec<Vec<u8>> {
    vec![Vec::new(), BASE.to_vec(), grown(), rewritten()]
}

fn step(before: &Seen, ledger: &[u8], event: Event) -> (usize, Seen) {
    let status = Status::of(before, ledger);
    let (index, row) =
        table_row(status, event).unwrap_or_else(|| panic!("no row for {event:?} at {status:?}"));
    let result = decide(before, ledger, COMMIT, event);
    assert_eq!(
        Kind::of(&result),
        row.kind,
        "row {index} for {event:?} at {status:?}: {result:?}"
    );
    let after = before.after(&result, COMMIT);
    let after_status = Status::of(&after, ledger);
    assert!(
        row.to.admits(status, after_status),
        "row {index} for {event:?} at {status:?} left {after_status:?}"
    );
    assert!(
        after.lease.epoch >= before.lease.epoch,
        "{event:?} lowered the epoch: {result:?}"
    );
    if row.kind == Kind::Write {
        assert_eq!(after.written_epoch(), Some(after.lease.epoch));
    }
    (index, after)
}

#[test]
fn every_decision_follows_its_table_row_and_every_row_is_reached() {
    let mut reached = BTreeSet::new();
    for before in configs() {
        for ledger in ledgers() {
            for event in Event::ALL {
                reached.insert(step(&before, &ledger, *event).0);
            }
        }
    }
    let unreached: Vec<usize> = (0..TABLE.len())
        .filter(|at| !reached.contains(at))
        .collect();
    assert!(unreached.is_empty(), "rows never reached: {unreached:?}");
}

#[test]
fn every_status_and_event_has_a_row() {
    let holdings = [
        Holding::Released,
        Holding::Mine,
        Holding::MineUnrecorded,
        Holding::OtherFresh,
        Holding::OtherStale,
    ];
    for holding in holdings {
        for bits in 0..16_u8 {
            let status = Status {
                holding,
                lost: bits & 1 != 0,
                fenced: bits & 2 != 0,
                extends: bits & 4 != 0,
                at_anchor: bits & 8 != 0,
            };
            for event in Event::ALL {
                assert!(
                    table_row(status, *event).is_some(),
                    "no row for {event:?} at {status:?}"
                );
            }
        }
    }
}

#[derive(Debug, Clone)]
enum Step {
    Mine(Event),
    OtherTakes,
    OtherReleases,
    OtherRenews,
    Tick(i64),
    Append,
    Rewrite,
}

fn steps() -> impl Strategy<Value = Step> {
    prop_oneof![
        4 => prop::sample::select(Event::ALL.to_vec()).prop_map(Step::Mine),
        1 => Just(Step::OtherTakes),
        1 => Just(Step::OtherReleases),
        1 => Just(Step::OtherRenews),
        1 => (-600_i64..120).prop_map(Step::Tick),
        1 => Just(Step::Append),
        1 => Just(Step::Rewrite),
    ]
}

fn other_takes(lease: &Lease, at: Time) -> Lease {
    let epoch = if lease.holder.as_deref() == Some(OTHER) && lease.state == State::Held {
        lease.epoch
    } else {
        lease.epoch.saturating_add(1)
    };
    Lease {
        holder: Some(OTHER.to_owned()),
        epoch,
        state: State::Held,
        taken_at: Some(at.iso()),
        renewed_at: Some(at.iso()),
        ttl_minutes: TTL_MINUTES,
        stolen_from: None,
        anchor: lease.anchor.clone(),
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(400))]

    #[test]
    fn sequences_of_decisions_never_leave_the_table_nor_lower_the_epoch(
        start in prop::sample::select(configs()),
        sequence in prop::collection::vec(steps(), 1..40),
    ) {
        let mut current = start;
        let mut ledger = BASE.to_vec();
        let mut rewrites = 0_u32;
        for next in sequence {
            let epoch = current.lease.epoch;
            match next {
                Step::Mine(event) => current = step(&current, &ledger, event).1,
                Step::OtherTakes => {
                    current.lease = other_takes(&current.lease, current.now);
                    current.unchanged_seconds = 0;
                }
                Step::OtherReleases => {
                    if current.lease.holder.as_deref() == Some(OTHER) {
                        current.lease.state = State::Released;
                        current.unchanged_seconds = 0;
                    }
                }
                Step::OtherRenews => {
                    if current.lease.holder.as_deref() == Some(OTHER)
                        && current.lease.state == State::Held
                    {
                        current.lease.renewed_at = Some(current.now.iso());
                        current.unchanged_seconds = 0;
                    }
                }
                Step::Tick(minutes) => {
                    current.now = Time::from_seconds(current.now.seconds() + minutes * 60);
                    current.unchanged_seconds += minutes.max(0) * 60;
                }
                Step::Append => ledger.extend_from_slice(b"{\"seq\":0}\n"),
                Step::Rewrite => {
                    rewrites += 1;
                    ledger = format!("{{\"rewrite\":{rewrites}}}\n").into_bytes();
                }
            }
            prop_assert!(current.lease.epoch >= epoch);
        }
    }
}

const STATE: &str = "/state";

struct Fixture {
    machine: Option<&'static str>,
    homeless: Option<&'static str>,
    fenced: Option<Fenced>,
    offline: Option<Offline>,
    record: Reading<LocalLease>,
    probe: Reading<Probe>,
    now: Time,
}

fn probed(lease: Option<Lease>) -> Fixture {
    Fixture {
        machine: Some(ME),
        homeless: None,
        fenced: None,
        offline: None,
        record: Reading::Read(record(ME, 3, State::Held)),
        probe: Reading::Read(Probe {
            checked_at: Time::from_seconds(now().seconds() - 30).iso(),
            reachable: true,
            tip: Some("fedcba9876543210fedcba9876543210fedcba98".to_owned()),
            lease,
            unchanged_seconds: 0,
        }),
        now: now(),
    }
}

fn holding() -> Fixture {
    probed(Some(held(ME, 3, 5)))
}

fn lost() -> Fixture {
    probed(Some(held(OTHER, 4, 5)))
}

fn fenced() -> Fixture {
    Fixture {
        fenced: Some(fenced_at(4)),
        ..holding()
    }
}

fn offline() -> Fixture {
    Fixture {
        offline: Some(Offline {
            since: "2026-12-04T09:41:00Z".to_owned(),
        }),
        ..holding()
    }
}

fn judge(fixture: &Fixture, role: Role, call: Call<'_>) -> Judged {
    let input = FenceInput {
        machine: fixture.machine,
        homeless: fixture.homeless,
        state_dir: Path::new(STATE),
        fenced: fixture.fenced.as_ref(),
        offline: fixture.offline.as_ref(),
        record: &fixture.record,
        probe: &fixture.probe,
        now: fixture.now,
        zone: &PARIS,
    };
    fence_verdict(&input, role, call)
}

fn refused(judged: &Judged) -> (&str, String) {
    match &judged.verdict {
        Verdict::Refuse { at, reason } => {
            assert_eq!(reason.class, Class::Refused);
            (at.as_str(), reason.to_string())
        }
        other @ (Verdict::Pass | Verdict::CannotDecide { .. }) => {
            panic!("not a refusal: {other:?}")
        }
    }
}

fn undecided(judged: &Judged) -> (&Unread, String) {
    match &judged.verdict {
        Verdict::CannotDecide { at, cause, reason } => {
            assert_eq!(*at, Check::Lease);
            (cause, reason.to_string())
        }
        other @ (Verdict::Pass | Verdict::Refuse { .. }) => {
            panic!("not a cannot-decide: {other:?}")
        }
    }
}

fn lost_words(does: &str) -> String {
    format!(
        "box no longer holds the lease: origin names mac (held, epoch 4): a machine that lost the lease {does}"
    )
}

fn fenced_words(does: &str) -> String {
    format!(
        "box is fenced since {} (holder seen mac, epoch 4): a fenced machine {does}",
        minutes_ago(2)
    )
}

const HOLDING: &str = "GitHub is unreachable (since 10:41); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait.";
const ASSISTANT_HOLDING: &str = "GitHub is unreachable (since 10:41); the team is holding: keep talking with Daniel, and touch no GitHub (no gh, gh-axi or git push) until your Bash calls stop being held.";

#[test]
fn a_worker_s_push_is_refused_only_when_fenced_or_offline() {
    let judged = judge(&holding(), Role::Worker, Call::Bash(&[Act::Push]));
    assert_eq!(judged.verdict, Verdict::Pass);
    assert_eq!(judged.checks, vec![Check::Fence, Check::Offline]);
    assert_eq!(
        judge(&lost(), Role::Worker, Call::Bash(&[Act::Push])).verdict,
        Verdict::Pass
    );
    let judged = judge(&fenced(), Role::Worker, Call::Bash(&[Act::Push, Act::Gh]));
    assert_eq!(
        refused(&judged),
        ("fence:push", fenced_words(FENCED_PUSHES))
    );
    assert_eq!(judged.checks, vec![Check::Fence]);
    assert_eq!(
        judge(&fenced(), Role::Worker, Call::Bash(&[Act::Gh])).verdict,
        Verdict::Pass
    );
    for (acts, row) in [
        (&[Act::Gh][..], "offline:gh"),
        (&[Act::CiWait][..], "offline:ci-wait"),
        (&[Act::Wait, Act::Gh][..], "offline:gh"),
        (&[Act::Gh, Act::Push][..], "offline:push"),
    ] {
        let judged = judge(&offline(), Role::Worker, Call::Bash(acts));
        assert_eq!(refused(&judged), (row, HOLDING.to_owned()), "{acts:?}");
    }
    let judged = judge(&lost(), Role::Worker, Call::Bash(&[Act::TeamWrite]));
    assert_eq!(judged.verdict, Verdict::Pass);
    assert_eq!(judged.checks, Vec::<Check>::new());
}

#[test]
fn a_post_from_a_machine_that_lost_the_lease_is_refused_for_every_role() {
    for role in [Role::Worker, Role::Coordinator] {
        let judged = judge(&lost(), role, Call::DoorPost);
        assert_eq!(refused(&judged), ("lease:post", lost_words(POSTS)));
        assert_eq!(judged.checks, vec![Check::Lease]);
        let judged = judge(&lost(), role, Call::Bash(&[Act::Post]));
        assert_eq!(refused(&judged), ("lease:post", lost_words(POSTS)));
    }
    let judged = judge(&lost(), Role::Assistant, Call::DoorPost);
    assert_eq!(
        refused(&judged),
        ("lease:post", lost_words(ASSISTANT_POSTS))
    );
    assert_eq!(
        judge(&holding(), Role::Worker, Call::DoorPost).verdict,
        Verdict::Pass
    );
}

#[test]
fn the_coordinator_s_writes_answers_waits_and_archives_need_the_lease() {
    let judged = judge(&lost(), Role::Coordinator, Call::Bash(&[Act::TeamWrite]));
    assert_eq!(
        refused(&judged),
        ("lease:push", lost_words(COORDINATOR_PUSHES))
    );
    let judged = judge(&holding(), Role::Coordinator, Call::Bash(&[Act::Push]));
    assert_eq!(judged.verdict, Verdict::Pass);
    assert_eq!(judged.checks, vec![Check::Lease]);
    let judged = judge(&offline(), Role::Coordinator, Call::Bash(&[Act::Gh]));
    assert_eq!(judged.verdict, Verdict::Pass);
    assert_eq!(judged.checks, Vec::<Check>::new());
    let judged = judge(&fenced(), Role::Coordinator, Call::Bash(&[Act::Answer]));
    assert_eq!(refused(&judged), ("lease:answer", fenced_words(ANSWERS)));
    let judged = judge(&lost(), Role::Coordinator, Call::Bash(&[Act::Wait]));
    assert_eq!(refused(&judged), ("lease:wait", lost_words(WAITS)));
    let judged = judge(&lost(), Role::Coordinator, Call::Bash(&[Act::Archive]));
    assert_eq!(refused(&judged), ("lease:archive", lost_words(ARCHIVES)));
    let judged = judge(
        &lost(),
        Role::Coordinator,
        Call::Bash(&[Act::Push, Act::Post]),
    );
    assert_eq!(refused(&judged), ("lease:post", lost_words(POSTS)));
}

#[test]
fn the_assistant_s_writes_need_the_lease_and_its_github_calls_hold_offline() {
    let judged = judge(&lost(), Role::Assistant, Call::Bash(&[Act::AssistantWrite]));
    assert_eq!(
        refused(&judged),
        ("lease:push", lost_words(ASSISTANT_PUSHES))
    );
    let judged = judge(&offline(), Role::Assistant, Call::Bash(&[Act::Gh]));
    assert_eq!(
        refused(&judged),
        ("offline:gh", ASSISTANT_HOLDING.to_owned())
    );
    assert_eq!(judged.checks, vec![Check::Offline]);
    let judged = judge(&offline(), Role::Assistant, Call::Bash(&[Act::Push]));
    assert_eq!(
        refused(&judged),
        ("offline:push", ASSISTANT_HOLDING.to_owned())
    );
    assert_eq!(judged.checks, vec![Check::Lease, Check::Offline]);
    assert_eq!(
        judge(&lost(), Role::Assistant, Call::Bash(&[Act::Gh])).verdict,
        Verdict::Pass
    );
}

fn probe_checked(seconds_ago: i64) -> Fixture {
    let mut fixture = holding();
    if let Reading::Read(probe) = &mut fixture.probe {
        probe.checked_at = Time::from_seconds(now().seconds() - seconds_ago).iso();
    }
    fixture
}

fn blocked_words(cause: &str) -> String {
    format!(
        "team guard fence cannot read the lease ({cause}), so it cannot tell whether box still holds it; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way."
    )
}

#[test]
fn a_probe_older_than_180_seconds_cannot_decide() {
    assert_eq!(
        judge(&probe_checked(180), Role::Coordinator, Call::DoorPost).verdict,
        Verdict::Pass
    );
    let judged = judge(&probe_checked(181), Role::Coordinator, Call::DoorPost);
    let checked = Time::from_seconds(now().seconds() - 181).iso();
    let (cause, words) = undecided(&judged);
    assert_eq!(
        cause,
        &Unread::ProbeStale {
            path: PathBuf::from("/state/probe.json"),
            checked: checked.clone(),
        }
    );
    assert!(cause.blocked());
    assert_eq!(
        words,
        blocked_words(&format!(
            "this machine's lease probe /state/probe.json was last written at {checked}, over 180 seconds ago, so teamd's lease watch is not running"
        ))
    );
}

#[test]
fn a_probe_more_than_a_minute_ahead_of_the_clock_cannot_decide() {
    assert_eq!(
        judge(&probe_checked(-60), Role::Coordinator, Call::DoorPost).verdict,
        Verdict::Pass
    );
    assert!(matches!(
        undecided(&judge(
            &probe_checked(-61),
            Role::Coordinator,
            Call::DoorPost
        ))
        .0,
        Unread::ProbeAhead { .. }
    ));
    let judged = judge(&probe_checked(-28_800), Role::Coordinator, Call::DoorPost);
    let (cause, words) = undecided(&judged);
    assert_eq!(
        cause,
        &Unread::ProbeAhead {
            path: PathBuf::from("/state/probe.json"),
            checked: "2026-12-04T20:00:00Z".to_owned(),
        }
    );
    assert!(cause.blocked());
    assert_eq!(
        words,
        blocked_words(
            "this machine's lease probe /state/probe.json was last written at 2026-12-04T20:00:00Z, ahead of this machine's clock, so teamd's lease watch has not written it since the clock went back"
        )
    );
}

#[test]
fn an_unreachable_probe_cannot_decide_and_waits() {
    let mut fixture = holding();
    fixture.probe = Reading::Read(Probe {
        checked_at: NOW.to_owned(),
        reachable: false,
        tip: None,
        lease: None,
        unchanged_seconds: 0,
    });
    let judged = judge(&fixture, Role::Worker, Call::DoorPost);
    let (cause, words) = undecided(&judged);
    assert!(!cause.blocked());
    assert_eq!(
        words,
        "team guard fence cannot read the lease (origin did not answer its probe at 2026-12-04T12:00:00Z, which is asked again at most once a minute), so it cannot tell whether box still holds it; a guard that cannot decide refuses, so wait for GitHub to answer and do not reach it another way."
    );
}

#[test]
fn an_unreadable_or_missing_probe_cannot_decide() {
    let mut fixture = holding();
    fixture.probe = Reading::Unreadable;
    let judged = judge(&fixture, Role::Coordinator, Call::Bash(&[Act::Answer]));
    assert_eq!(
        undecided(&judged),
        (
            &Unread::ProbeUnreadable(PathBuf::from("/state/probe.json")),
            blocked_words("this machine's lease probe /state/probe.json could not be read")
        )
    );
    let fixture = Fixture {
        probe: Reading::Read(Probe {
            checked_at: "a while ago".to_owned(),
            reachable: true,
            tip: None,
            lease: None,
            unchanged_seconds: 0,
        }),
        ..holding()
    };
    assert_eq!(
        undecided(&judge(&fixture, Role::Worker, Call::DoorPost)).0,
        &Unread::ProbeUnreadable(PathBuf::from("/state/probe.json"))
    );
    let fixture = Fixture {
        probe: Reading::Absent,
        ..holding()
    };
    assert_eq!(
        undecided(&judge(&fixture, Role::Worker, Call::DoorPost)),
        (
            &Unread::ProbeAbsent(PathBuf::from("/state/probe.json")),
            blocked_words("this machine's lease probe /state/probe.json is missing")
        )
    );
}

#[test]
fn a_homeless_or_unnamed_machine_cannot_decide_unless_fenced() {
    let fixture = Fixture {
        homeless: Some("the team home is not set"),
        ..lost()
    };
    let judged = judge(&fixture, Role::Coordinator, Call::DoorPost);
    assert_eq!(
        undecided(&judged),
        (
            &Unread::Homeless("the team home is not set".to_owned()),
            "team guard fence cannot tell whether box holds the lease, since the team home is not set; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.".to_owned()
        )
    );
    let fixture = Fixture {
        machine: None,
        ..lost()
    };
    let judged = judge(&fixture, Role::Coordinator, Call::DoorPost);
    assert_eq!(
        undecided(&judged),
        (
            &Unread::NoName,
            "team guard fence cannot read the lease (this machine has no team name), so it cannot tell whether this machine still holds it; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.".to_owned()
        )
    );
    let fixture = Fixture {
        machine: None,
        ..fenced()
    };
    let judged = judge(&fixture, Role::Coordinator, Call::DoorPost);
    assert_eq!(
        refused(&judged).1,
        format!(
            "this machine is fenced since {} (holder seen mac, epoch 4): a fenced machine {POSTS}",
            minutes_ago(2)
        )
    );
}

#[test]
fn the_tip_decides_whether_the_probe_s_lease_is_read() {
    let mut fixture = lost();
    if let Reading::Read(probe) = &mut fixture.probe {
        probe.tip = None;
    }
    assert_eq!(
        judge(&fixture, Role::Coordinator, Call::DoorPost).verdict,
        Verdict::Pass,
        "no lease branch reads as released"
    );
    let mut fixture = fixture_with_tip(COMMIT, None);
    assert_eq!(
        judge(&fixture, Role::Coordinator, Call::DoorPost).verdict,
        Verdict::Pass,
        "this machine's last write is the tip"
    );
    fixture = fixture_with_tip("fedcba9876543210fedcba9876543210fedcba98", None);
    let judged = judge(&fixture, Role::Coordinator, Call::DoorPost);
    let (cause, words) = undecided(&judged);
    assert!(!cause.blocked());
    assert_eq!(
        words,
        "team guard fence cannot read the lease (origin's lease commit fedcba987654 holds no lease.json it can read), so it cannot tell whether box still holds it; a guard that cannot decide refuses, so wait for GitHub to answer and do not reach it another way."
    );
}

fn fixture_with_tip(tip: &str, lease: Option<Lease>) -> Fixture {
    let mut fixture = probed(lease);
    if let Reading::Read(probe) = &mut fixture.probe {
        probe.tip = Some(tip.to_owned());
    }
    fixture
}

#[test]
fn the_record_decides_a_lease_that_names_this_machine() {
    let fixture = Fixture {
        record: Reading::Unreadable,
        ..holding()
    };
    assert_eq!(
        undecided(&judge(&fixture, Role::Coordinator, Call::DoorPost)),
        (
            &Unread::RecordUnreadable(PathBuf::from("/state/lease.json")),
            blocked_words("this machine's lease record /state/lease.json could not be read")
        )
    );
    let fixture = Fixture {
        record: Reading::Unreadable,
        ..lost()
    };
    assert_eq!(
        refused(&judge(&fixture, Role::Coordinator, Call::DoorPost)),
        ("lease:post", lost_words(POSTS)),
        "another holder is lost whatever the record"
    );
    let fixture = probed(Some(held(ME, 4, 5)));
    assert_eq!(
        refused(&judge(&fixture, Role::Coordinator, Call::DoorPost)).1,
        "box no longer holds the lease: origin names box (held, epoch 4): a machine that lost the lease posts nothing to Discord; the coordinator on the holder answers there."
    );
    let fixture = Fixture {
        record: Reading::Absent,
        ..holding()
    };
    assert_eq!(
        judge(&fixture, Role::Coordinator, Call::DoorPost).verdict,
        Verdict::Pass
    );
    let fixture = probed(Some(Lease {
        holder: None,
        ..Lease::released()
    }));
    assert_eq!(
        refused(&judge(&fixture, Role::Coordinator, Call::DoorPost)).1,
        "box no longer holds the lease: origin names null (released, epoch 0): a machine that lost the lease posts nothing to Discord; the coordinator on the holder answers there."
    );
}

#[test]
fn a_cannot_decide_reason_is_a_refusal_with_its_class() {
    let fixture = Fixture {
        probe: Reading::Absent,
        ..holding()
    };
    match judge(&fixture, Role::Worker, Call::DoorPost).verdict {
        Verdict::CannotDecide { reason, .. } => {
            assert_eq!(reason.class, Class::Refused);
            assert!(matches!(
                reason.reason,
                Reason::Guard(GuardReason::GuardLeaseUnread { blocked: true, .. })
            ));
        }
        other @ (Verdict::Pass | Verdict::Refuse { .. }) => {
            panic!("not a cannot-decide: {other:?}")
        }
    }
}

fn input(fixture: &Fixture) -> FenceInput<'_> {
    FenceInput {
        machine: fixture.machine,
        homeless: fixture.homeless,
        state_dir: Path::new(STATE),
        fenced: fixture.fenced.as_ref(),
        offline: fixture.offline.as_ref(),
        record: &fixture.record,
        probe: &fixture.probe,
        now: fixture.now,
        zone: &PARIS,
    }
}

const READ_AGAIN: &str = "Run `team lease status`, which reads origin's lease again and says what is wrong, then try again.";

fn gate(fixture: &Fixture) -> Option<String> {
    input(fixture)
        .lease_refusal(POSTS)
        .map(|reason| Error::from(reason).to_string())
}

#[test]
fn lease_refusal_refuses_a_fenced_machine_or_one_that_lost_the_lease_and_passes_the_holder() {
    assert_eq!(gate(&holding()), None);
    assert_eq!(gate(&lost()), Some(lost_words(POSTS)));
    assert_eq!(gate(&fenced()), Some(fenced_words(POSTS)));
    let homeless_fenced = Fixture {
        homeless: Some("no team home"),
        ..fenced()
    };
    assert_eq!(gate(&homeless_fenced), Some(fenced_words(POSTS)));
}

#[test]
fn lease_refusal_refuses_each_lease_it_cannot_read_with_its_cause_and_its_remedy() {
    let dated = |checked_at: &str| Fixture {
        probe: Reading::Read(Probe {
            checked_at: checked_at.to_owned(),
            reachable: true,
            tip: None,
            lease: None,
            unchanged_seconds: 0,
        }),
        ..holding()
    };
    let stale = minutes_ago(10);
    let rows: [(&str, Fixture, String, &str); 8] = [
        (
            "no team home",
            Fixture {
                homeless: Some("the team home is not set"),
                ..lost()
            },
            "the team home is not set".to_owned(),
            "Fix the team home, then try again.",
        ),
        (
            "no name",
            Fixture {
                machine: None,
                ..lost()
            },
            "this machine has no team name".to_owned(),
            "Name this machine in ~/.config/agent-team/machine, then try again.",
        ),
        (
            "a probe absent",
            Fixture {
                probe: Reading::Absent,
                ..holding()
            },
            "this machine's lease probe /state/probe.json is missing".to_owned(),
            READ_AGAIN,
        ),
        (
            "a probe unreadable",
            Fixture {
                probe: Reading::Unreadable,
                ..holding()
            },
            "this machine's lease probe /state/probe.json could not be read".to_owned(),
            READ_AGAIN,
        ),
        (
            "a probe stale",
            dated(&stale),
            format!(
                "this machine's lease probe /state/probe.json was last written at {stale}, over 180 seconds ago, so teamd's lease watch is not running"
            ),
            READ_AGAIN,
        ),
        (
            "a probe ahead",
            dated("2026-12-04T12:10:00Z"),
            "this machine's lease probe /state/probe.json was last written at 2026-12-04T12:10:00Z, ahead of this machine's clock, so teamd's lease watch has not written it since the clock went back".to_owned(),
            READ_AGAIN,
        ),
        (
            "a lease commit with no lease",
            fixture_with_tip("fedcba9876543210fedcba9876543210fedcba98", None),
            "origin's lease commit fedcba987654 holds no lease.json it can read".to_owned(),
            READ_AGAIN,
        ),
        (
            "a record unreadable",
            Fixture {
                record: Reading::Unreadable,
                ..holding()
            },
            "this machine's lease record /state/lease.json could not be read".to_owned(),
            "`team lease take` on the holder writes it again, with Daniel's yes.",
        ),
    ];
    for (name, fixture, cause, remedy) in rows {
        let machine = fixture.machine.unwrap_or("this machine");
        assert_eq!(
            gate(&fixture),
            Some(format!(
                "{machine} cannot tell whether it still holds the lease ({cause}), and until it can it {POSTS} {remedy}"
            )),
            "{name}"
        );
    }
}

#[test]
fn lease_refusal_passes_an_unreachable_origin_alone() {
    let mut fixture = holding();
    fixture.probe = Reading::Read(Probe {
        checked_at: NOW.to_owned(),
        reachable: false,
        tip: None,
        lease: None,
        unchanged_seconds: 0,
    });
    assert_eq!(gate(&fixture), None);
}

#[test]
fn a_record_holds_for_the_machine_it_names_while_it_says_held() {
    assert!(record(ME, 4, State::Held).held_by(ME));
    assert!(!record(OTHER, 4, State::Held).held_by(ME));
    assert!(!record(ME, 4, State::Released).held_by(ME));
    let nobody = LocalLease {
        holder: None,
        ..record(ME, 4, State::Held)
    };
    assert!(!nobody.held_by(ME));
}

fn appends(
    machine: Option<&str>,
    record: &Reading<LocalLease>,
    probe: &Reading<Probe>,
) -> Option<NotHolding> {
    append_refusal(machine, record, probe, Path::new(STATE))
}

fn every_probe() -> [Reading<Probe>; 5] {
    [
        Reading::Absent,
        Reading::Unreadable,
        tipped(None, Some(Lease::released())),
        tipped(Some(COMMIT), Some(held(ME, 4, 5))),
        tipped(Some(COMMIT), Some(held(OTHER, 5, 5))),
    ]
}

fn tipped(tip: Option<&str>, lease: Option<Lease>) -> Reading<Probe> {
    Reading::Read(Probe {
        checked_at: NOW.to_owned(),
        reachable: true,
        tip: tip.map(str::to_owned),
        lease,
        unchanged_seconds: 0,
    })
}

#[test]
fn a_lease_record_alone_says_who_may_append_whatever_the_probe_says() {
    let unreadable = || NotHolding::Unreadable(PathBuf::from("/state/lease.json"));
    let nobody = LocalLease {
        holder: None,
        ..record(ME, 4, State::Held)
    };
    let rows = [
        (Reading::Read(record(ME, 4, State::Held)), None),
        (
            Reading::Read(record(OTHER, 4, State::Held)),
            Some(NotHolding::Elsewhere {
                holder: OTHER.to_owned(),
            }),
        ),
        (
            Reading::Read(record(ME, 4, State::Released)),
            Some(NotHolding::Released),
        ),
        (
            Reading::Read(record(OTHER, 4, State::Released)),
            Some(NotHolding::Released),
        ),
        (Reading::Unreadable, Some(unreadable())),
        (Reading::Read(nobody), Some(unreadable())),
    ];
    for probe in every_probe() {
        for (record, refusal) in &rows {
            assert_eq!(
                appends(Some(ME), record, &probe),
                *refusal,
                "{record:?} {probe:?}"
            );
        }
    }
}

#[test]
fn a_machine_with_a_lease_record_and_no_name_appends_nothing() {
    for probe in every_probe() {
        for state in [State::Held, State::Released] {
            assert_eq!(
                appends(None, &Reading::Read(record(ME, 4, state)), &probe),
                Some(NotHolding::Unnamed),
                "{state:?} {probe:?}"
            );
        }
    }
}

#[test]
fn a_machine_with_no_lease_record_appends_until_its_probe_has_seen_a_lease() {
    for machine in [Some(ME), None] {
        for (probe, refusal) in [
            (Reading::Absent, None),
            (tipped(None, None), None),
            (tipped(None, Some(Lease::released())), None),
            (tipped(Some(""), None), None),
            (
                tipped(Some(COMMIT), Some(released_by(OTHER, 4))),
                Some(NotHolding::NeverTaken),
            ),
            (
                tipped(Some(COMMIT), Some(held(ME, 4, 5))),
                Some(NotHolding::NeverTaken),
            ),
            (tipped(Some(COMMIT), None), Some(NotHolding::NeverTaken)),
            (
                Reading::Unreadable,
                Some(NotHolding::Unreadable(PathBuf::from("/state/probe.json"))),
            ),
        ] {
            assert_eq!(
                appends(machine, &Reading::Absent, &probe),
                refusal,
                "{machine:?} {probe:?}"
            );
        }
    }
}

#[test]
fn a_clock_is_the_zones_wall_time_at_that_instant() {
    let kiritimati = Shown::named("Pacific/Kiritimati").expect("a zone");
    let at = time("2026-12-04T09:41:00Z");
    assert_eq!(at.clock(&kiritimati), "23:41");
    assert_eq!(at.clock(&Shown::utc()), "09:41");
    assert_eq!(at.clock(&Shown::fallback()), "09:41 UTC");
}

#[test]
fn a_clock_across_a_daylight_saving_change_uses_the_offset_at_its_instant() {
    let paris = Shown::named("Europe/Paris").expect("a zone");
    assert_eq!(time("2026-03-29T00:30:00Z").clock(&paris), "01:30");
    assert_eq!(time("2026-03-29T01:30:00Z").clock(&paris), "03:30");
    assert_eq!(time("2026-10-25T00:30:00Z").clock(&paris), "02:30");
    assert_eq!(time("2026-10-25T01:30:00Z").clock(&paris), "02:30");
}

#[test]
fn an_offline_hold_names_its_time_in_the_zone_given() {
    let fixture = offline();
    let word = |zone: &Shown| {
        let input = FenceInput {
            zone,
            ..input(&fixture)
        };
        let judged = fence_verdict(&input, Role::Worker, Call::Bash(&[Act::Gh]));
        refused(&judged).1
    };
    let kiritimati = Shown::named("Pacific/Kiritimati").expect("a zone");
    assert_eq!(word(&kiritimati), HOLDING.replace("10:41", "23:41"));
    assert_eq!(
        word(&Shown::fallback()),
        HOLDING.replace("10:41", "09:41 UTC")
    );
}
