#![cfg(test)]

use std::path::PathBuf;
use std::time::Duration;

use team_model::error::{Class, Reason, TeamdReason};
use teamd::acting::{Acting, STOP};

const SOON: Duration = Duration::from_millis(50);
const WITHIN: Duration = Duration::from_secs(5);

fn acting() -> Acting {
    Acting::new(PathBuf::from("/h/records"))
}

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime")
}

#[test]
fn no_token_is_given_once_the_drain_has_begun_and_the_refusal_is_teamd_not_running() {
    runtime().block_on(async {
        let acting = acting();
        let held = acting.begin().expect("a token before the drain");
        let draining = tokio::spawn({
            let acting = acting.clone();
            async move { acting.drain().await }
        });
        tokio::time::sleep(SOON).await;
        let refused = acting.begin().expect_err("no token during the drain");
        assert_eq!(refused.class, Class::Unavailable);
        assert_eq!(
            refused.reason,
            Reason::Teamd(TeamdReason::TeamdNotRunning(PathBuf::from("/h/records")))
        );
        assert_eq!(acting.held(), 1);
        drop(held);
        tokio::time::timeout(WITHIN, draining)
            .await
            .expect("the drain ends")
            .expect("the drain's task");
        assert!(acting.begin().is_err());
    });
}

#[test]
fn the_drain_ends_when_the_last_token_drops_and_not_before() {
    runtime().block_on(async {
        let acting = acting();
        let first = acting.begin().expect("a token");
        let second = acting.begin().expect("another token");
        let draining = tokio::spawn({
            let acting = acting.clone();
            async move { acting.drain().await }
        });
        drop(first);
        tokio::time::sleep(SOON).await;
        assert!(!draining.is_finished());
        drop(second);
        tokio::time::timeout(WITHIN, draining)
            .await
            .expect("the drain ends")
            .expect("the drain's task");
        assert_eq!(acting.held(), 0);
    });
}

#[test]
fn a_drain_with_no_token_held_ends_at_once() {
    runtime().block_on(async {
        let acting = acting();
        drop(acting.begin().expect("a token"));
        tokio::time::timeout(SOON, acting.drain())
            .await
            .expect("the drain ends at once");
    });
}

#[test]
fn a_handler_that_panics_drops_its_token() {
    runtime().block_on(async {
        let acting = acting();
        let handler = tokio::spawn({
            let acting = acting.clone();
            async move {
                let _token = acting.begin().expect("a token");
                tokio::time::sleep(SOON).await;
                panic!("the handler panics while it holds its token");
            }
        });
        tokio::time::sleep(SOON / 2).await;
        assert_eq!(acting.held(), 1);
        assert!(handler.await.expect_err("the handler panicked").is_panic());
        tokio::time::timeout(WITHIN, acting.drain())
            .await
            .expect("the drain ends");
    });
}

#[test]
fn a_cut_is_seen_by_each_waiter_and_by_one_that_comes_after_it() {
    runtime().block_on(async {
        let acting = acting();
        let waiting = tokio::spawn({
            let acting = acting.clone();
            async move { acting.cut_off().await }
        });
        tokio::time::sleep(SOON).await;
        assert!(!waiting.is_finished());
        acting.cut();
        tokio::time::timeout(WITHIN, waiting)
            .await
            .expect("the waiter sees the cut")
            .expect("the waiter's task");
        tokio::time::timeout(SOON, acting.cut_off())
            .await
            .expect("a later waiter sees it at once");
        assert!(acting.begin().is_err());
    });
}

#[test]
fn the_drain_and_each_bound_of_the_stop_after_it_add_up_to_less_than_the_stop_limit() {
    let total =
        STOP.drain + STOP.loops + STOP.writer + STOP.lease_watch + STOP.connections + STOP.runtime;
    assert_eq!(STOP.total(), total);
    assert_eq!(STOP.drain, Duration::from_secs(240));
    assert!(
        total < team_platform::STOP_LIMIT,
        "{total:?} is not under {:?}",
        team_platform::STOP_LIMIT
    );
    assert_eq!(team_platform::STOP_LIMIT, Duration::from_secs(330));
}
