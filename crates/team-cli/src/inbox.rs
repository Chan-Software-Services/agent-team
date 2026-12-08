use std::io::Write;

use team_api::client::Client;
use team_api::wire::InboxAnswer;
use team_model::error::{Error, Reason};
use team_platform::Platform;

pub enum Shape {
    Written,
    Lines,
    Json,
    Item(u32),
    Adopt,
}

pub fn run(platform: &dyn Platform, shape: Shape, stderr: &mut dyn Write) -> Result<String, Error> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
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
        text.push_str(&written(&inbox));
        say_failure(&inbox, stderr);
        return Ok(text);
    }
    let inbox = client.list_inbox()?;
    match shape {
        Shape::Json => serde_json::to_string(&inbox)
            .map(|json| json + "\n")
            .map_err(|error| Error::bug(Reason::RuntimeFailed(error.to_string()))),
        Shape::Item(number) => item(&inbox, number).map(|name| name + "\n"),
        Shape::Lines => {
            say_failure(&inbox, stderr);
            Ok(inbox.text)
        }
        Shape::Written | Shape::Adopt => {
            if inbox.as_of.is_none()
                && let Some(failure) = inbox.failure
            {
                return Err(Error::refused(Reason::InboxRefused(format!(
                    "waiting.md is not written: {failure}"
                ))));
            }
            say_failure(&inbox, stderr);
            Ok(written(&inbox))
        }
    }
}

fn written(inbox: &InboxAnswer) -> String {
    let count = inbox.items.len();
    format!(
        "wrote waiting.md: {count} item{}\n",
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

fn item(inbox: &InboxAnswer, number: u32) -> Result<String, Error> {
    if let Some(item) = inbox.items.iter().find(|item| item.number == number) {
        return Ok(item.name.clone());
    }
    let shown = inbox.posted.as_ref().and_then(|posted| {
        posted
            .items
            .iter()
            .find(|shown| shown.number == number)
            .map(|shown| (posted.at.as_str(), shown.line.as_str()))
    });
    let why = if let Some((at, line)) = shown {
        format!("item {number} no longer waits: the list posted {at} showed it as {line}")
    } else {
        let mut numbers: Vec<u32> = inbox.items.iter().map(|item| item.number).collect();
        numbers.sort_unstable();
        format!("no item {number} waits; {}", holds(&numbers))
    };
    Err(Error::refused(Reason::InboxRefused(why)))
}

fn holds(numbers: &[u32]) -> String {
    let words: Vec<String> = numbers.iter().map(u32::to_string).collect();
    match words.split_last() {
        None => "nothing waits".to_owned(),
        Some((last, [])) => format!("the list holds {last}"),
        Some((last, rest)) => format!("the list holds {} and {last}", rest.join(", ")),
    }
}
