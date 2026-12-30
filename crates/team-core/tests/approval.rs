#![cfg(test)]

use team_core::approval::{self, Refusal};
use team_model::ids::TaskId;

const APPROVING: &[&str] = &[
    "yes",
    "Yes, and tell me after",
    "ok",
    "Okay, go ahead",
    "approved",
    "T7: approved, run it",
    "1. go ahead",
    "do it as recommended. The rest can stay.",
    "Fix it as recommended. I like repairs without waiting.",
    "run it now please",
    "- Permission granted!",
    "T7, as recommended, thanks",
    "do it as recommended. That’s all.",
];

const APPROVING_OVER_LINES: &[&str] = &[
    "ok.\nRun it now, please.",
    "T7:\napproved",
    "T7\napproved",
    "no idea what the second one is\nyes",
];

const REFUSING: &[&str] = &[
    "ok, fix the script",
    "go ahead, fix that",
    "do it as recommended. Change the path in it.",
    "ok?",
    "ok, wait",
    "ok but tomorrow",
    "ok. Let's wait for Friday.",
    "approved. I think we should wait.",
    "approved. Do it on Monday.",
    "ok. Give me an hour, maybe.",
    "ok. Actually, don't.",
    "approved. If it is safe.",
    "do it as recommended. Let's wait for Friday.",
    "do it as recommended. Give me a moment to check.",
    "do it as recommended. Or is it risky?",
    "do it as recommended, on Monday",
    "do it as recommended. It isn’t safe.",
    "do it as recommended. Tomorrow's better.",
    "do it as recommended. Without the flag. Waiting suits me.",
    "do it as recommended. Not-yet for the second.",
    "do it as recommended-ish",
    "approved - not the second",
    "approved for T8",
    "T8 ok",
    "go ahead with 8",
    "as recommended by whom",
    "approved (the other)",
    "okra",
    "ok-ish",
    "ok'd",
    "looks ok",
    "skip",
    "yesterday's plan",
    "T7yes",
    "1.5 yes",
    "do it as recommended \u{1F44E}",
    "do it as recommended \u{274C}",
    "do it as recommended \u{2753}",
    "do it as recommended\u{FF1F}",
    "do it as recommended. Is that safe\u{FF1F}",
    "do it as recommended. Sure about that \u{2753}",
];

const REFUSING_OVER_LINES: &[&str] = &[
    "approved\nTomorrow, after the release.",
    "Don't run it yet.\nok",
    "Don’t run it yet.\nok",
    "approved\nnot the other",
];

fn t7() -> TaskId {
    TaskId::new("T7").expect("a task id")
}

#[test]
fn an_answer_that_is_a_yes_or_a_plain_approval_approves() {
    let refused: Vec<&str> = APPROVING
        .iter()
        .chain(APPROVING_OVER_LINES)
        .copied()
        .filter(|answer| approval::approves(answer, &t7(), None).is_err())
        .collect();
    assert_eq!(refused, Vec::<&str>::new());
}

#[test]
fn an_answer_that_holds_more_than_an_approval_does_not_approve() {
    let wrong: Vec<&str> = REFUSING
        .iter()
        .chain(REFUSING_OVER_LINES)
        .copied()
        .filter(|answer| {
            approval::approves(answer, &t7(), None) != Err(Refusal::NeitherYesNorPlainApproval)
        })
        .collect();
    assert_eq!(wrong, Vec::<&str>::new());
}

#[test]
fn by_number_each_part_is_read_as_an_answer_of_its_own() {
    let refused: Vec<&str> = APPROVING
        .iter()
        .copied()
        .filter(|answer| approval::approves(&format!("5 {answer}"), &t7(), Some(5)).is_err())
        .collect();
    assert_eq!(refused, Vec::<&str>::new());
    let wrong: Vec<&str> = REFUSING
        .iter()
        .copied()
        .filter(|answer| {
            approval::approves(&format!("5 {answer}"), &t7(), Some(5))
                != Err(Refusal::PartNotApproval(5))
        })
        .collect();
    assert_eq!(wrong, Vec::<&str>::new());
}

#[test]
fn by_number_there_is_a_part_with_the_number_and_every_such_part_approves() {
    let by_five = |answer: &str| approval::approves(answer, &t7(), Some(5));
    assert_eq!(by_five("3 no, 5 ok"), Ok(()));
    assert_eq!(by_five("5 approved"), Ok(()));
    assert_eq!(by_five("5 ok, 5 no"), Err(Refusal::PartNotApproval(5)));
    assert_eq!(by_five("5 ok later"), Err(Refusal::PartNotApproval(5)));
    assert_eq!(by_five("3 ok"), Err(Refusal::NoPart(5)));
    assert_eq!(by_five("yes"), Err(Refusal::NoPart(5)));
}

#[test]
fn by_number_a_plain_approval_runs_only_when_the_whole_answer_is_numbered_parts() {
    let by_five = |answer: &str| {
        approval::approves(answer, &t7(), Some(5)).map_err(|refusal| refusal.to_string())
    };
    let outside =
        Err("it holds text outside its numbered parts, so part 5 needs \"5 yes\"".to_owned());
    for answer in [
        "5 approved\nTomorrow, after the release.",
        "Not yet.\n5 approved",
        "5 yes\n5 ok\nthanks",
        "Not now, 5 ok",
        "Tomorrow, 5 approved",
        "- Not now, 5 ok",
        "3 no\nbut first, 5 ok",
        "and 5 ok",
        "T7 and 5 ok",
        "5 ok\nT7: 5 no",
        "5 ok\n-5 no",
    ] {
        assert_eq!(by_five(answer), outside, "{answer}");
    }
    for answer in [
        "5 ok",
        "- 5 ok",
        "* 5 ok\r\n",
        "5 approved",
        "3 no\n5 approved\n6 ok",
        "T7:\n\n- 5 approved\n",
        "T7, 5 ok",
        "- T7, 5 ok",
        "5 yes\nTomorrow, after the release.",
        "Not now, 5 yes",
    ] {
        assert_eq!(by_five(answer), Ok(()), "{answer}");
    }
}

#[test]
fn a_refusal_says_why() {
    assert_eq!(
        Refusal::NeitherYesNorPlainApproval.to_string(),
        "it is neither a yes nor a plain approval"
    );
    assert_eq!(Refusal::NoPart(5).to_string(), "it has no part numbered 5");
    assert_eq!(
        Refusal::PartNotApproval(5).to_string(),
        "its part 5 is neither a yes nor a plain approval"
    );
}

#[test]
fn a_question_recommends_running_unless_a_recommendation_says_something_else() {
    let running = [
        "Run the sweep?",
        "Run the sweep?\nRecommended: run it, since it only reads",
        "Recommended: run it because it only reads",
        "  Recommended: Run it.",
        "Recommended: run it",
    ];
    for question in running {
        assert!(approval::recommends_running(question), "{question}");
    }
    let other = [
        "Which one?\nRecommended: (a), since it is cheaper",
        "Recommended: wait for the release",
        "Recommended: run it after the release",
        "Recommended: run items",
        "Recommended: run it, since it only reads\nRecommended: (b)",
        "Recommended:",
        "**Recommended:** wait for the release",
        "**Recommended: wait**",
        "recommended: wait",
        "Recommendation: wait",
    ];
    for question in other {
        assert!(!approval::recommends_running(question), "{question}");
    }
}
