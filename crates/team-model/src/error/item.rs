use crate::ids::BodyHash;

reasons! {
    ItemReason {
        ProposalNeverProposed(String) as (text) => "proposal_never_proposed", Refused, |formatter| {
            write!(formatter, "proposal {text} was never proposed")
        };
        ProposalProposedAlready(String) as (text) => "proposal_proposed_already", Refused, |formatter| {
            write!(
                formatter,
                "proposal {text} was proposed already; its id is taken for good"
            )
        };
        ProposalNotApproved(String) as (text) => "proposal_not_approved", Refused, |formatter| {
            write!(
                formatter,
                "proposal {text} is not approved, so no task may open it"
            )
        };
        ProposalApprovedAlready(String) as (text) => "proposal_approved_already", Refused, |formatter| {
            write!(formatter, "proposal {text} is approved already")
        };
        ProposalOpenedAlready(String) as (text) => "proposal_opened_already", Refused, |formatter| {
            write!(
                formatter,
                "proposal {text} is opened already: a task builds it"
            )
        };
        ProposalDroppedAlready(String) as (text) => "proposal_dropped_already", Refused, |formatter| {
            write!(formatter, "proposal {text} was dropped")
        };
        ProposalExpiredAlready(String) as (text) => "proposal_expired_already", Refused, |formatter| {
            write!(formatter, "proposal {text} has expired")
        };
        FindingNeverRecorded(String) as (text) => "finding_never_recorded", Refused, |formatter| {
            write!(formatter, "finding {text} was never recorded")
        };
        FindingRecordedAlready(String) as (text) => "finding_recorded_already", Refused, |formatter| {
            write!(formatter, "finding {text} is recorded already")
        };
        FindingTriagedAlready(String) as (text) => "finding_triaged_already", Refused, |formatter| {
            write!(formatter, "finding {text} has its fate already")
        };
        FindingExpiredAlready(String) as (text) => "finding_expired_already", Refused, |formatter| {
            write!(formatter, "finding {text} has expired")
        };
        FindingWentBack(String) as (text) => "finding_went_back", Refused, |formatter| {
            write!(
                formatter,
                "finding {text} was sent back to the builder, so it waits on no triage"
            )
        };
        BodyChanged { named: BodyHash, holds: BodyHash }
            as { named, holds }
            => "body_changed", Refused, |formatter| {
            write!(
                formatter,
                "proposals/{named}.md was changed by hand: its bytes hash to {holds}"
            )
        };
        ItemNeverOpened(String) as (id) => "item_never_opened", Refused, |formatter| {
            write!(formatter, "item {id} was never opened")
        };
        ItemOpenedAlready(String) as (id) => "item_opened_already", Refused, |formatter| {
            write!(formatter, "item {id} was opened already")
        };
        ItemNotSurfaced(String) as (id) => "item_not_surfaced", Refused, |formatter| {
            write!(
                formatter,
                "item {id} was never surfaced, so it cannot be reminded"
            )
        };
        ItemAnsweredAlready(String) as (id) => "item_answered_already", Refused, |formatter| {
            write!(formatter, "item {id} is answered already")
        };
        ItemExpiredAlready(String) as (id) => "item_expired_already", Refused, |formatter| {
            write!(formatter, "item {id} has expired")
        };
        ItemClosedAlready(String) as (id) => "item_closed_already", Refused, |formatter| {
            write!(formatter, "item {id} is closed")
        };
        NoticeSourceUnknown(String) as (source) => "notice_source_unknown", Refused, |formatter| {
            write!(
                formatter,
                "'{source}' is no notice source: a source is one of health, offline, login-refused, quota, github or tmp, which team notice judge takes, or teamd's own uptime, door and word"
            )
        };
        NoticeRefused(String) as (why) => "notice_refused", Refused, |formatter| {
            write!(formatter, "team notice judge refused: {why}")
        };
        AskRefused(String) as (why) => "ask_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        AskNotLogged(String) as (why) => "ask_not_logged", Refused, |formatter| {
            formatter.write_str(why)
        };
        AnswerRefused(String) as (why) => "answer_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        InboxRefused(String) as (why) => "inbox_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        OweRefused(String) as (why) => "owe_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        MemoryRefused(String) as (why) => "memory_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        PreferenceRefused(String) as (why) => "preference_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        FindingsRefused(String) as (why) => "findings_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        ConsultsRefused(String) as (why) => "consults_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        QueueRefused(String) as (why) => "queue_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        DayNotPosted(String) as (why) => "day_not_posted", Unavailable, |formatter| {
            formatter.write_str(why)
        };
        AskLineUnreadable(String) as (cause) => "ask_line_unreadable", Bug, |formatter| {
            write!(
                formatter,
                "a line to log with the ask does not read: {cause}"
            )
        };
    }
}
