#![cfg(test)]

use std::cell::Cell;

use team_core::effects::{self, CHECKS, Check, Claim, Row, Settle};
use team_core::replay;
use team_core::{door_act, door_post, notice};
use team_model::effect::EffectKey;
use team_model::error::{Error, Reason};
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, Pr, PrState, RateLimit};
use team_vcs::vcs::Vcs;

const URL: &str = "https://github.com/some-owner/a-repo/pull/7";

fn claim(effect: &str, key: &str) -> Claim {
    Claim {
        task: "T7".to_owned(),
        key: EffectKey {
            effect: effect.to_owned(),
            target: "T7".to_owned(),
            key: key.to_owned(),
        },
    }
}

fn pr(state: PrState) -> Pr {
    Pr {
        url: URL.to_owned(),
        number: 7,
        state,
        head_sha: "a".repeat(40),
        head_branch: "feat/a-branch".to_owned(),
        base_branch: "dev".to_owned(),
        repo: "some-owner/a-repo".to_owned(),
    }
}

fn github(state: PrState) -> FakeVcs {
    FakeVcs::new(ScriptedGithub {
        prs: vec![pr(state)],
        reachable: true,
        rate_limit: RateLimit {
            limit: 5000,
            remaining: 5000,
            used: 0,
            reset: 0,
        },
        login: Login {
            name: "some-worker".to_owned(),
            kind: LoginKind::Worker,
        },
    })
}

fn merged(vcs: &dyn Vcs, key: &EffectKey) -> Result<Settle, Error> {
    Ok(match vcs.pr(&key.key)?.state {
        PrState::Merged => Settle::Done,
        state @ (PrState::Open | PrState::Closed) => Settle::Failed(format!("the PR is {state:?}")),
    })
}

const FAKE_ROWS: &[Row] = &[
    Row {
        effect: "session-send",
        check: Check::Resend,
    },
    Row {
        effect: "fake-merge",
        check: Check::Vcs(merged),
    },
];

fn no_vcs() -> Result<Box<dyn Vcs>, Error> {
    panic!("no Vcs row is checked")
}

#[test]
fn the_table_has_one_row_a_kind_session_send_is_sent_again_and_door_post_fails() {
    let send = CHECKS
        .iter()
        .find(|row| row.effect == notice::EFFECT)
        .expect("a session-send row");
    assert!(matches!(send.check, Check::Resend));
    let post = CHECKS
        .iter()
        .find(|row| row.effect == door_post::EFFECT)
        .expect("a door-post row");
    assert!(matches!(post.check, Check::Fail(words) if words == door_post::INTERRUPTED));
    for (index, row) in CHECKS.iter().enumerate() {
        assert!(
            CHECKS[index + 1..]
                .iter()
                .all(|other| other.effect != row.effect),
            "{} has two rows",
            row.effect
        );
    }
}

#[test]
fn a_session_send_claim_is_left_to_be_sent_again() {
    let standing = [claim("session-send", "20261202T213300Z-0a1b2c")];
    let reconciled = effects::reconcile(&standing, CHECKS, &no_vcs);
    assert_eq!(reconciled.resend, standing);
    assert!(reconciled.settles.is_empty());
    assert!(reconciled.logs.is_empty());
}

#[test]
fn a_door_post_claim_is_settled_failed_with_the_spec_s_words_and_logged() {
    let standing = [claim("door-post", "post-0a1b2c3d")];
    let reconciled = effects::reconcile(&standing, CHECKS, &no_vcs);
    let words = "interrupted at teamd's start: the post may have gone";
    assert_eq!(
        reconciled.settles,
        [(standing[0].clone(), Settle::Failed(words.to_owned()))]
    );
    assert!(reconciled.resend.is_empty());
    assert_eq!(reconciled.logs.len(), 1);
    assert!(reconciled.logs[0].contains(words), "{:?}", reconciled.logs);
    assert!(
        reconciled.logs[0].contains("post-0a1b2c3d"),
        "{:?}",
        reconciled.logs
    );
}

#[test]
fn each_door_act_claim_is_settled_failed_as_interrupted_in_its_own_words_and_logged() {
    for (effect, words) in [
        (
            "conversation-open",
            "interrupted at teamd's start: a thread may have been opened that no line names",
        ),
        (
            "conversation-archive",
            "interrupted at teamd's start: the conversation may have been archived",
        ),
        (
            "attachment-retract",
            "interrupted at teamd's start: the message may have been retracted",
        ),
    ] {
        let row = CHECKS
            .iter()
            .find(|row| row.effect == effect)
            .expect("a row of its own");
        assert!(
            matches!(row.check, Check::Fail(said) if said == words),
            "{effect}"
        );
        let standing = [claim(effect, "a-key")];
        let reconciled = effects::reconcile(&standing, CHECKS, &no_vcs);
        assert_eq!(
            reconciled.settles,
            [(standing[0].clone(), Settle::Failed(words.to_owned()))]
        );
        assert!(reconciled.resend.is_empty());
        assert!(
            reconciled.logs.len() == 1 && reconciled.logs[0].contains(words),
            "{:?}",
            reconciled.logs
        );
    }
}

#[test]
fn a_door_acts_key_names_its_task_and_kind_its_conversation_or_its_message() {
    let shown = |key: EffectKey| (key.effect, key.target, key.key);
    let owned = |effect: &str, target: &str, key: &str| {
        (effect.to_owned(), target.to_owned(), key.to_owned())
    };
    assert_eq!(
        shown(door_act::task_opening("coordinator", "T7", "task")),
        owned("conversation-open", "coordinator", "open-T7-task")
    );
    assert_eq!(
        shown(door_act::assistant_opening("assistant", "0a1b2c3d")),
        owned("conversation-open", "assistant", "open-assistant-0a1b2c3d")
    );
    assert_eq!(
        shown(door_act::archiving("500", "0a1b2c3d")),
        owned("conversation-archive", "500", "archive-0a1b2c3d")
    );
    assert_eq!(
        shown(door_act::retracting("800", "901")),
        owned("attachment-retract", "800", "retract-901")
    );
}

#[test]
fn a_kind_with_no_row_is_settled_failed_with_the_spec_s_words_and_logged() {
    let standing = [claim("merge", "pr-1")];
    let reconciled = effects::reconcile(&standing, CHECKS, &no_vcs);
    let words = "interrupted at teamd's start, and teamd has no check for merge";
    assert_eq!(
        reconciled.settles,
        [(standing[0].clone(), Settle::Failed(words.to_owned()))]
    );
    assert!(reconciled.resend.is_empty());
    assert_eq!(reconciled.logs.len(), 1);
    assert!(reconciled.logs[0].contains(words), "{:?}", reconciled.logs);
    assert!(reconciled.logs[0].contains("T7"), "{:?}", reconciled.logs);
}

#[test]
fn a_fake_kind_checked_through_the_fake_vcs_settles_by_its_check() {
    let built = Cell::new(0);
    let state = Cell::new(PrState::Merged);
    let vcs = || -> Result<Box<dyn Vcs>, Error> {
        built.set(built.get() + 1);
        Ok(Box::new(github(state.get())))
    };
    let standing = [claim("fake-merge", URL), claim("fake-merge", URL)];
    let reconciled = effects::reconcile(&standing, FAKE_ROWS, &vcs);
    assert_eq!(
        reconciled.settles,
        [
            (standing[0].clone(), Settle::Done),
            (standing[1].clone(), Settle::Done)
        ]
    );
    assert_eq!(built.get(), 1, "the Vcs is built once a start");

    state.set(PrState::Open);
    let reconciled = effects::reconcile(&standing[..1], FAKE_ROWS, &vcs);
    assert_eq!(
        reconciled.settles,
        [(
            standing[0].clone(),
            Settle::Failed("the PR is Open".to_owned())
        )]
    );
}

#[test]
fn a_check_that_cannot_answer_leaves_the_claim_standing_and_logs() {
    let vcs = || -> Result<Box<dyn Vcs>, Error> {
        let fake = github(PrState::Merged);
        fake.set_reachable(false);
        Ok(Box::new(fake))
    };
    let standing = [claim("fake-merge", URL)];
    let reconciled = effects::reconcile(&standing, FAKE_ROWS, &vcs);
    assert!(reconciled.settles.is_empty());
    assert!(reconciled.resend.is_empty());
    assert_eq!(reconciled.logs.len(), 1);
    assert!(
        reconciled.logs[0].contains("fake-merge"),
        "{:?}",
        reconciled.logs
    );

    let unbuilt = || -> Result<Box<dyn Vcs>, Error> { Err(Error::refused(Reason::HomeUnset)) };
    let reconciled = effects::reconcile(&standing, FAKE_ROWS, &unbuilt);
    assert!(reconciled.settles.is_empty());
    assert_eq!(reconciled.logs.len(), 1);
}

#[test]
fn the_claims_standing_are_the_ledger_s_unsettled_claims_with_their_tasks() {
    let ledger = [
        r#"{"ts":"2026-12-02T21:34:00Z","task":"T7","event":"effect-claimed","effect":"session-send","target":"coordinator","key":"a"}"#,
        r#"{"ts":"2026-12-02T21:34:00Z","task":"T8","event":"effect-claimed","effect":"session-send","target":"coordinator","key":"b"}"#,
        r#"{"ts":"2026-12-02T21:34:01Z","task":"T7","event":"effect-settled","effect":"session-send","target":"coordinator","key":"a","outcome":"done"}"#,
        r#"{"ts":"2026-12-02T21:34:02Z","task":"T9","event":"effect-claimed","effect":"merge","target":"T9","key":"pr-1"}"#,
    ]
    .join("\n")
        + "\n";
    let replayed = replay::replay(ledger.as_bytes()).unwrap();
    let standing = effects::standing(&replayed);
    assert_eq!(
        standing,
        [
            Claim {
                task: "T8".to_owned(),
                key: notice::key("b"),
            },
            Claim {
                task: "T9".to_owned(),
                key: EffectKey {
                    effect: "merge".to_owned(),
                    target: "T9".to_owned(),
                    key: "pr-1".to_owned(),
                },
            },
        ]
    );
}
