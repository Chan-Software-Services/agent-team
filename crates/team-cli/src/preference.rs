use std::io::Write;
use std::path::PathBuf;

use clap::Subcommand;
use clap::builder::PossibleValuesParser;
use serde::Deserialize;
use serde::de::value::{Error as NameError, StrDeserializer};
use team_api::client::{Client, ClientError};
use team_api::wire::{
    PreferenceItem, PreferenceListAnswer, PreferenceProposeRequest, PreferenceSettleRequest,
};
use team_model::error::{ItemReason, TeamdReason};
use team_model::event::{PreferenceState, PreferenceTopic};
use team_model::ids::TEAM_TASK;
use team_model::preference as rules;
use team_platform::Platform;

use crate::ask;

const NO_FILE: u8 = 3;

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "List the preferences Daniel said yes to",
        after_long_help = "Reads preferences.md in the team home, with no teamd, and prints the line of each entry there, \"- P<n> [<projects>] <text> (<said>, <source>)\", a permanent entry's with permanent: before <text>, in the file's order: by topic, then by number.\n--project <NAME> keeps the entries that cover the project, its own and those of all projects; --topic <TOPIC> keeps those under that topic.\nWith no file it prints nothing on stdout, says so on stderr and exits 3; with no entry it prints nothing and exits 0.\n--proposed and --json ask teamd in place of the file: --proposed lists the entries still waiting for Daniel's answer, one that retires another as \"- P<n> [<projects>] Retire P<m>: <its text>\"; --json prints {preferences}, the set entries, or with --proposed the waiting ones, each with id, state, topic, projects, text, words, said, source, ask, replaces, retires, permanent (true, on a permanent entry alone) and message, a field it lacks left out.\nExits 0, 2 a malformed command line, 3 no file, and with teamd's refusal or failure otherwise."
    )]
    List {
        #[arg(long, value_name = "NAME", help = "Only what covers this project")]
        project: Option<String>,
        #[arg(
            long,
            value_name = "TOPIC",
            value_parser = PossibleValuesParser::new(PreferenceTopic::CHOICES),
            help = "Only this topic's"
        )]
        topic: Option<String>,
        #[arg(long, help = "The entries still waiting for Daniel's answer")]
        proposed: bool,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Propose entries, and print the question that asks Daniel about them",
        after_long_help = "Sends the preference_propose verb to teamd, which logs a preference line, state proposed, for each entry, with a number of its own, and prints the question to ask: a first line with the count, the forms an answer takes, then for each entry \"<n>. [<projects>] <text>\" and under it \"Your words: \\\"<words>\\\" (<said>)\", or \"I have no words of yours for this, only a note of <said>.\"; a permanent entry's <text> has permanent: before it; an entry that replaces another says \"It replaces P<m>: <its text>\" between the two, and one that retires another is the one line \"<n>. [<projects>] Retire P<m>: <its text>\", with that entry's projects. Ask it with team ask under the same ask id.\n--file <FILE> holds [[preference]] tables, each with topic (design, code, testing, writing, ui, process, asking, tools-and-cost or safety), projects (registry names, or [\"all\"]), text (one line, at most 200 characters), words (Daniel's, one line, at most 300 characters, or \"\" when none are recorded), said (their date), source (where they are: a message id, a hand-off id or a file; refused where it starts with \"(\", or holds \" (\", before a date and \", \", which would read as the said day) and optional replaces = \"P<n>\", a set entry it takes the place of, and permanent = true, for a decision of Daniel's that only they change, which takes their words, while a text that starts with permanent: is refused on any entry; or retires = \"P<n>\" alone, to retire a set entry.\n--again takes no file: it logs a new proposed line for every entry still open, under the new ask id, and prints them all.\nAn ask id starts with preferences- and names one list, so one any preference line names already is refused.\nEvery table is checked before any is logged, each problem named, and each entry is content-scanned; a work session is refused.\nExits 0, 1 a refusal, 2 a malformed command line, 75 a failure to retry."
    )]
    Propose {
        #[arg(long = "ask", value_name = "ID", value_parser = ask::id, help = "The ask's id, which starts with preferences-")]
        ask: String,
        #[arg(
            long,
            value_name = "FILE",
            value_parser = ask::path,
            required_unless_present = "again",
            conflicts_with = "again",
            help = "The [[preference]] tables to propose"
        )]
        file: Option<PathBuf>,
        #[arg(long, help = "List every entry still open once more")]
        again: bool,
    },
    #[command(
        about = "Enter or drop the entries of a list, as Daniel's answer says",
        after_long_help = "Sends the preference_settle verb to teamd, which reads the message back from the door as an answer to the ask, by the check team answer makes, reads the numbers out of it itself, and logs set, dropped or retired for each, and the ask as answered; you type no numbers.\nThe message is cut into clauses at commas, semicolons, full stops and line ends, and each clause is one of these, in any case, <numbers> being like 1-4, 7 or 1 and 3:\n\"<numbers> yes\" or \"yes <numbers>\": in; \"<numbers> no\", \"no <numbers>\", \"<numbers> drop\" or \"drop <numbers>\": out; \"all\", \"yes\", \"all yes\" or \"yes to all\": every entry in, or with \"but <numbers>\" or \"except <numbers>\" the others in and those out; \"none\", \"no\" or \"no to all\": every entry out; \"the rest yes\", \"others yes\", and the same with no: every entry no other clause names and no earlier message settled.\nA clause of numbers alone goes with the next clause when that one starts with numbers, or with the one before when that one ends with numbers; when both or neither hold, or the one before is a bare yes or no, the message is refused.\nA bare yes or no is taken only when no other ask to Daniel was open when they wrote it.\nEvery entry means each one this ask lists; a number no clause covers stays as it was.\nA message that is not Daniel's, is older than the ask or stands in another place, a clause in no form, a number the ask does not hold, one put both in and out, one that an earlier message settled the other way, and a settle past 60 set entries refuse the whole message and log nothing: ask Daniel again, then settle the same ask with their next message.\nPrints each number with its entry and in, out or not answered; post that as your reply. A work session is refused.\nExits 0, 1 a refusal, 2 a malformed command line, 75 a failure to retry."
    )]
    Settle {
        #[arg(long = "ask", value_name = "TASK/ID", value_parser = task_and_ask, help = "The ask, as <task>/<ask id>")]
        ask: String,
        #[arg(long, value_name = "ID", value_parser = ask::message, help = "Daniel's message")]
        message: String,
    },
}

fn task_and_ask(word: &str) -> Result<String, String> {
    let refused = || format!("{word} is not <task>/<ask id>, such as team/preferences-1");
    let (task, id) = word.split_once('/').ok_or_else(refused)?;
    if task != TEAM_TASK {
        ask::task(task).map_err(|_| refused())?;
    }
    ask::id(id).map_err(|_| refused())?;
    Ok(word.to_owned())
}

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

pub fn run(
    platform: &dyn Platform,
    command: Command,
    stderr: &mut dyn Write,
) -> Result<(String, u8), ClientError> {
    match command {
        Command::List {
            project,
            topic,
            proposed,
            json,
        } => {
            let topic = topic.as_deref().and_then(named);
            if proposed || json {
                let state = if proposed {
                    PreferenceState::Proposed
                } else {
                    PreferenceState::Set
                };
                let kept = kept(
                    client(platform)?.preference_list()?,
                    state,
                    project.as_deref(),
                    topic,
                );
                return printed(&kept, json).map(|text| (text, 0));
            }
            listed(platform, project.as_deref(), topic, stderr)
        }
        Command::Propose { ask, file, again } => {
            let tables = match file {
                Some(path) => Some(tables(platform, &path)?),
                None => None,
            };
            let answer = client(platform)?.preference_propose(&PreferenceProposeRequest {
                ask,
                tables,
                again,
            })?;
            Ok((answer.question, 0))
        }
        Command::Settle { ask, message } => {
            let answer =
                client(platform)?.preference_settle(&PreferenceSettleRequest { ask, message })?;
            ask::after("team preference settle", answer.push.as_ref(), stderr);
            let text = answer.text.iter().map(|line| format!("{line}\n")).collect();
            Ok((text, 0))
        }
    }
}

fn named(topic: &str) -> Option<PreferenceTopic> {
    PreferenceTopic::deserialize(StrDeserializer::<NameError>::new(topic)).ok()
}

fn tables(platform: &dyn Platform, path: &std::path::Path) -> Result<String, ClientError> {
    let refused = |why: &str| {
        ClientError::local(ItemReason::PreferenceRefused(format!(
            "{} {why}",
            path.display()
        )))
    };
    let bytes = platform
        .read(path)?
        .ok_or_else(|| refused("is not there"))?;
    String::from_utf8(bytes).map_err(|_| refused("is not UTF-8"))
}

fn listed(
    platform: &dyn Platform,
    project: Option<&str>,
    topic: Option<PreferenceTopic>,
    stderr: &mut dyn Write,
) -> Result<(String, u8), ClientError> {
    let path = platform.team_home()?.join(rules::FILE);
    let Some(bytes) = platform.read(&path)? else {
        let _ignored = writeln!(
            stderr,
            "team preference list: {} is not there; teamd writes it at its start on the holder",
            path.display()
        );
        return Ok((String::new(), NO_FILE));
    };
    let text = rules::listed_lines(&String::from_utf8_lossy(&bytes), project, topic)
        .iter()
        .map(|line| format!("{line}\n"))
        .collect();
    Ok((text, 0))
}

fn shown<'a>(item: &'a PreferenceItem, every: &'a [PreferenceItem]) -> &'a PreferenceItem {
    item.retires
        .as_ref()
        .and_then(|old| every.iter().find(|entry| entry.id == *old))
        .unwrap_or(item)
}

fn kept(
    answer: PreferenceListAnswer,
    state: PreferenceState,
    project: Option<&str>,
    topic: Option<PreferenceTopic>,
) -> Vec<(PreferenceItem, Option<PreferenceItem>)> {
    let every = answer.preferences;
    every
        .iter()
        .filter(|item| item.state == state.as_str())
        .filter(|item| state != PreferenceState::Set || item.retires.is_none())
        .filter(|item| {
            let entry = shown(item, &every);
            topic.is_none_or(|topic| entry.topic.as_deref() == Some(topic.as_str()))
                && project.is_none_or(|project| {
                    rules::covers_project(entry.projects.iter().map(String::as_str), project)
                })
        })
        .map(|item| {
            let old = item.retires.is_some().then(|| shown(item, &every).clone());
            (item.clone(), old)
        })
        .collect()
}

fn printed(
    kept: &[(PreferenceItem, Option<PreferenceItem>)],
    json: bool,
) -> Result<String, ClientError> {
    if json {
        let answer = PreferenceListAnswer {
            preferences: kept.iter().map(|(item, _)| item.clone()).collect(),
        };
        let mut text = serde_json::to_string(&answer).map_err(|error| {
            ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
        })?;
        text.push('\n');
        return Ok(text);
    }
    Ok(kept
        .iter()
        .map(|(item, old)| format!("{}\n", line(item, old.as_ref())))
        .collect())
}

fn line(item: &PreferenceItem, old: Option<&PreferenceItem>) -> String {
    let said = |field: &Option<String>| field.clone().unwrap_or_default();
    let text =
        |item: &PreferenceItem| rules::shown_text(&said(&item.text), item.permanent == Some(true));
    match (&item.retires, old) {
        (Some(id), Some(old)) => format!(
            "- {} {} Retire {id}: {}",
            item.id,
            rules::shown_projects(&old.projects),
            text(old)
        ),
        (Some(id), None) => format!("- {} Retire {id}", item.id),
        (None, _) => rules::entry_line(
            &item.id,
            &item.projects,
            &text(item),
            &said(&item.said),
            &said(&item.source),
        ),
    }
}
