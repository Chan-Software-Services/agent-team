#![cfg(test)]

mod common;

use serde_json::json;
use team_core::reports::intake::{recorded, refused};
use team_core::reports::store::{Prior, keep, kept, prior};
use team_model::error::{Class, Reason};
use team_model::ids::TaskId;
use team_model::report::{Report, report_path, reports_dir, verdict_path};

const ID: &str = "20261202T213300Z-0a1b2c";

fn task() -> TaskId {
    TaskId::new("T7").unwrap()
}

fn report(why: &str) -> Report {
    serde_json::from_value(json!({
        "id": ID,
        "task": "T7",
        "session": "T7-builder-03",
        "session_id": "5eb003da-bfb3-402f-8475-d809ef932113",
        "kind": "failed",
        "fields": {"why": why},
        "at": "2026-12-02T21:33:00Z"
    }))
    .unwrap()
}

#[test]
fn a_kept_report_reads_back_beside_its_verdict_under_the_tasks_reports() {
    common::with_context(|context| {
        let verdict = recorded(&task(), ID, vec![json!({"event": "failed"})], Vec::new());
        assert_eq!(kept(context.platform, context.home, &task(), ID), Ok(None));
        keep(
            context.platform,
            context.home,
            &task(),
            &report("gone"),
            Some(&verdict),
        )
        .unwrap();
        let dir = reports_dir(context.home, &task());
        assert!(report_path(&dir, ID).is_file());
        assert!(verdict_path(&dir, ID).is_file());
        assert_eq!(
            kept(context.platform, context.home, &task(), ID),
            Ok(Some((report("gone"), Some(verdict))))
        );
    });
}

#[test]
fn a_report_kept_with_no_verdict_reads_back_with_none() {
    common::with_context(|context| {
        keep(
            context.platform,
            context.home,
            &task(),
            &report("gone"),
            None,
        )
        .unwrap();
        assert_eq!(
            kept(context.platform, context.home, &task(), ID),
            Ok(Some((report("gone"), None)))
        );
    });
}

#[test]
fn a_report_under_a_kept_id_is_new_judged_unjudged_or_another() {
    common::with_context(|context| {
        let (platform, home) = (context.platform, context.home);
        assert_eq!(
            prior(platform, home, &task(), &report("gone")),
            Ok(Prior::New)
        );
        keep(platform, home, &task(), &report("gone"), None).unwrap();
        assert_eq!(
            prior(platform, home, &task(), &report("gone")),
            Ok(Prior::Unjudged)
        );
        let verdict = refused("T7", ID, vec!["no".to_owned()]);
        keep(platform, home, &task(), &report("gone"), Some(&verdict)).unwrap();
        assert_eq!(
            prior(platform, home, &task(), &report("gone")),
            Ok(Prior::Judged(verdict))
        );
        let error = prior(platform, home, &task(), &report("moved")).expect_err("taken");
        assert_eq!(error.class, Class::Refused);
        assert_eq!(
            error.reason,
            Reason::ReportIdTaken {
                task: "T7".to_owned(),
                id: ID.to_owned()
            }
        );
    });
}

#[test]
fn a_kept_report_that_does_not_read_is_named_by_its_path() {
    common::with_context(|context| {
        let dir = reports_dir(context.home, &task());
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(report_path(&dir, ID), "{not json").unwrap();
        let error = kept(context.platform, context.home, &task(), ID).expect_err("unreadable");
        let Reason::ReportUnreadable { path, .. } = error.reason else {
            panic!("{error:?}");
        };
        assert_eq!(path, report_path(&dir, ID));
    });
}
