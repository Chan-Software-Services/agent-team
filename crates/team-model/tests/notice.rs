#![cfg(test)]

use team_model::item::{NOTICE_SOURCES, NoticeEnd, NoticePost, notice_id, notice_source};

#[test]
fn the_notice_table_holds_notice_jqs_rows_and_teamds_own_sources() {
    let rows: Vec<_> = NOTICE_SOURCES
        .iter()
        .map(|row| {
            (
                row.name,
                row.post,
                row.retry_open,
                row.end,
                row.unposted_end,
                row.retry_end,
                row.holding,
                row.judged_by_teamd,
            )
        })
        .collect();
    let coordinator = NoticePost::Coordinator;
    let digest = NoticePost::Digest;
    assert_eq!(
        rows,
        vec![
            (
                "health",
                coordinator,
                true,
                Some(NoticeEnd::Edit),
                false,
                false,
                true,
                false
            ),
            (
                "offline",
                coordinator,
                false,
                Some(NoticeEnd::Post),
                true,
                false,
                true,
                false
            ),
            (
                "login-refused",
                coordinator,
                true,
                None,
                false,
                false,
                true,
                false
            ),
            (
                "uptime",
                coordinator,
                true,
                Some(NoticeEnd::Post),
                false,
                true,
                true,
                false
            ),
            ("quota", digest, true, None, false, false, false, false),
            ("github", digest, true, None, false, false, false, false),
            ("tmp", digest, true, None, false, false, true, false),
            ("door", coordinator, true, None, false, false, false, true),
            ("word", coordinator, true, None, false, false, false, true),
        ]
    );
}

#[test]
fn a_source_is_found_by_its_name_and_an_unknown_one_is_not() {
    assert_eq!(notice_source("tmp").map(|row| row.name), Some("tmp"));
    assert!(notice_source("nope").is_none());
}

#[test]
fn a_notices_id_is_its_source_alone_for_a_single_notice_else_source_and_key() {
    let single = notice_id("offline", "offline").map(|id| id.to_string());
    assert_eq!(single.ok().as_deref(), Some("notice/offline"));
    let keyed = notice_id("health", "agent-team/ci").map(|id| id.to_string());
    assert_eq!(keyed.ok().as_deref(), Some("notice/health/agent-team/ci"));
    assert!(notice_id("health", "two words").is_err());
}
