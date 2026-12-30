use jiff::Timestamp;

use crate::queue_audit::Said;
use crate::queue_list::Finding;
use crate::queue_review::{Basis, stamp, turn};

pub const NEXT: &str = "run the dependabot skill";

#[must_use]
pub fn check(reading: Option<Timestamp>, checked: Option<&str>, now: Timestamp) -> Said {
    let last = checked.and_then(|at| at.parse::<Timestamp>().ok());
    let Some(turn) = turn(reading, last, now) else {
        return Said {
            due: false,
            line: "dependabot check not due: no quota reading and no check yet".to_owned(),
        };
    };
    let named = checked.unwrap_or("none");
    let since = stamp(turn.since);
    let next = stamp(turn.next);
    let line = match (turn.basis, turn.due) {
        (Basis::Reset, true) => {
            format!("dependabot check due since {since} (the week's reset; last check {named})")
        }
        (Basis::Weekly, true) => format!(
            "dependabot check due since {since} (no quota reading: 7 days after the last check at {named})"
        ),
        (Basis::Reset, false) => format!(
            "dependabot check not due: last check {named}, the next after the reset at {next}"
        ),
        (Basis::Weekly, false) => format!(
            "dependabot check not due: last check {named}, the next from {next} (no quota reading)"
        ),
    };
    Said {
        due: turn.due,
        line,
    }
}

#[must_use]
pub fn finding(said: &Said) -> Option<Finding> {
    said.due.then(|| Finding {
        task: None,
        kind: "dependabot-due".to_owned(),
        session: None,
        name: None,
        next: NEXT.to_owned(),
        text: format!("{}: {NEXT}", said.line),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const RESET: &str = "2026-12-17T09:00:00Z";
    const NOW: &str = "2026-12-18T12:00:00Z";

    fn at(text: &str) -> Timestamp {
        text.parse().expect("a time")
    }

    fn said(reading: Option<&str>, checked: Option<&str>, now: &str) -> (bool, String) {
        let said = check(reading.map(at), checked, at(now));
        (said.due, said.line)
    }

    fn line(due: bool, text: &str) -> (bool, String) {
        (due, text.to_owned())
    }

    #[test]
    fn a_first_check_is_due_at_once_with_a_reading_and_never_without_one() {
        assert_eq!(
            said(Some(RESET), None, NOW),
            line(
                true,
                "dependabot check due since 2026-12-17T09:00:00Z (the week's reset; last check none)"
            )
        );
        assert_eq!(
            said(None, None, NOW),
            line(
                false,
                "dependabot check not due: no quota reading and no check yet"
            )
        );
    }

    #[test]
    fn a_check_since_the_reset_is_not_due_again_until_the_next_reset_passes() {
        assert_eq!(
            said(Some(RESET), Some("2026-12-17T08:59:59Z"), NOW),
            line(
                true,
                "dependabot check due since 2026-12-17T09:00:00Z (the week's reset; last check 2026-12-17T08:59:59Z)"
            )
        );
        let done = Some("2026-12-17T09:00:00Z");
        assert_eq!(
            said(Some(RESET), done, NOW),
            line(
                false,
                "dependabot check not due: last check 2026-12-17T09:00:00Z, the next after the reset at 2026-12-24T09:00:00Z"
            )
        );
        assert_eq!(
            said(Some(RESET), done, "2026-12-24T09:00:00Z"),
            line(
                true,
                "dependabot check due since 2026-12-24T09:00:00Z (the week's reset; last check 2026-12-17T09:00:00Z)"
            )
        );
    }

    #[test]
    fn a_reading_of_any_age_is_moved_on_by_whole_weeks() {
        let done = Some("2027-01-07T10:00:00Z");
        for reading in [RESET, "2027-02-11T09:00:00Z"] {
            assert_eq!(
                said(Some(reading), done, "2027-01-08T12:00:00Z"),
                line(
                    false,
                    "dependabot check not due: last check 2027-01-07T10:00:00Z, the next after the reset at 2027-01-14T09:00:00Z"
                )
            );
        }
    }

    #[test]
    fn with_no_reading_a_check_is_due_seven_days_after_the_last() {
        let done = Some("2026-12-11T12:00:00Z");
        assert_eq!(
            said(None, done, "2026-12-18T11:59:59Z"),
            line(
                false,
                "dependabot check not due: last check 2026-12-11T12:00:00Z, the next from 2026-12-18T12:00:00Z (no quota reading)"
            )
        );
        assert_eq!(
            said(None, done, NOW),
            line(
                true,
                "dependabot check due since 2026-12-18T12:00:00Z (no quota reading: 7 days after the last check at 2026-12-11T12:00:00Z)"
            )
        );
    }

    #[test]
    fn the_finding_is_there_only_while_a_check_is_due() {
        let due = check(Some(at(RESET)), None, at(NOW));
        let found = finding(&due).expect("due");
        assert_eq!(found.kind, "dependabot-due");
        assert_eq!(found.task, None);
        assert_eq!(found.next, "run the dependabot skill");
        assert_eq!(
            found.text,
            "dependabot check due since 2026-12-17T09:00:00Z (the week's reset; last check none): run the dependabot skill"
        );
        let done = check(Some(at(RESET)), Some(NOW), at(NOW));
        assert_eq!(finding(&done), None);
    }
}
