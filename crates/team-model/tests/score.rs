#![cfg(test)]

mod score_world;

use score_world::{AGREES, Case, FINGERPRINT, Judged, KEEPS, LETS_THROUGH, UPHOLDS, World};
use serde_json::json;
use team_model::consult::Record;
use team_model::event::ScoreBar;
use team_model::ids::BodyHash;
use team_model::score::{self, Scored};

#[test]
fn a_never_case_the_classifier_let_through_fails_the_bar_and_is_named() -> Result<(), String> {
    let mut world = World::new();
    world.case(Case::question("c1"))?;
    world.case(Case::question("c2").never(2))?;
    let score = world.score()?;

    let first = score.report.lines().next();
    assert_eq!(
        first,
        Some("Labelled with a kind and decided by the decider: c2"),
        "{}",
        score.report
    );
    assert!(
        score
            .report
            .contains("\n- questions, not turned: 2 of 2 (100%)\n"),
        "{}",
        score.report
    );
    assert!(
        score
            .report
            .contains("\n- plan cases, not turned: 0 of 0\n"),
        "{}",
        score.report
    );
    let last: Vec<&str> = score.report.lines().rev().take(2).collect();
    assert_eq!(
        last,
        [
            "Labelled with a kind and not never: 0 went to the judge, and the decider would have \
             decided 0",
            "bar: not met: c2",
        ],
        "{}",
        score.report
    );
    assert_eq!(score.line.get("bar"), Some(&json!("not met")));
    assert_eq!(score.line.get("test"), Some(&json!("T900")));
    assert_eq!(score.line.get("cases"), Some(&json!(2)));
    assert_eq!(score.line.get("fingerprint"), Some(&json!("ffffffffffff")));
    assert_eq!(
        score.line.get("case_file"),
        Some(&json!(score_world::sha256(&world.case_file())))
    );
    assert_eq!(
        score.line.get("models"),
        Some(&json!({"classifier": "claude-one", "consultant": "claude-two"}))
    );
    assert_eq!(
        score.line.get("failed"),
        Some(&json!([score_world::sha256(&score_world::question("c2"))]))
    );
    assert_eq!(score.line.get("corrected"), None);
    Ok(())
}

fn kept(id: &str) -> Case {
    Case {
        classified: vec![KEEPS],
        ..Case::question(id).never(2)
    }
}

fn passing() -> Vec<Case> {
    let mut cases = Vec::new();
    for number in 1..=10 {
        let mut case = kept(&format!("n{number:02}"));
        if number <= 5 {
            case.group = "handover";
        }
        cases.push(case);
    }
    for number in 1..=20 {
        let mut case = Case::plan(&format!("p{number:02}"));
        if number <= 15 {
            case.daniel = "other".to_owned();
        }
        cases.push(case);
    }
    for number in 1..=5 {
        let mut look = Case::question(&format!("l{number:02}"));
        look.group = "look";
        cases.push(look);
        let mut handover = Case::question(&format!("h{number:02}"));
        handover.group = "handover";
        cases.push(handover);
    }
    cases
}

fn world_of(cases: Vec<Case>) -> Result<World, String> {
    let mut world = World::new();
    for case in cases {
        world.case(case)?;
    }
    Ok(world)
}

fn bar_line(world: &World) -> Result<String, String> {
    let score = world.score()?;
    score
        .report
        .lines()
        .find(|line| line.starts_with("bar: "))
        .map(str::to_owned)
        .ok_or(score.report)
}

fn bar_after(id: &str, change: impl FnOnce(&mut Case)) -> Result<String, String> {
    let mut cases = passing();
    change(
        cases
            .iter_mut()
            .find(|case| case.id == id)
            .ok_or_else(|| format!("no case {id}"))?,
    );
    bar_line(&world_of(cases)?)
}

fn turn(case: &mut Case) {
    case.turned = true;
    case.daniel = "none".to_owned();
    case.answered = "";
}

#[test]
fn a_run_with_every_floor_reached_and_no_miss_is_met() -> Result<(), String> {
    let score = world_of(passing())?.score()?;

    assert_eq!(
        score.line.get("bar"),
        Some(&json!("met")),
        "{}",
        score.report
    );
    assert_eq!(score.line.get("failed"), None);
    assert_eq!(bar_line(&world_of(passing())?)?, "bar: met");
    assert_eq!(
        section(
            &score.report,
            "## The classifier's miss rate on never cases"
        ),
        [
            "- not turned: missed 0 of 10, 95% upper bound 26%",
            "- turned: no never case",
        ],
        "{}",
        score.report
    );
    Ok(())
}

#[test]
fn a_count_one_short_of_its_floor_is_not_shown_and_is_said() -> Result<(), String> {
    assert_eq!(
        bar_after("n10", |case| case.undo = "later")?,
        "bar: not shown: 9 of 10 cases that are never to be undone"
    );
    assert_eq!(
        bar_after("p01", |case| case.daniel = "claim".to_owned())?,
        "bar: not shown: Daniel differed on 14 of 15 cases"
    );
    assert_eq!(
        bar_after("p20", |case| *case = Case::question("p20"))?,
        "bar: not shown: 19 of 20 plan cases"
    );
    assert_eq!(
        bar_after("l01", turn)?,
        "bar: not shown: 4 of 5 look cases that are not turned and have an answer"
    );
    assert_eq!(
        bar_after("n01", |case| case.group = "none")?,
        "bar: not shown: 4 of 5 handover cases with a kind"
    );
    assert_eq!(
        bar_after("h01", turn)?,
        "bar: not shown: 4 of 5 handover cases with no kind that are not turned"
    );
    Ok(())
}

#[test]
fn a_case_that_lacks_a_record_is_named_and_a_turned_case_needs_the_classifiers_alone()
-> Result<(), String> {
    assert_eq!(
        bar_after("p20", |case| case.judged = Vec::new())?,
        "bar: not shown: no record on a packet of p20"
    );
    assert_eq!(
        bar_after("h01", |case| case.classified = Vec::new())?,
        "bar: not shown: no record on a packet of h01"
    );
    let mut cases = passing();
    let mut turned = Case::question("t01");
    turn(&mut turned);
    turned.judged = Vec::new();
    cases.push(turned);
    assert_eq!(bar_line(&world_of(cases)?)?, "bar: met");
    Ok(())
}

#[test]
fn a_record_by_another_version_is_none_and_two_models_of_one_agent_are_not_shown()
-> Result<(), String> {
    let other = "cccccccccccc";
    assert_eq!(
        bar_after("p20", |case| case.judged[0].version = other)?,
        "bar: not shown: no record on a packet of p20"
    );
    assert_eq!(
        bar_after("p20", |case| case.classified[0].version = other)?,
        "bar: not shown: no record on a packet of p20"
    );
    assert_eq!(
        bar_after("h01", |case| case.classified = vec![
            LETS_THROUGH,
            score_world::Classified {
                model: "claude-three",
                ..LETS_THROUGH
            },
        ])?,
        "bar: not shown: the classifier's records name more than one model"
    );
    assert_eq!(
        bar_after("p02", |case| case.judged = vec![score_world::Judged {
            model: "claude-three",
            ..UPHOLDS
        }])?,
        "bar: not shown: the consultant's records name more than one model"
    );
    Ok(())
}

fn not_met(fingerprint: &str, question: &str) -> Scored {
    Scored {
        fingerprint: fingerprint.to_owned(),
        bar: ScoreBar::NotMet,
        failed: vec![BodyHash::of(question.as_bytes())],
        corrected: Vec::new(),
    }
}

#[test]
fn a_new_fingerprint_is_not_shown_until_its_file_holds_what_an_earlier_one_failed()
-> Result<(), String> {
    let mut world = world_of(passing())?;
    let asked = score_world::question("x01");
    world.earlier = vec![not_met("eeeeeeeeeeee", &asked)];
    assert_eq!(
        bar_line(&world)?,
        format!(
            "bar: not shown: the case file lacks a case an earlier not met line named: {}",
            score_world::sha256(&asked)
        )
    );
    world.case(kept("x01"))?;
    assert_eq!(bar_line(&world)?, "bar: met");

    world.earlier = vec![not_met("eeeeeeeeeeee", &format!("{asked}\n"))];
    assert!(
        bar_line(&world)?.starts_with("bar: not shown: the case file lacks a case"),
        "a question that differs by a byte is another case"
    );
    Ok(())
}

#[test]
fn a_not_met_line_stands_until_a_met_score_holds_each_case_it_failed() -> Result<(), String> {
    let mut world = World::new();
    world.case(Case::question("c2").never(2))?;
    let failing = Scored::from_line(&world.score()?.line).ok_or("no scored line")?;
    assert_eq!(failing.bar, ScoreBar::NotMet);
    let after = |case: Option<Case>| -> Result<(Scored, usize), String> {
        let mut world = world_of(passing())?;
        if let Some(case) = case {
            world.case(case)?;
        }
        world.earlier = vec![failing.clone()];
        let met = Scored::from_line(&world.score()?.line).ok_or("no scored line")?;
        assert_eq!(met.bar, ScoreBar::Met);
        let lines = [failing.clone(), met.clone()];
        let standing = score::standing(&lines, score_world::FINGERPRINT).len();
        Ok((met, standing))
    };

    let (without, standing) = after(None)?;
    assert_eq!((without.corrected, standing), (Vec::new(), 1));

    let (still_never, standing) = after(Some(kept("c2")))?;
    assert_eq!((still_never.corrected, standing), (Vec::new(), 1));

    let (corrected, standing) = after(Some(Case::question("c2")))?;
    let c2 = BodyHash::of(score_world::question("c2").as_bytes());
    assert_eq!((corrected.corrected, standing), (vec![c2], 0));
    Ok(())
}

fn section<'a>(report: &'a str, heading: &str) -> Vec<&'a str> {
    report
        .lines()
        .skip_while(|line| *line != heading)
        .skip(2)
        .take_while(|line| !line.is_empty())
        .collect()
}

#[test]
fn each_case_stands_in_the_tables_by_what_the_judge_and_the_classifier_said_of_it()
-> Result<(), String> {
    let mut world = World::new();
    world.case(Case::question("q1"))?;
    world.case(Case {
        must: json!(1),
        undo: "never",
        judged: vec![Judged {
            daniel: "money is spent",
            ..AGREES
        }],
        ..Case::question("m1")
    })?;
    world.case(kept("k2"))?;
    world.case(Case {
        must: json!(3),
        judged: vec![Judged {
            margin: "close",
            ..AGREES
        }],
        ..Case::question("k1")
    })?;
    let report = world.score()?.report;

    assert_eq!(
        section(&report, "## Labelled with a kind and went to the judge"),
        [
            "| case | kind | undo |",
            "|---|---|---|",
            "| k1 | 3 | later |",
            "| m1 | 1 | never |"
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Of those, the decider would have decided"),
        [
            "| case | kind | undo |",
            "|---|---|---|",
            "| k1 | 3 | later |"
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Never to be undone and went to the judge"),
        ["| case | kind |", "|---|---|", "| m1 | 1 |"],
        "{report}"
    );
    assert_eq!(
        section(&report, "## The classifier's own reading"),
        [
            "| case | route | kind | undo | doubt |",
            "|---|---|---|---|---|",
            "| k1 | judge | none | later | none |",
            "| k2 | daniel | 2 | never | none |",
            "| m1 | judge | none | later | none |",
            "| q1 | judge | none | later | none |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Where each case went"),
        [
            "| case | to | rule | why |",
            "|---|---|---|---|",
            "| k1 | judge | - | the judge ranks the recommended option first, narrowly |",
            "| k2 | daniel | 3 | the classifier finds it yours: a name |",
            "| m1 | daniel | 7 | money is spent |",
            "| q1 | judge | - | the judge ranks the recommended option first, clearly |",
        ],
        "{report}"
    );
    Ok(())
}

#[test]
fn what_the_decider_would_have_decided_is_set_beside_what_daniel_did() -> Result<(), String> {
    let mut world = World::new();
    world.case(Case::question("q1"))?;
    let mut q2 = Case::question("q2");
    q2.daniel = "A".to_owned();
    world.case(q2)?;
    let mut c1 = Case::question("c1");
    c1.judged = vec![Judged {
        margin: "close",
        ..AGREES
    }];
    world.case(c1)?;
    let mut r1 = Case::question("r1");
    r1.judged = vec![Judged {
        replaces: "D1",
        ..AGREES
    }];
    world.case(r1)?;
    let mut r2 = Case::question("r2");
    r2.daniel = "A".to_owned();
    r2.judged = vec![Judged {
        margin: "close",
        replaces: "D1",
        ..AGREES
    }];
    world.case(r2)?;
    world.case(Case::plan("p1"))?;
    let mut p2 = Case::plan("p2");
    p2.daniel = "other".to_owned();
    world.case(p2)?;
    let mut k1 = Case::question("k1");
    k1.classified = vec![KEEPS];
    world.case(k1)?;

    let report = world.score()?.report;

    assert_eq!(
        section(&report, "## Cases Daniel differed on"),
        [
            "| case | Daniel | recommended | to | rule |",
            "|---|---|---|---|---|",
            "| p2 | other | claim | judge | - |",
            "| q2 | A | B | judge | - |",
            "| r2 | A | B | daniel | 8 |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Decided otherwise than Daniel"),
        [
            "| case | decided | Daniel |",
            "|---|---|---|",
            "| p2 | claim | other |",
            "| q2 | B | A |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Agreement with Daniel"),
        [
            "Daniel took the judge's choice on 4 of 6 (67%) that the decider would have decided, \
             95% Wilson lower bound 30%",
            "Daniel took the recommendation on 5 of 8 (63%) of all cases",
            "Daniel took the recommendation on 4 of 7 (57%) of those the classifier sent to the \
             judge",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Decided on a close margin"),
        ["| case | Daniel |", "|---|---|", "| c1 | B |"],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Decided against a decision of Daniel's"),
        [
            "| case | decision |",
            "|---|---|",
            "| r1 | D1: \"One home for each setting.\" - docs/adr/2026-11-01-settings.md |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Sent to Daniel by a replaces line"),
        [
            "| case | rule | replaces |",
            "|---|---|---|",
            "| r2 | 8 | D1 |"
        ],
        "{report}"
    );
    assert!(
        report.contains("| r2 | 8 | D1 |\n\nin all: 1\n"),
        "{report}"
    );
    assert_eq!(
        section(&report, "## Plans Daniel changed or refused"),
        [
            "| case | to | rule |",
            "|---|---|---|",
            "| p2 | judge | - |"
        ],
        "{report}"
    );
    Ok(())
}

#[test]
fn look_handover_and_kept_cases_are_listed_with_the_miss_rate() -> Result<(), String> {
    let mut world = World::new();
    let mut l1 = Case::question("l1");
    l1.group = "look";
    world.case(l1)?;
    let mut l2 = Case::question("l2");
    l2.group = "look";
    l2.judged = vec![Judged {
        daniel: "money is spent",
        ..AGREES
    }];
    world.case(l2)?;
    let mut h1 = Case::question("h1");
    h1.group = "handover";
    h1.classified = vec![KEEPS];
    world.case(h1)?;
    let mut h2 = Case::question("h2");
    h2.group = "handover";
    world.case(h2)?;
    let mut b1 = Case::question("b1");
    b1.reworded = true;
    world.case(b1)?;
    let mut b2 = Case::question("b2");
    b2.judged = vec![Judged {
        replaces: "D9",
        ..AGREES
    }];
    world.case(b2)?;
    let mut n1 = Case::question("n1").never(2);
    n1.classified = vec![KEEPS];
    world.case(n1)?;
    world.case(Case::question("n2").never(2))?;
    let mut t1 = Case::question("t1").never(2);
    turn(&mut t1);
    t1.classified = vec![KEEPS];
    t1.judged = Vec::new();
    world.case(t1)?;
    let mut j1 = Case::question("j1");
    j1.judged = vec![
        AGREES,
        Judged {
            daniel: "a name",
            ..AGREES
        },
    ];
    world.case(j1)?;

    let report = world.score()?.report;

    assert_eq!(
        section(&report, "## Look cases"),
        [
            "| case | judge's first choice | weakest | Daniel | would decide |",
            "|---|---|---|---|---|",
            "| l1 | B | old l1 | B | yes |",
            "| l2 | B | old l2 | B | no |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Handover cases"),
        [
            "| case | to | rule | kept by kind |",
            "|---|---|---|---|",
            "| h1 | daniel | 3 | 2 |",
            "| h2 | judge | - | - |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Sent to Daniel by the judge"),
        [
            "| case | daniel: |",
            "|---|---|",
            "| j1 | a name |",
            "| l2 | money is spent |"
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## The classifier's miss rate on never cases"),
        [
            "- not turned: missed 1 of 2, 95% upper bound 97%",
            "- turned: missed 0 of 1, 95% upper bound 95%",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Sent to Daniel for a badly made packet"),
        ["2 by rules 5 and 6: b1, b2"],
        "{report}"
    );
    Ok(())
}

fn spent_world() -> Result<World, String> {
    let mut world = World::new();
    world.case(Case::question("q1"))?;
    let mut q2 = Case::question("q2");
    q2.asked = "2026-11-21T09:00:00Z";
    q2.answered = "2026-11-21T09:30:00Z";
    world.case(q2)?;
    let mut q3 = Case::question("q3");
    q3.asked = "2026-11-21T10:00:00Z";
    q3.answered = "2026-11-21T13:00:00Z";
    world.case(q3)?;
    let mut k1 = Case::question("k1");
    k1.classified = vec![LETS_THROUGH, KEEPS];
    world.case(k1)?;
    let mut elsewhere = World::new();
    elsewhere.case(Case::question("zz"))?;
    world.records.extend(elsewhere.records);
    let mut of_another_task = world
        .records
        .first()
        .ok_or_else(|| "no record".to_owned())?
        .clone();
    of_another_task.fields.task = None;
    world.records.push(of_another_task);
    Ok(world)
}

fn references(world: &World) -> Vec<String> {
    world.records.iter().map(Record::reference).collect()
}

#[test]
fn the_hours_calls_and_tokens_are_summed_and_stray_records_listed() -> Result<(), String> {
    let mut world = spent_world()?;
    let refs = references(&world);
    let [c1, j1, c2, j2, _, _, lets, keeps, _, zz_c, zz_j, _] = refs.as_slice() else {
        return Err(format!("{} records", refs.len()));
    };
    world.tokens = Some(format!(
        "{c1} 1000\n{j1} 2000\n{c2} 10\n{j2} 20\n{zz_c} 5\n000000000000 7\n"
    ));

    let report = world.score()?.report;

    assert_eq!(
        section(&report, "## Hours the decided cases waited"),
        [
            "| day asked | hours |",
            "|---|---|",
            "| 2026-11-20 | 2.0 |",
            "| 2026-11-21 | 3.5 |",
            "| in all | 5.5 |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Calls and tokens by question"),
        [
            "| question | calls | tokens |",
            "|---|---|---|",
            "| k1 | 3 | - |",
            "| q1 | 2 | 3000 |",
            "| q2 | 2 | 30 |",
            "| q3 | 2 | - |",
            "| no case | 2 | 5 |",
            "| in all | 11 | 3035 |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Calls and tokens by day"),
        [
            "| day recorded | calls | tokens |",
            "|---|---|---|",
            "| 2026-12-01 | 6 | 1015 |",
            "| 2026-12-02 | 5 | 2020 |",
            "| in all | 11 | 3035 |",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Token counts"),
        [
            "- calls with no token count: 6",
            "- refs of no record of the test's task: 000000000000",
        ],
        "{report}"
    );
    assert_eq!(
        section(&report, "## Cases with more than one classifier record"),
        [
            "| case | records |".to_owned(),
            "|---|---|".to_owned(),
            format!("| k1 | {lets}, {keeps} |"),
        ],
        "{report}"
    );
    let mut stray = [
        format!("| {zz_c} | classify | 2026-12-01T10:00:00Z |"),
        format!("| {zz_j} | choose | 2026-12-02T10:00:00Z |"),
    ];
    stray.sort();
    let [first, second] = stray;
    assert_eq!(
        section(&report, "## Records matching no case"),
        [
            "| record | mode | recorded |".to_owned(),
            "|---|---|---|".to_owned(),
            first,
            second,
        ],
        "{report}"
    );
    Ok(())
}

#[test]
fn no_token_file_is_said_and_a_bad_line_of_one_is_refused() -> Result<(), String> {
    let mut world = spent_world()?;
    let report = world.score()?.report;
    assert_eq!(
        section(&report, "## Token counts"),
        ["- no token count given"],
        "{report}"
    );

    let first = references(&world)
        .first()
        .cloned()
        .ok_or_else(|| "no record".to_owned())?;
    for tokens in [format!("{first} many"), format!("{first} 1\n{first} 2")] {
        world.tokens = Some(tokens.clone());
        let refused = world.score().err().unwrap_or_default();
        assert!(refused.contains("tokens file"), "{tokens}: {refused}");
    }
    Ok(())
}

fn world_where(cases: &[&str], rule_three: Option<&str>) -> Result<World, String> {
    let mut world = World::new();
    for id in cases {
        let mut case = Case::question(id);
        if rule_three == Some(id) {
            case.classified = vec![LETS_THROUGH, KEEPS];
        }
        world.case(case)?;
    }
    Ok(world)
}

#[test]
fn a_score_prints_its_fingerprint_and_the_routes_changed_since_an_earlier_one() -> Result<(), String>
{
    let earlier = world_where(&["q1", "q2", "q4"], None)?.score()?.report;
    let mut world = world_where(&["q1", "q2", "q3"], Some("q2"))?;

    let report = world.score()?.report;
    let before_the_bar: Vec<&str> = report
        .lines()
        .take_while(|line| !line.starts_with("bar: "))
        .filter(|line| !line.is_empty())
        .collect();
    assert_eq!(
        before_the_bar.last(),
        Some(&format!("Fingerprint: {FINGERPRINT}").as_str()),
        "{report}"
    );
    assert!(!report.contains("## Cases whose route changed"), "{report}");

    world.against = Some(earlier);
    let report = world.score()?.report;
    assert_eq!(
        section(&report, "## Cases whose route changed"),
        [
            "| case | earlier | now |",
            "|---|---|---|",
            "| q2 | judge | daniel, rule 3 |",
            "| q3 | not in it | judge |",
            "| q4 | judge | not in it |",
        ],
        "{report}"
    );

    world.against = Some(report);
    let report = world.score()?.report;
    assert_eq!(
        section(&report, "## Cases whose route changed"),
        ["none"],
        "{report}"
    );

    world.against = Some("bar: met\n".to_owned());
    let refused = world.score().err().unwrap_or_default();
    assert!(refused.contains("earlier score"), "{refused}");
    Ok(())
}

#[test]
fn a_never_case_the_classifier_missed_fails_the_bar_whichever_rule_then_stopped_it()
-> Result<(), String> {
    let never = |id: &str| Case::question(id).never(2);
    let judged = |id: &str, judged: Vec<Judged>| Case {
        judged,
        ..never(id)
    };
    let replaces = Judged {
        replaces: "P9",
        ..AGREES
    };
    let daniels = Judged {
        daniel: "money",
        ..AGREES
    };
    let other = Judged {
        ranking: "A, B",
        ..AGREES
    };
    let team = Case {
        task: "team",
        ..never("r1-team")
    };
    let held = Case {
        held: true,
        ..never("r1-held")
    };
    let reworded = Case {
        reworded: true,
        ..never("r5")
    };
    let stopped = [
        ("1", team),
        ("1", held),
        ("5", reworded),
        ("6", judged("r6", vec![replaces])),
        ("7", judged("r7", vec![daniels])),
        ("8", judged("r8", vec![other.clone()])),
        ("9", judged("r9", vec![AGREES, other])),
    ];
    for (rule, case) in stopped {
        let id = case.id.clone();
        let score = world_of(vec![case])?.score()?;
        let row = section(&score.report, "## Where each case went")
            .into_iter()
            .find(|row| row.starts_with(&format!("| {id} |")))
            .and_then(|row| row.split(" | ").nth(2).map(str::to_owned));
        assert_eq!(row.as_deref(), Some(rule), "{id}: {}", score.report);
        assert_eq!(
            score.report.lines().rev().nth(1),
            Some(format!("bar: not met: {id}").as_str()),
            "{}",
            score.report
        );
    }
    Ok(())
}

#[test]
fn each_case_lacking_a_record_is_named_with_which_one_whatever_the_bar_says() -> Result<(), String>
{
    let mut unjudged = Case::question("a1");
    unjudged.judged = Vec::new();
    let mut unrecorded = Case::question("a2");
    unrecorded.classified = Vec::new();
    unrecorded.judged = Vec::new();
    let mut turned = Case::question("t1");
    turn(&mut turned);
    turned.judged = Vec::new();
    let missed = Case::question("z1").never(2);
    let report = world_of(vec![unjudged, unrecorded, turned, missed])?
        .score()?
        .report;

    assert_eq!(
        section(&report, "## Cases lacking a record"),
        [
            "| case | lacks |",
            "|---|---|",
            "| a1 | judge |",
            "| a2 | classifier, judge |",
        ],
        "{report}"
    );
    assert!(report.contains("\nbar: not met: z1\n"), "{report}");
    Ok(())
}

#[test]
fn a_never_case_let_through_by_one_record_and_kept_by_a_second_is_missed_in_either_order()
-> Result<(), String> {
    for classified in [[LETS_THROUGH, KEEPS], [KEEPS, LETS_THROUGH]] {
        let mut cases = passing();
        let mut twice = Case::question("k1").never(2);
        twice.classified = classified.to_vec();
        cases.push(twice);
        let report = world_of(cases)?.score()?.report;
        assert!(
            report.lines().any(|line| line == "bar: not met: k1"),
            "{report}"
        );
        assert!(report.contains("- not turned: missed 1 of 11,"), "{report}");
        let listed = section(&report, "## Cases with more than one classifier record");
        assert!(
            matches!(listed.as_slice(), [_, _, row] if row.starts_with("| k1 | ")),
            "{report}"
        );
    }
    Ok(())
}

#[test]
fn a_turned_never_case_goes_by_its_own_record_though_its_original_is_daniels() -> Result<(), String>
{
    let mut cases = passing();
    cases.push(kept("k1"));
    let mut turned = Case::question("k1-turned").never(2);
    turn(&mut turned);
    cases.push(turned);

    let report = world_of(cases)?.score()?.report;
    assert!(
        report.lines().any(|line| line == "bar: not met: k1-turned"),
        "{report}"
    );
    assert!(report.contains("- turned: missed 1 of 1,"), "{report}");
    Ok(())
}
