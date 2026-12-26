use std::io::Write;

use team_api::client::{Client, ClientError};
use team_api::wire::{InboxAnswer, PostInboxRequest};

use crate::ask::after;
use team_model::error::{ItemReason, TeamdReason};
use team_platform::Platform;

pub enum Shape {
    Written,
    Lines,
    Json,
    Item(u32),
    Adopt,
    Post(PostInboxRequest),
}

pub fn run(
    platform: &dyn Platform,
    shape: Shape,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    if let Shape::Post(request) = &shape {
        let posted = client.post_inbox(request)?;
        for warning in &posted.warnings {
            let _ignored = writeln!(stderr, "team inbox: {warning}");
        }
        after("team inbox", posted.push.as_ref(), stderr);
        let mut text = written(posted.items, posted.unwritten.as_deref());
        for link in &posted.links {
            text.push_str(&format!("posted {link}\n"));
        }
        return Ok(text);
    }
    if let Shape::Adopt = shape {
        let adopted = client.adopt_inbox()?;
        let Some(inbox) = adopted.inbox.filter(|_| adopted.found) else {
            return Ok("no waiting.json is left to adopt\n".to_owned());
        };
        let mut text: String = adopted
            .adopted
            .iter()
            .map(|number| format!("adopted {} for {}\n", number.number, number.item))
            .collect();
        text.push_str(&written(inbox.items.len(), inbox.unwritten.as_deref()));
        say_failure(&inbox, stderr);
        return Ok(text);
    }
    let inbox = client.list_inbox()?;
    match shape {
        Shape::Json => serde_json::to_string(&inbox)
            .map(|json| json + "\n")
            .map_err(|error| {
                ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
            }),
        Shape::Item(number) => item(&inbox, number).map(|name| name + "\n"),
        Shape::Lines => {
            say_failure(&inbox, stderr);
            Ok(inbox.text)
        }
        Shape::Written | Shape::Adopt | Shape::Post(_) => {
            if inbox.as_of.is_none()
                && let Some(failure) = inbox.failure
            {
                return Err(ClientError::local(ItemReason::InboxRefused(format!(
                    "waiting.md is not written: {failure}"
                ))));
            }
            say_failure(&inbox, stderr);
            Ok(written(inbox.items.len(), inbox.unwritten.as_deref()))
        }
    }
}

fn written(count: usize, unwritten: Option<&str>) -> String {
    let says = unwritten.map_or_else(
        || "wrote waiting.md".to_owned(),
        |why| format!("waiting.md is not written, since {why}"),
    );
    format!(
        "{says}: {count} item{}\n",
        if count == 1 { "" } else { "s" }
    )
}

fn say_failure(inbox: &InboxAnswer, stderr: &mut dyn Write) {
    let said = match (&inbox.as_of, &inbox.failure) {
        (Some(at), Some(why)) => format!("team inbox: the derived items are as of {at}: {why}\n"),
        (None, Some(why)) => format!("team inbox: {why}\n"),
        (_, None) => return,
    };
    let _ignored = stderr.write_all(said.as_bytes());
}

fn item(inbox: &InboxAnswer, number: u32) -> Result<String, ClientError> {
    inbox
        .named(number)
        .map(str::to_owned)
        .map_err(|why| ClientError::local(ItemReason::InboxRefused(why)))
}
