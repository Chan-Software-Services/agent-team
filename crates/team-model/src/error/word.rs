reasons! {
    WordReason {
        WordNeverLogged(String) as (id) => "word_never_logged", Refused, |formatter| {
            write!(formatter, "word {id} was never logged")
        };
        WordLoggedAlready(String) as (id) => "word_logged_already", Refused, |formatter| {
            write!(formatter, "word {id} was logged already")
        };
        WordDeferredAlready(String) as (id) => "word_deferred_already", Refused, |formatter| {
            write!(formatter, "word {id} is deferred already")
        };
        WordNotDeferred(String) as (id) => "word_not_deferred", Refused, |formatter| {
            write!(
                formatter,
                "word {id} is not deferred, so there is nothing to confirm"
            )
        };
        WordVoidedAlready(String) as (id) => "word_voided_already", Refused, |formatter| {
            write!(formatter, "word {id} is void")
        };
        WordNotFound { message: String, places: String }
            as { message, places }
            => "word_not_found", Refused, |formatter| {
            write!(formatter, "message {message} is not in {places}")
        };
        WordNotDaniels { message: String, author: String }
            as { message, author }
            => "word_not_daniels", Refused, |formatter| {
            write!(
                formatter,
                "message {message} is not Daniel's: its author is {author}"
            )
        };
        WordDeleted(String) as (message) => "word_deleted", Refused, |formatter| {
            write!(formatter, "message {message} was deleted")
        };
        WordEdited(String) as (message) => "word_edited", Refused, |formatter| {
            write!(
                formatter,
                "message {message} was edited, so it is not the text Daniel sent; ask for the word again in a new message"
            )
        };
        WordBeforeBound { message: String, what: String }
            as { message, what }
            => "word_before_bound", Refused, |formatter| {
            write!(formatter, "message {message} was sent before {what}")
        };
        WordOutOfPlace { message: String, place: String, kind: String, places: String }
            as { message, place, kind, places }
            => "word_out_of_place", Refused, |formatter| {
            write!(
                formatter,
                "message {message} is in {place}, and {kind} counts only in {places}"
            )
        };
        WordHasNoText(String) as (message) => "word_has_no_text", Refused, |formatter| {
            write!(formatter, "message {message} has no text")
        };
        WordUnreadable { door: String, message: String, reason: String }
            as { door, message, reason }
            => "word_unreadable", Unavailable, |formatter| {
            write!(
                formatter,
                "{door} could not read message {message}: {reason}; nothing is logged"
            )
        };
        WordRefused(String) as (why) => "word_refused", Refused, |formatter| {
            formatter.write_str(why)
        };
    }
}
