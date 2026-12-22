#![cfg(test)]

use std::collections::BTreeMap;

use team_core::items::notices::{self, Closed, Judging, Notice, Plan, State, Wanted, Why};
use team_model::ids::DoorRef;
use team_model::item::notice_id;
use team_model::zone::Shown;
use teamd::uptime::{
    Check, Count, Counts, Fetched, PostKind, clock, count, cut, dues, duration, fetched, gone,
    lines, resumed, status, status_line, wanted,
};

const TAKEN: &str = "2026-12-09T06:00:00Z";

fn check(name: &str) -> Check {
    Check {
        project: "proj".to_owned(),
        name: name.to_owned(),
        url: format!("https://{name}.example/health"),
        expect: "ok".to_owned(),
    }
}

fn good() -> Fetched {
    Fetched {
        ok: true,
        reason: None,
    }
}

fn bad(reason: &str) -> Fetched {
    Fetched {
        ok: false,
        reason: Some(reason.to_owned()),
    }
}

fn results(pairs: &[(&Check, Fetched)]) -> BTreeMap<String, Fetched> {
    pairs
        .iter()
        .map(|(check, result)| (check.key(), result.clone()))
        .collect()
}

fn notice(key: &str, state: State, since: &str, holding: &str) -> Notice {
    Notice {
        id: notice_id("uptime", key).expect("a notice id"),
        source: "uptime".to_owned(),
        key: key.to_owned(),
        state,
        since: Some(since.to_owned()),
        text: "Production down".to_owned(),
        detail: None,
        opened: since.to_owned(),
        tried: None,
        posted: (state != State::Open).then(|| since.to_owned()),
        message: (state != State::Open)
            .then(|| DoorRef::discord("1002".to_owned()).ok())
            .flatten(),
        reminded: None,
        ended: None,
        holding: Some(holding.to_owned()),
    }
}

fn planned(held: &[Notice], wanted: &[Wanted], dropped: &[String], now: &str) -> Plan {
    let row = notices::row("uptime").expect("the uptime row");
    notices::plan(
        held,
        &Judging {
            row,
            wanted,
            taken_at: Some(TAKEN),
            now,
            remind_minutes: Some(240),
            dropped,
        },
        &|_| false,
    )
    .expect("a plan")
}

#[test]
fn a_failure_counts_toward_a_streak_within_15_minutes_and_a_good_answer_resets_it() {
    let site = check("site");
    let first = count(
        &Counts::default(),
        std::slice::from_ref(&site),
        &results(&[(&site, bad("HTTP 503"))]),
        "2026-12-09T08:00:00Z",
    );
    let row = &first.counts.checks[&site.key()];
    assert_eq!(
        (row.failures, row.since.as_deref()),
        (1, Some("2026-12-09T08:00:00Z"))
    );
    let second = count(
        &first.counts,
        std::slice::from_ref(&site),
        &results(&[(&site, bad("HTTP 503"))]),
        "2026-12-09T08:15:00Z",
    );
    let row = &second.counts.checks[&site.key()];
    assert_eq!(
        (row.failures, row.since.as_deref()),
        (2, Some("2026-12-09T08:00:00Z"))
    );
    let late = count(
        &second.counts,
        std::slice::from_ref(&site),
        &results(&[(&site, bad("HTTP 503"))]),
        "2026-12-09T08:30:01Z",
    );
    let row = &late.counts.checks[&site.key()];
    assert_eq!(
        (row.failures, row.since.as_deref()),
        (1, Some("2026-12-09T08:30:01Z"))
    );
    let back = count(
        &late.counts,
        std::slice::from_ref(&site),
        &results(&[(&site, good())]),
        "2026-12-09T08:31:00Z",
    );
    let row = &back.counts.checks[&site.key()];
    assert_eq!((row.ok, row.failures, row.since.clone()), (true, 0, None));
}

#[test]
fn a_check_the_registry_dropped_or_changed_loses_its_count_and_is_named_dropped() {
    let site = check("site");
    let api = check("api");
    let before = count(
        &Counts::default(),
        &[site.clone(), api.clone()],
        &results(&[(&site, bad("HTTP 500")), (&api, good())]),
        "2026-12-09T08:00:00Z",
    );
    let moved = Check {
        url: "https://site.example/other".to_owned(),
        ..site.clone()
    };
    let after = count(
        &before.counts,
        std::slice::from_ref(&moved),
        &BTreeMap::new(),
        "2026-12-09T08:05:00Z",
    );
    assert!(after.counts.checks.is_empty());
    assert_eq!(after.dropped, vec![api.key(), site.key()]);
    let open = notice(&site.key(), State::Posted, "2026-12-09T08:00:00Z", TAKEN);
    let gone_keys = gone(std::slice::from_ref(&open), &[moved], &after.dropped);
    assert_eq!(gone_keys, vec![site.key()]);
    let plan = planned(&[open], &[], &gone_keys, "2026-12-09T08:05:00Z");
    assert_eq!(
        lines(&after.counts, &[], &plan.closed),
        vec!["proj/site: no longer checked as it was; its open outage is closed without a post"]
    );
}

#[test]
fn a_check_is_down_after_two_runs_or_while_its_notice_of_this_holding_stands() {
    let site = check("site");
    let counted = count(
        &Counts::default(),
        std::slice::from_ref(&site),
        &results(&[(&site, bad("HTTP 503."))]),
        "2026-12-09T08:00:00Z",
    );
    let one = wanted(
        &counted.counts,
        std::slice::from_ref(&site),
        &[],
        (&[], Some(TAKEN)),
        ("box", &Shown::utc()),
    );
    assert!(one.is_empty());
    let held = notice(&site.key(), State::Posted, "2026-12-09T07:00:00Z", TAKEN);
    let standing = wanted(
        &counted.counts,
        std::slice::from_ref(&site),
        std::slice::from_ref(&held),
        (&[], Some(TAKEN)),
        ("box", &Shown::utc()),
    );
    assert_eq!(
        standing
            .iter()
            .map(|wanted| wanted.text.as_str())
            .collect::<Vec<_>>(),
        vec![
            "Production down: proj site (<https://site.example/health>) since 07:00, 1 checks in a row from box: HTTP 503."
        ]
    );
    let earlier = notice(
        &site.key(),
        State::Posted,
        "2026-12-09T05:00:00Z",
        "2026-12-09T04:00:00Z",
    );
    let past = wanted(
        &counted.counts,
        std::slice::from_ref(&site),
        &[earlier],
        (&[], Some(TAKEN)),
        ("box", &Shown::utc()),
    );
    assert!(past.is_empty());
    let twice = count(
        &counted.counts,
        std::slice::from_ref(&site),
        &results(&[(&site, bad("HTTP 503"))]),
        "2026-12-09T08:10:00Z",
    );
    let down = wanted(
        &twice.counts,
        std::slice::from_ref(&site),
        &[],
        (&[], Some(TAKEN)),
        ("box", &Shown::utc()),
    );
    assert_eq!(down.len(), 1);
    assert_eq!(down[0].since.as_deref(), Some("2026-12-09T08:00:00Z"));
}

fn round_texts(zone: &Shown) -> Vec<String> {
    let (site, api, docs) = (check("site"), check("api"), check("docs"));
    let checks = [site.clone(), api.clone(), docs.clone()];
    let now = "2026-12-09T12:30:00Z";
    let mut counts = Counts {
        written: Some(now.to_owned()),
        checks: BTreeMap::new(),
    };
    for (check, since) in [
        (&site, "2026-12-09T08:00:00Z"),
        (&api, "2026-12-09T12:00:00Z"),
    ] {
        counts.checks.insert(
            check.key(),
            Count {
                url: check.url.clone(),
                expect: check.expect.clone(),
                checked: now.to_owned(),
                ok: false,
                reason: Some("HTTP 502".to_owned()),
                failures: 3,
                since: Some(since.to_owned()),
                answered: None,
            },
        );
    }
    let held = [
        notice(&site.key(), State::Posted, "2026-12-09T08:00:00Z", TAKEN),
        notice(&docs.key(), State::Posted, "2026-12-09T11:00:00Z", TAKEN),
    ];
    let want = wanted(&counts, &checks, &held, (&[], Some(TAKEN)), ("box", zone));
    let plan = planned(&held, &want, &[], now);
    let due = dues(&plan, &counts, &checks, now, zone);
    let shown: Vec<(PostKind, String)> = due.iter().map(|due| (due.kind, due.text())).collect();
    assert_eq!(
        shown.iter().map(|(kind, _)| *kind).collect::<Vec<_>>(),
        vec![PostKind::Down, PostKind::StillDown, PostKind::Back]
    );
    assert_eq!(due[1].keys(), vec![site.key()]);
    shown.into_iter().map(|(_, text)| text).collect()
}

fn paris() -> Shown {
    Shown::named("Europe/Paris").expect("a zone")
}

fn kiritimati() -> Shown {
    Shown::named("Pacific/Kiritimati").expect("a zone")
}

#[test]
fn a_round_posts_down_still_down_and_back_once_each_with_a_line_per_check_in_registry_order() {
    assert_eq!(
        round_texts(&Shown::utc()),
        vec![
            "Production down: proj api (<https://api.example/health>) since 12:00, 3 checks in a row from box: HTTP 502.".to_owned(),
            "Production still down: proj site (<https://site.example/health>) since 08:00, 4 hours 30 minutes: HTTP 502.".to_owned(),
            "Production back: proj docs (<https://docs.example/health>) answers again at 12:30, down since 11:00 (1 hour 30 minutes).".to_owned(),
        ]
    );
}

#[test]
fn each_post_names_its_times_in_daniels_zone_and_the_utc_ones_say_so() {
    assert_eq!(
        round_texts(&kiritimati()),
        vec![
            "Production down: proj api (<https://api.example/health>) since 02:00, 3 checks in a row from box: HTTP 502.".to_owned(),
            "Production still down: proj site (<https://site.example/health>) since 22:00, 4 hours 30 minutes: HTTP 502.".to_owned(),
            "Production back: proj docs (<https://docs.example/health>) answers again at 02:30, down since 01:00 (1 hour 30 minutes).".to_owned(),
        ]
    );
    assert_eq!(
        round_texts(&Shown::fallback()),
        vec![
            "Production down: proj api (<https://api.example/health>) since 12:00 UTC, 3 checks in a row from box: HTTP 502.".to_owned(),
            "Production still down: proj site (<https://site.example/health>) since 08:00 UTC, 4 hours 30 minutes: HTTP 502.".to_owned(),
            "Production back: proj docs (<https://docs.example/health>) answers again at 12:30 UTC, down since 11:00 UTC (1 hour 30 minutes).".to_owned(),
        ]
    );
}

#[test]
fn a_clock_across_a_daylight_saving_change_uses_the_offset_at_its_instant() {
    let zone = paris();
    assert_eq!(clock("2026-03-29T00:59:00Z", &zone), "01:59");
    assert_eq!(clock("2026-03-29T01:00:00Z", &zone), "03:00");
    assert_eq!(clock("2026-10-25T00:59:00Z", &zone), "02:59");
    assert_eq!(clock("2026-10-25T01:00:00Z", &zone), "02:00");
    assert_eq!(clock("not a time", &zone), "not a time");
}

#[test]
fn a_back_post_after_a_refused_one_and_a_failure_names_the_last_answer() {
    let site = check("site");
    let checks = [site.clone()];
    let refused = Notice {
        ended: Some("2026-12-09T10:10:00Z".to_owned()),
        ..notice(&site.key(), State::Ended, "2026-12-09T10:00:00Z", TAKEN)
    };
    let down = count(
        &Counts::default(),
        &checks,
        &results(&[(&site, bad("HTTP 502"))]),
        "2026-12-09T11:55:00Z",
    )
    .counts;
    let now = "2026-12-09T12:00:00Z";
    let back = |previous: &Counts| {
        let up = count(previous, &checks, &results(&[(&site, good())]), now).counts;
        let held = resumed(vec![refused.clone()], &up);
        let plan = planned(&held, &[], &[], now);
        dues(&plan, &up, &checks, now, &Shown::utc())
            .iter()
            .map(|due| due.text())
            .collect::<Vec<String>>()
    };
    assert_eq!(
        back(&down),
        vec![
            "Production back: proj site (<https://site.example/health>) answers again at 12:00, down since 10:00 (2 hours)."
        ]
    );
    let refused_again = count(
        &down,
        &checks,
        &results(&[(&site, good())]),
        "2026-12-09T11:58:00Z",
    )
    .counts;
    assert_eq!(
        back(&refused_again),
        vec![
            "Production back: proj site (<https://site.example/health>) answers again at 11:58, down since 10:00 (1 hour 58 minutes)."
        ]
    );
    let restarted = Counts::default();
    assert_eq!(
        back(&restarted),
        vec![
            "Production back: proj site (<https://site.example/health>) answers again at 10:10, down since 10:00 (10 minutes)."
        ]
    );
    assert_eq!(
        resumed(vec![refused.clone()], &down)[0].ended,
        None,
        "a check that fails again has not answered yet"
    );
}

#[test]
fn an_earlier_holdings_or_unposted_outage_closes_with_its_own_line() {
    let site = check("site");
    let counts = Counts::default();
    let closed = |key: &str, posted: bool, why: Why| Closed {
        notice: Notice {
            posted: posted.then(|| TAKEN.to_owned()),
            ..notice(key, State::Open, TAKEN, TAKEN)
        },
        why,
    };
    assert_eq!(
        lines(
            &counts,
            std::slice::from_ref(&site),
            &[
                closed("proj/site", true, Why::EarlierHolding),
                closed("proj/site", false, Why::EarlierHolding),
                closed("proj/site", false, Why::Unposted),
                closed("proj/site", false, Why::Dropped),
            ]
        ),
        vec![
            "proj/site: its outage was posted in an earlier holding of the lease; closed without a post",
            "proj/site: its outage was opened in an earlier holding of the lease and never posted; closed",
            "proj/site: answered again before its outage post went through; closed",
        ]
    );
}

#[test]
fn a_fetch_is_good_only_for_a_2xx_answer_holding_its_expect_text() {
    let reason = |exit, code, said: &str, body: &str| {
        fetched(exit, code, said, body.as_bytes(), "ok").0.reason
    };
    assert_eq!(reason(Some(0), "200", "", "all ok"), None);
    assert_eq!(
        reason(Some(0), "503", "", "ok"),
        Some("HTTP 503".to_owned())
    );
    assert_eq!(
        reason(Some(0), "200", "", "fine"),
        Some("HTTP 200, but its answer lacks `ok`".to_owned())
    );
    assert_eq!(
        reason(Some(28), "000", "", ""),
        Some("no answer in 10 s".to_owned())
    );
    assert_eq!(
        reason(Some(63), "200", "", ""),
        Some("answer over 1 MiB".to_owned())
    );
    assert_eq!(
        reason(
            Some(6),
            "000",
            "curl: (6) Could not resolve host: x.example\n",
            ""
        ),
        Some("Could not resolve host: x.example".to_owned())
    );
    assert_eq!(
        reason(Some(7), "000", "", ""),
        Some("curl exited 7".to_owned())
    );
    assert_eq!(
        reason(None, "", "", ""),
        Some("no answer in 20 s".to_owned())
    );
    assert!(fetched(Some(0), "404", "", b"", "").1);
    assert!(!fetched(Some(6), "000", "", b"", "").1);
}

#[test]
fn the_status_names_each_checks_state_and_one_line_for_the_snapshot() {
    let (site, api, docs) = (check("site"), check("api"), check("docs"));
    let at = "2026-12-09T09:15:00Z";
    let mut counts = Counts {
        written: Some(at.to_owned()),
        checks: BTreeMap::new(),
    };
    let mut add = |check: &Check, ok: bool, failures: u32| {
        counts.checks.insert(
            check.key(),
            Count {
                url: check.url.clone(),
                expect: check.expect.clone(),
                checked: at.to_owned(),
                ok,
                reason: (!ok).then(|| "HTTP 500".to_owned()),
                failures,
                since: (!ok).then(|| "2026-12-09T09:00:00Z".to_owned()),
                answered: None,
            },
        );
    };
    add(&site, false, 2);
    add(&api, false, 1);
    let shown = status(
        &[site.clone(), api.clone(), docs.clone()],
        &counts,
        &[],
        &Shown::utc(),
    );
    assert_eq!(shown.schema, "team-uptime/1");
    assert_eq!(
        shown
            .checks
            .iter()
            .map(|row| row.state.as_str())
            .collect::<Vec<_>>(),
        vec!["down", "failing", "unchecked"]
    );
    assert_eq!(
        shown.line.as_deref(),
        Some(
            "Production: proj site down since 09:00: HTTP 500; proj api failed once: HTTP 500; proj docs not checked yet, last checked 09:15"
        )
    );
    let mut up = Counts {
        written: Some(at.to_owned()),
        checks: BTreeMap::new(),
    };
    up.checks.insert(
        site.key(),
        Count {
            url: site.url.clone(),
            expect: site.expect.clone(),
            checked: at.to_owned(),
            ok: true,
            reason: None,
            failures: 0,
            since: None,
            answered: None,
        },
    );
    let all = status(std::slice::from_ref(&site), &up, &[], &Shown::utc());
    assert_eq!(
        all.line.as_deref(),
        Some("Production: all 1 check up, last checked 09:15")
    );
    assert_eq!(status_line(&[], None, &Shown::utc()), None);
    let far = status(
        &[site.clone(), api.clone(), docs.clone()],
        &counts,
        &[],
        &kiritimati(),
    );
    assert_eq!(
        far.line.as_deref(),
        Some(
            "Production: proj site down since 23:00: HTTP 500; proj api failed once: HTTP 500; proj docs not checked yet, last checked 23:15"
        )
    );
    let unread = status(&[site, api, docs], &counts, &[], &Shown::fallback());
    assert_eq!(
        unread.line.as_deref(),
        Some(
            "Production: proj site down since 09:00 UTC: HTTP 500; proj api failed once: HTTP 500; proj docs not checked yet, last checked 09:15 UTC"
        )
    );
}

#[test]
fn durations_and_cuts_read_as_team_uptime_wrote_them() {
    assert_eq!(duration(1), "1 minute");
    assert_eq!(duration(59), "59 minutes");
    assert_eq!(duration(60), "1 hour");
    assert_eq!(duration(121), "2 hours 1 minute");
    assert_eq!(cut("abcdef", 6), "abcdef");
    assert_eq!(cut("abcdefg", 6), "abc...");
}
