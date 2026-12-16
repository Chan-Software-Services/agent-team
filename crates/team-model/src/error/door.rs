use crate::ids::DoorKind;

reasons! {
    DoorReason {
        DoorNotConnected { door: DoorKind, what: String }
            as { door, what }
            => "door_not_connected", Unavailable, |formatter| {
            write!(
                formatter,
                "{door} is not connected: {what} was not done; nothing is logged"
            )
        };
        DoorDidNotAnswer { door: DoorKind, what: String, seconds: u64 }
            as { door, what, seconds }
            => "door_did_not_answer", Unavailable, |formatter| {
            write!(
                formatter,
                "{door} took {what} but did not answer within {seconds} seconds, so it may or may not be done"
            )
        };
        NoSuchDoorJob(String) as (id) => "no_such_door_job", Refused, |formatter| {
            write!(
                formatter,
                "no door job {id} waits for its result: it was answered already, its caller stopped waiting, or teamd restarted since"
            )
        };
        TokenNamesNoDoor => "token_names_no_door", Refused, |formatter| {
            formatter.write_str("the token names no door")
        };
        PostRefused(String) as (why) => "post_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        SentAlready { what: String, detail: String }
            as { what, detail }
            => "sent_already", Refused, |formatter| {
            write!(
                formatter,
                "{what} was sent once already and is not sent again: {detail}; look there before you run the command again"
            )
        };
        CallIdOthers(String) as (id) => "call_id_others", Refused, |formatter| {
            write!(formatter, "call id {id} is another call's in the ledger")
        };
        LinkRefused(String) as (why) => "link_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        FetchUnavailable(String) as (why) => "fetch_unavailable", Unavailable, |formatter| {
            formatter.write_str(why)
        };
        ConversationRefused(String) as (why) => "conversation_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
        DoorFailed { door: DoorKind, what: String, reason: String }
            as { door, what, reason }
            => "door_failed", Refused, |formatter| {
            write!(formatter, "{door} could not do {what}: {reason}")
        };
        FetchFailedHere(String) as (why) => "fetch_failed_here", Bug, |formatter| {
            formatter.write_str(why)
        };
        DoorFailedUnavailable { door: DoorKind, what: String, reason: String }
            as { door, what, reason }
            => "door_failed_unavailable", Unavailable, |formatter| {
            write!(formatter, "{door} could not do {what}: {reason}")
        };
        DoorFailedBug { door: DoorKind, what: String, reason: String }
            as { door, what, reason }
            => "door_failed_bug", Bug, |formatter| {
            write!(formatter, "{door} could not do {what}: {reason}")
        };
        JobLost(String) as (id) => "job_lost", Bug, |formatter| {
            write!(formatter, "door job {id} was neither answered nor pending")
        };
        JobNotAnObject(String) as (what) => "job_not_an_object", Bug, |formatter| {
            write!(
                formatter,
                "{what}'s door job did not serialize as an object"
            )
        };
        AnswerUnreadable { what: String, cause: String }
            as { what, cause }
            => "answer_unreadable", Bug, |formatter| {
            write!(
                formatter,
                "door-discord's answer to {what} does not read: {cause}"
            )
        };
        AnswerNamesNoMessage(String) as (what) => "answer_names_no_message", Bug, |formatter| {
            write!(
                formatter,
                "door-discord's answer to {what} names no message"
            )
        };
    }
}
