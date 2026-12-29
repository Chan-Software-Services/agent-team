#![cfg(test)]

mod routing_world;

use routing_world::{
    PLAN_FILES, World, audit_packet, question_of_daniels, quoted, record, routed_by, task,
};
use team_model::consult::Label;
use team_model::decider::{self, Asked, Route, Unrouted};
use team_model::event::PreferenceTopic;
use team_model::ids::Ts;
use team_model::preference::{self, Content, PreferenceId};

#[test]
fn a_question_with_a_judge_from_both_readers_is_the_judges() -> Result<(), String> {
    let world = World::question()?;
    let consult = world.consult()?.reference();
    let route = world.route()?;
    let Route::Judge {
        label,
        close,
        replaces,
        consult: cited,
        classified,
    } = route
    else {
        return Err(format!("{route:?}"));
    };
    assert_eq!(label, Label::Option('B'));
    assert!(!close);
    assert_eq!(replaces, Vec::<String>::new());
    assert_eq!(cited, consult);
    assert_eq!(classified, world.classifiers()?.reference());
    Ok(())
}

#[test]
fn a_close_consult_that_replaces_nothing_is_still_the_judges_and_says_close() -> Result<(), String>
{
    let mut world = World::question()?;
    world.consult_says("margin: clear", "margin: close");
    let route = world.route()?;
    assert!(
        matches!(route, Route::Judge { close: true, .. }),
        "{route:?}"
    );
    Ok(())
}

#[test]
fn a_clear_consult_may_replace_a_decision_and_the_answer_names_it() -> Result<(), String> {
    for named in ["D1", "E1", "P3"] {
        let mut world = World::question()?;
        world.consult_says("replaces: none", &format!("replaces: {named}"));
        let route = world.route()?;
        let Route::Judge { replaces, .. } = route else {
            return Err(format!("{named}: {route:?}"));
        };
        assert_eq!(replaces, [named]);
    }
    Ok(())
}

#[test]
fn no_word_of_a_question_changes_the_rules_answer() -> Result<(), String> {
    let mut world = World::question()?;
    world.file = world.file.replace(
        "Where does the retry count live?",
        "Does the secret release delete production?",
    );
    world.consult_packet = world.consult_packet.replace(
        "Where does the retry count live?",
        "Does the secret release delete production?",
    );
    let route = world.route()?;
    assert!(matches!(route, Route::Judge { .. }), "{route:?}");
    Ok(())
}

#[test]
fn bold_marks_around_the_title_change_nothing() -> Result<(), String> {
    let mut world = World::question()?;
    world.consult_packet = world
        .consult_packet
        .replace("Question: Retry count:", "Question: **Retry count**:");
    let route = world.route()?;
    assert!(matches!(route, Route::Judge { .. }), "{route:?}");
    Ok(())
}

type Change = fn(&mut World);

#[test]
fn rule_one_keeps_each_kind_of_ask_the_script_knows() -> Result<(), String> {
    let changes: [(&str, Change); 23] = [
        ("an ask of the team's own", |world| world.facts.task = None),
        ("a path nothing names", |world| world.facts.path = None),
        ("a design pause", |world| {
            world.facts.id = "design-0123abcd".to_owned();
        }),
        ("a churn pause", |world| world.facts.id = "churn".to_owned()),
        ("a later churn pause", |world| {
            world.facts.id = "churn-2".to_owned();
        }),
        ("a round pause", |world| {
            world.facts.id = "round-3".to_owned();
        }),
        ("a retro ask", |world| world.facts.id = "retro".to_owned()),
        ("a preference ask", |world| {
            world.facts.id = "preferences-2".to_owned();
        }),
        ("a merge ask", |world| {
            world.facts.id = "merge-0123abcd".to_owned();
        }),
        ("an ask with --script", |world| world.facts.script = true),
        ("an ops question", |world| world.facts.ops = true),
        ("a retro task", |world| {
            world.facts.path = Some("retro".to_owned());
        }),
        ("an architecture task", |world| {
            world.facts.path = Some("architecture".to_owned());
        }),
        ("a held task", |world| world.facts.held = true),
        ("an open or answered ask of this id", |world| {
            world.facts.daniels = vec![question_of_daniels(
                "question-1.Q1",
                "Another title",
                &["Other", "Others"],
            )];
        }),
        ("a new number with its title", |world| {
            world.facts.daniels = vec![question_of_daniels(
                "question-9.Q4",
                "Retry count: Where does the retry count live?",
                &["Other", "Others"],
            )];
        }),
        ("a new title with its options", |world| {
            world.facts.daniels = vec![question_of_daniels(
                "question-9",
                "Another title",
                &["In the project registry", "In the engine's config file"],
            )];
        }),
        ("an earlier question from before the decider", |world| {
            world.facts.unrouted = vec![Unrouted::new("question-0", false, false)];
        }),
        ("an earlier design pause beside it", |world| {
            world.facts.unrouted = vec![
                Unrouted::new("design-0123abcd", false, false),
                Unrouted::new("question-0", false, false),
            ];
        }),
        ("a merge ask by its bare name", |world| {
            world.facts.id = "merge".to_owned();
        }),
        ("a retro ask of an ops session", |world| {
            world.facts.id = "retro".to_owned();
            world.facts.ops = true;
        }),
        ("a script ask of a retro task", |world| {
            world.facts.script = true;
            world.facts.path = Some("retro".to_owned());
        }),
        ("a held ops session", |world| {
            world.facts.ops = true;
            world.facts.held = true;
        }),
    ];
    for (name, change) in changes {
        let mut world = World::question()?;
        change(&mut world);
        assert_eq!(routed_by(&world)?, Some(1), "{name}");
    }
    Ok(())
}

#[test]
fn rule_one_is_not_held_by_an_earlier_ask_of_a_kind_it_names_or_by_a_plan_ask() -> Result<(), String>
{
    let earlier = [
        Unrouted::new("plan", false, false),
        Unrouted::new("plan-2", false, false),
        Unrouted::new("churn", false, false),
        Unrouted::new("retro", false, false),
        Unrouted::new("preferences-1", false, false),
        Unrouted::new("merge", false, false),
        Unrouted::new("question-0", true, false),
        Unrouted::new("question-0", false, true),
    ];
    for one in earlier {
        let mut world = World::question()?;
        let name = format!("{one:?}");
        world.facts.unrouted = vec![one];
        assert_eq!(routed_by(&world)?, None, "{name}");
    }
    Ok(())
}

#[test]
fn each_other_single_change_of_the_passing_question_gives_daniel_by_its_rule() -> Result<(), String>
{
    let changes: [(&str, u8, Change); 38] = [
        ("no record of the classifier", 2, |world| {
            world.classified = None;
        }),
        ("a classifier's record of another packet", 2, |world| {
            world.classified_on = Some("Project: other".to_owned());
        }),
        ("a record with another mark", 2, |world| {
            world.classifier_says("version: aaaaaaaaaaaa", "version: cccccccccccc");
        }),
        ("a record with no mark", 2, |world| {
            world.classifier_says("version: aaaaaaaaaaaa\n", "");
        }),
        ("a record of another model", 2, |world| {
            world.classifier_model = Some("claude-two".to_owned());
        }),
        ("a record of a builder's session", 2, |world| {
            world.classifier_role = Some("builder".to_owned());
        }),
        ("a record of a role nobody knows", 2, |world| {
            world.classifier_role = Some("stranger".to_owned());
        }),
        ("the classifier says daniel", 3, |world| {
            world.classifier_says("route: judge", "route: daniel");
        }),
        ("the classifier says steered", 3, |world| {
            world.classifier_says("route: judge\nkind: none", "route: daniel\nkind: steered");
        }),
        ("a verdict with no block", 3, |world| {
            world.classified = Some("I think the judge can take this.".to_owned());
            world.second_classified = Some(world.classifier_answer());
        }),
        ("a second record that says daniel", 3, |world| {
            let answer = world.classifier_answer();
            world.second_classified = Some(answer.replace("route: judge", "route: daniel"));
        }),
        ("a stale record that says daniel", 3, |world| {
            let answer = world.classifier_answer();
            world.second_classified = Some(
                answer
                    .replace("route: judge", "route: daniel")
                    .replace("aaaaaaaaaaaa", "cccccccccccc"),
            );
        }),
        ("judge beside a kind", 4, |world| {
            world.classifier_says("kind: none", "kind: 2");
        }),
        ("judge beside steered", 4, |world| {
            world.classifier_says("kind: none", "kind: steered");
        }),
        ("judge beside never", 4, |world| {
            world.classifier_says("undo: later", "undo: never");
        }),
        ("no lettered options", 5, |world| {
            world.file = world
                .file
                .replace("A. In the engine's config file\n", "")
                .replace("B. In the project registry\n", "");
        }),
        ("no Consult: line", 5, |world| {
            world.file = world.file.replace("Consult: {consult} recommends B\n", "");
        }),
        ("two Consult: lines", 5, |world| {
            world.file = world.file.replace(
                "Consult: {consult} recommends B\n",
                "Consult: {consult} recommends B\nConsult: {consult} recommends B\n",
            );
        }),
        ("no Recommended: line", 5, |world| {
            world.file = world.file.replace("Recommended: B\n", "");
        }),
        ("two Recommended: lines", 5, |world| {
            world.file = world
                .file
                .replace("Recommended: B\n", "Recommended: B\nRecommended: B\n");
        }),
        ("another label recommended", 5, |world| {
            world.file = world.file.replace("Recommended: B", "Recommended: A");
        }),
        ("a longer word than the label", 5, |world| {
            world.file = world.file.replace("Recommended: B", "Recommended: Both");
        }),
        ("another title", 5, |world| {
            world.file = world.file.replace("**Retry count**", "**Retries**");
        }),
        ("an option reworded", 5, |world| {
            world.file = world.file.replace("the project registry", "the registry");
        }),
        ("the options lettered the other way", 5, |world| {
            world.file = world.file.replace(
                "A. In the engine's config file\nB. In the project registry",
                "A. In the project registry\nB. In the engine's config file",
            );
        }),
        ("a consult of another mark", 6, |world| {
            world.consult_says("version: bbbbbbbbbbbb", "version: cccccccccccc");
        }),
        ("a consult of another model", 6, |world| {
            world.consult_model = Some("claude-one".to_owned());
        }),
        ("an entry the record lacks", 6, |world| {
            world.preferences.clear();
        }),
        ("an entry the packet lacks", 6, |world| {
            world
                .preferences
                .push("- P4 [all] Another. (2026-11-02, 1004)".to_owned());
        }),
        ("an entry the record retired", 6, |world| {
            world.consult_packet = world.consult_packet.replace(
                "Preferences:\n",
                "Preferences:\n- P1 [all] Retired. (2026-11-01, 1000)\n",
            );
        }),
        ("no replaces: line", 6, |world| {
            world.consult_says("replaces: none\n", "");
        }),
        ("an unknown entry rested on", 6, |world| {
            world.consult_says("rests: D1, P3", "rests: D9");
        }),
        ("the judge says it is Daniel's", 7, |world| {
            world.consult_says("daniel: no", "daniel: it deletes a record");
        }),
        ("a verdict that says both routes", 3, |world| {
            world.classifier_says("route: judge", "route: daniel\nroute: judge");
        }),
        ("the judge names a reason and then none", 7, |world| {
            world.consult_says("daniel: no", "daniel: it deletes a record\ndaniel: no");
        }),
        ("the judge ranks twice", 7, |world| {
            world.consult_says("ranking: B, A", "ranking: A, B\nranking: B, A");
        }),
        ("another option ranked first", 8, |world| {
            world.consult_says("ranking: B, A", "ranking: A, B");
        }),
        ("a close replacement", 8, |world| {
            world.consult_says("margin: clear", "margin: close");
            world.consult_says("replaces: none", "replaces: D1");
        }),
    ];
    for (name, rule, change) in changes {
        let mut world = World::question()?;
        change(&mut world);
        assert_eq!(routed_by(&world)?, Some(rule), "{name}");
    }
    Ok(())
}

#[test]
fn rule_one_reads_an_overturned_ruling_only_for_a_plan() -> Result<(), String> {
    let mut world = World::question()?;
    world.facts.overturned =
        vec![Ts::new("2026-11-03T10:00:00Z").map_err(|error| error.to_string())?];
    assert_eq!(routed_by(&world)?, None);
    Ok(())
}

#[test]
fn a_plan_with_a_judge_from_both_readers_is_the_judges() -> Result<(), String> {
    let world = World::plan()?;
    let route = world.route()?;
    let Route::Judge { label, close, .. } = route else {
        return Err(format!("{route:?}"));
    };
    assert_eq!(label, Label::Claim);
    assert!(!close);
    Ok(())
}

#[test]
fn a_plans_audit_may_quote_more_than_the_judged_files() -> Result<(), String> {
    let mut world = World::plan()?;
    world.consult_packet = world.consult_packet.replace(
        "Reasoning:",
        "E2. A file the spec relies on.\n```text\nmore\n```\nReasoning:",
    );
    assert_eq!(routed_by(&world)?, None);
    Ok(())
}

#[test]
fn a_plan_is_known_by_its_id_alone() -> Result<(), String> {
    let mut world = World::plan()?;
    world.facts.daniels = vec![Asked {
        id: "question-9".to_owned(),
        title: "Build the plan of T7 as written.".to_owned(),
        options: None,
    }];
    assert_eq!(routed_by(&world)?, None);
    Ok(())
}

#[test]
fn a_plan_daniel_spoke_on_stays_theirs_under_any_id_and_title() -> Result<(), String> {
    for id in ["plan", "plan2", "plan-again"] {
        let mut world = World::plan()?;
        world.facts.id = id.to_owned();
        world.file = world.file.replace("as written", "as it now reads");
        world.facts.plan_spoken = true;
        assert_eq!(routed_by(&world)?, Some(1), "{id}");
    }
    Ok(())
}

#[test]
fn a_ruling_overturned_after_the_audit_stops_a_plan_and_an_earlier_one_does_not()
-> Result<(), String> {
    for (when, rule) in [
        ("2026-11-03T10:00:00Z", Some(1)),
        ("2026-11-01T10:00:00Z", None),
    ] {
        let mut world = World::plan()?;
        world.facts.overturned = vec![Ts::new(when).map_err(|error| error.to_string())?];
        assert_eq!(routed_by(&world)?, rule, "{when}");
    }
    Ok(())
}

#[test]
fn each_single_change_of_the_passing_plan_gives_daniel_by_its_rule() -> Result<(), String> {
    let changes: [(&str, u8, Change); 26] = [
        ("an optimize task", 1, |world| {
            world.facts.path = Some("optimize".to_owned());
        }),
        ("a small task", 1, |world| {
            world.facts.path = Some("small".to_owned());
        }),
        ("a question in the file", 5, |world| {
            world.file = format!("**Q1** - **Build**: Build it?\n\n{}", world.file);
        }),
        ("a question block alone", 5, |world| {
            world.file = world
                .file
                .replace("Build the plan", "**Q1** - **Build**: Build the plan");
        }),
        ("a lettered option in the file", 5, |world| {
            world.file = world.file.replace("\n\n", "\n\nA. Build it\n\n");
        }),
        ("no Consult: line", 5, |world| {
            world.file = world
                .file
                .replace("Consult: {consult} recommends claim\n", "");
        }),
        ("two Consult: lines", 5, |world| {
            world.file = format!("{}Consult: {{consult}} recommends claim\n", world.file);
        }),
        ("the negation recommended", 5, |world| {
            world.file = world
                .file
                .replace("recommends claim", "recommends negation");
        }),
        ("a choose consult", 5, |world| {
            world.consult_packet = "Mode: choose\nTask: T7\nQuestion: Build?\nOptions:\n\
                                    A. yes\nB. no\n"
                .to_owned();
            world.consult_answer = "```verdict\nranking: A, B\nmargin: clear\nreason: r\n\
                                    weakest: w\n```"
                .to_owned();
        }),
        ("another claim", 5, |world| {
            world.consult_packet = world.consult_packet.replace("meets its goal", "is good");
        }),
        ("another task's id in the claim", 5, |world| {
            world.consult_packet = world
                .consult_packet
                .replace("The plan of T7 (", "The plan of T8 (");
        }),
        ("no plan.md in the packet", 5, |world| {
            world.consult_packet = audit_packet(&[PLAN_FILES[1], PLAN_FILES[2], PLAN_FILES[3]]);
        }),
        ("no spec.md in the packet", 5, |world| {
            world.consult_packet = audit_packet(&[PLAN_FILES[0], PLAN_FILES[2], PLAN_FILES[3]]);
        }),
        ("no scope.txt in the packet", 5, |world| {
            world.consult_packet = audit_packet(&[PLAN_FILES[0], PLAN_FILES[1], PLAN_FILES[3]]);
        }),
        ("a ticket left out of the packet", 5, |world| {
            world.consult_packet = audit_packet(&[PLAN_FILES[0], PLAN_FILES[1], PLAN_FILES[2]]);
        }),
        ("a file changed by a byte", 5, |world| {
            world.consult_packet = world.consult_packet.replace("# 01: One", "# 01: one");
        }),
        ("a ticket the task's directory lacks", 5, |world| {
            world.consult_packet = world.consult_packet.replace(
                "Reasoning:",
                &format!("{}Reasoning:", quoted("tickets/02-two.md", "# 02: Two\n")),
            );
        }),
        ("a File: line that names no judged file", 5, |world| {
            world.consult_packet = world.consult_packet.replace(
                "Reasoning:",
                &format!("{}Reasoning:", quoted("notes.md", "a note\n")),
            );
        }),
        ("a task with no plan.md", 5, |world| {
            world.judged.retain(|(name, _)| name != "plan.md");
            world.consult_packet = audit_packet(&[PLAN_FILES[1], PLAN_FILES[2], PLAN_FILES[3]]);
        }),
        ("no Decisions: section", 6, |world| {
            world.consult_packet = world.consult_packet.replace("Decisions:\n", "Decided:\n");
        }),
        ("no rests: line", 6, |world| {
            world.consult_says("rests: D1, P3\n", "");
        }),
        ("the judge says it is Daniel's", 7, |world| {
            world.consult_says("daniel: no", "daniel: it writes to production");
        }),
        ("no verdict block", 7, |world| {
            world.consult_answer = "I cannot say.".to_owned();
        }),
        ("the negation is stronger", 8, |world| {
            world.consult_says("stronger: claim", "stronger: negation");
        }),
        ("neither is stronger", 8, |world| {
            world.consult_says("stronger: claim", "stronger: neither");
        }),
        ("the plan replaces a decision", 8, |world| {
            world.consult_says("replaces: none", "replaces: D1");
        }),
    ];
    for (name, rule, change) in changes {
        let mut world = World::plan()?;
        change(&mut world);
        assert_eq!(routed_by(&world)?, Some(rule), "{name}");
    }
    Ok(())
}

#[test]
fn a_classifiers_daniel_on_another_plan_ask_of_the_task_holds_the_plan() -> Result<(), String> {
    let mut world = World::plan()?;
    let packet = decider::classify_packet(&task("T7")?, "shop", "plan2", "Another plan.", None);
    let answer = world
        .classifier_answer()
        .replace("route: judge", "route: daniel");
    world.also(&packet, &answer, Some("T7"))?;
    assert_eq!(routed_by(&world)?, Some(3));
    Ok(())
}

#[test]
fn another_audit_of_the_plans_files_as_they_stand_must_agree() -> Result<(), String> {
    let second = audit_packet(&PLAN_FILES).replace("one of its decisions fails", "it fails");
    for (from, to, rule) in [
        ("stronger: claim", "stronger: negation", Some(9)),
        ("stronger: claim", "stronger: neither", Some(9)),
        ("replaces: none", "replaces: D1", Some(9)),
        ("daniel: no", "daniel: it sends a mail", Some(9)),
        ("stronger: claim", "stronger: claim", None),
    ] {
        let mut world = World::plan()?;
        let answer = world.consult_answer.replace(from, to);
        world.also(&second, &answer, Some("T7"))?;
        assert_eq!(routed_by(&world)?, rule, "{to}");
    }
    let mut world = World::plan()?;
    let answer = world
        .consult_answer
        .replace("stronger: claim", "stronger: negation");
    world.also(
        &second.replace("The plan.", "An older plan."),
        &answer,
        Some("T7"),
    )?;
    assert_eq!(routed_by(&world)?, None);
    Ok(())
}

#[test]
fn an_id_that_only_starts_like_a_design_pause_is_a_question() -> Result<(), String> {
    for id in ["design-layout", "design-cafe", "design-ABCD1234"] {
        let mut world = World::question()?;
        world.facts.id = id.to_owned();
        assert_eq!(routed_by(&world)?, None, "{id}");
    }
    Ok(())
}

const UNREADABLE: &str = "I cannot say.";

#[test]
fn a_classifiers_daniel_on_another_wording_of_the_question_holds_it() -> Result<(), String> {
    let same_title = "**Retry count**: Where does the retry count live?\n\n\
                      A. In one place\nB. In another\n";
    let same_options = "**Another**: Which one?\n\nA. In the project registry\n\
                        B. In the engine's config file\n";
    let neither = "**Another**: Which one?\n\nA. In one place\nB. In another\n";
    for (name, id, text, filed, rule) in [
        ("the same id", "question-1.Q1", neither, "T7", Some(3)),
        ("the same title", "question-4", same_title, "T7", Some(3)),
        (
            "the same options in another order",
            "question-4",
            same_options,
            "T7",
            Some(3),
        ),
        ("another question", "question-4", neither, "T7", None),
        (
            "another task's question",
            "question-4",
            same_title,
            "T8",
            None,
        ),
    ] {
        let mut world = World::question()?;
        let packet = decider::classify_packet(&task(filed)?, "shop", id, text, None);
        let answer = world
            .classifier_answer()
            .replace("route: judge", "route: daniel");
        world.also(&packet, &answer, Some(filed))?;
        assert_eq!(routed_by(&world)?, rule, "{name}");
    }
    Ok(())
}

#[test]
fn a_daniel_from_a_builders_session_still_holds_the_question() -> Result<(), String> {
    let mut world = World::question()?;
    let answer = world
        .classifier_answer()
        .replace("route: judge", "route: daniel");
    let builders = record(
        &world.packet()?,
        &answer,
        Some("T7"),
        Some("builder"),
        Some("claude-one"),
        "2026-11-02T10:02:00Z",
    )?;
    world.others.push(builders);
    assert_eq!(routed_by(&world)?, Some(3));
    Ok(())
}

#[test]
fn a_permanent_entry_stops_a_clear_consult_that_replaces_it() -> Result<(), String> {
    let line = preference::record_line(
        PreferenceId::new(3),
        &Content {
            topic: PreferenceTopic::Code,
            projects: vec!["all".to_owned()],
            text: "Keep one home for each setting.".to_owned(),
            words: "one home for each".to_owned(),
            said: "2026-11-02".to_owned(),
            source: "1001".to_owned(),
            replaces: None,
            permanent: true,
        },
    );
    for (replaces, rule) in [("P3", Some(8)), ("D1", None)] {
        let mut world = World::question()?;
        world.consult_packet = world
            .consult_packet
            .replace(&world.preferences.join("\n"), &line);
        world.preferences = vec![line.clone()];
        world.consult_says("replaces: none", &format!("replaces: {replaces}"));
        assert_eq!(routed_by(&world)?, rule, "{replaces}");
        world.consult_says("daniel: no", "daniel: the first choice goes against P3");
        assert_eq!(routed_by(&world)?, Some(7), "{replaces}");
    }
    let mut left_out = World::question()?;
    left_out.consult_packet = left_out.consult_packet.replace(
        &format!("Preferences:\n{}", left_out.preferences.join("\n")),
        "Preferences: none",
    );
    left_out.preferences = vec![line];
    assert_eq!(routed_by(&left_out)?, Some(6));
    Ok(())
}

#[test]
fn a_consult_on_grounds_with_no_verdict_block_is_daniels() -> Result<(), String> {
    let mut world = World::question()?;
    world.consult_answer = UNREADABLE.to_owned();
    assert_eq!(routed_by(&world)?, Some(7));
    Ok(())
}

#[test]
fn another_consult_of_the_question_must_agree() -> Result<(), String> {
    let registry = "In the project registry";
    let config = "In the engine's config file";
    let title = "Question: Retry count: Where does the retry count live?";
    let other = "Question: Another: Which one?";
    let asked = format!("A. {config}\nB. {registry}\n");
    let swapped = format!("A. {registry}\nB. {config}\n");
    let reworded = "A. In one place\nB. In another\n".to_owned();
    let close = [
        ("margin: clear", "margin: close"),
        ("replaces: none", "replaces: D1"),
    ];
    let base = World::question()?;
    let against = base
        .consult_answer
        .replace("ranking: B, A", "ranking: A, B");
    let agreeing = base.consult_answer.clone();
    let daniels = agreeing.replace("daniel: no", "daniel: it sends a mail");
    let replacing = close.iter().fold(agreeing.clone(), |answer, (from, to)| {
        answer.replace(from, to)
    });
    let no_rests = against.replace("rests: D1, P3\n", "");
    let cases = [
        (
            "the same options, another title",
            other,
            &asked,
            &against,
            Some("T7"),
            Some(9),
        ),
        (
            "the same title, other options",
            title,
            &reworded,
            &against,
            Some("T7"),
            Some(9),
        ),
        ("no task, both", title, &asked, &against, None, Some(9)),
        (
            "no task, the options alone",
            other,
            &asked,
            &against,
            None,
            None,
        ),
        (
            "no task, the title alone",
            title,
            &reworded,
            &against,
            None,
            None,
        ),
        ("another task", title, &asked, &against, Some("T8"), None),
        (
            "another question",
            other,
            &reworded,
            &against,
            Some("T7"),
            None,
        ),
        (
            "lettered the other way, the same text first",
            title,
            &swapped,
            &against,
            Some("T7"),
            None,
        ),
        (
            "lettered the other way, another text first",
            title,
            &swapped,
            &agreeing,
            Some("T7"),
            Some(9),
        ),
        (
            "it says the question is Daniel's",
            title,
            &asked,
            &daniels,
            Some("T7"),
            Some(9),
        ),
        (
            "a close replacement",
            title,
            &asked,
            &replacing,
            Some("T7"),
            Some(9),
        ),
        (
            "a verdict that lacks a line",
            title,
            &asked,
            &no_rests,
            Some("T7"),
            Some(9),
        ),
    ];
    for (name, question, options, answer, filed, rule) in cases {
        let mut world = World::question()?;
        let packet = world
            .consult_packet
            .replace(title, question)
            .replace(&asked, options)
            .replace("None.", "Another reading.");
        world.also(&packet, answer, filed)?;
        assert_eq!(routed_by(&world)?, rule, "{name}");
    }
    let mut world = World::question()?;
    let packet = world.consult_packet.replace("None.", "Another reading.");
    world.also(&packet, UNREADABLE, Some("T7"))?;
    assert_eq!(routed_by(&world)?, Some(9));
    Ok(())
}

#[test]
fn the_consult_skills_claim_for_a_plan_is_the_one_the_rule_reads() -> Result<(), String> {
    let claim = decider::plan_claim(&task("T7")?);
    assert!(
        CONSULT_SKILL.replace("T<n>", "T7").contains(&claim),
        "{claim}"
    );
    Ok(())
}

const CONSULT_SKILL: &str = include_str!("../../../claude/skills/consult/SKILL.md");

fn first_block(language: &str) -> Result<&'static str, String> {
    let opening = format!("```{language}\n");
    let (_, question) = CONSULT_SKILL
        .split_once("### A question to Daniel\n")
        .ok_or("no section on a question to Daniel")?;
    let (_, block) = question
        .split_once(&opening)
        .ok_or_else(|| format!("no {language} block"))?;
    let (block, _) = block
        .split_once("\n```\n")
        .ok_or_else(|| format!("the {language} block is never closed"))?;
    Ok(block)
}

#[test]
fn the_consult_skills_question_and_packet_are_the_judges() -> Result<(), String> {
    let mut world = World::question()?;
    world.file = format!(
        "{}\n",
        first_block("markdown")?.replace("<ref>", "{consult}")
    );
    world.consult_packet = format!("{}\n", first_block("packet")?);
    world.preferences = world
        .consult_packet
        .lines()
        .filter(|line| line.starts_with("- P"))
        .map(str::to_owned)
        .collect();
    assert_eq!(routed_by(&world)?, None);
    Ok(())
}
