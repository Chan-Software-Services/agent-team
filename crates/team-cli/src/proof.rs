use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use clap::Subcommand;
use serde::Serialize;
use team_api::client::{Client, ClientError};
use team_api::wire::ConsultListQuery;
use team_model::consult::Record;
use team_model::error::{ItemReason, TeamdReason};
use team_model::ids::TaskId;
use team_model::proof::{Audit, Proof, packet_head, path_problem};
use team_platform::Platform;

use crate::queue::task;

const HEX_LEN: usize = 40;
const TOKEN_LEN: usize = 12;

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Check a proof doc's shape and whether a recorded audit is bound to its bytes",
        after_long_help = "Reads the proof from --file, checks its shape (the home of the shape is team_model::proof, whose module comment states it) and reads the task's recorded audit consults through teamd's consult_list answer, each by its ref, as team consult list and team consult show do.\nAn audit is bound to the proof when its packet's claim and negation are the ones team proof packet writes for <path>@<the first 12 characters of --blob> and its E1 quotes the proof whole; the newest bound audit is the one found, whatever its verdict, and the verdict is shown, not judged.\nPrints one JSON object: {\"path\", \"blob\", \"covers\": [...], \"problems\": [...], \"audit\": null or {\"ref\", \"recorded\", \"outcome\", \"weakest\", \"reason\"}}. problems holds each shape problem, then for an audit that is missing, unbound (another wording of the claim or negation, or an E1 that is not the proof's bytes) or stale (the newest audit names another blob) a sentence that names team proof packet.\n--blob is the proof file's git blob at the head, git rev-parse <head>:<path>, 40 lowercase hex characters; its first 12 are the claim's token <path>@<blob12>.\nExits 0 with no problem, 1 with any (the JSON is still printed) or when --file cannot be read, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Check {
        #[command(flatten)]
        proof: Of,
    },
    #[command(
        about = "Print the fixed head of a proof's audit packet",
        after_long_help = "Prints the packet's fixed head on stdout: Mode: audit, Task: T<n>, the claim and the negation naming <path>@<the first 12 characters of --blob>, Evidence: and E1, the proof from --file with its one final new line dropped, quoted whole, \"- <path> at <--head>\".\nThe author appends the measurement's output as E2 and on, and a Reasoning: section, and audits the packet by the consult skill; team proof check then finds the audit bound to the proof's bytes.\nReads no teamd and does not hash the file against --blob: an audit of other bytes than the head's is reported unbound by team proof check, never passed.\nExits 0, or 2 a malformed command line."
    )]
    Packet {
        #[command(flatten)]
        proof: Of,
        #[arg(
            long,
            value_name = "SHA",
            value_parser = hex40,
            help = "The commit the proof is read at, 40 lowercase hex characters"
        )]
        head: String,
    },
}

#[derive(Debug, clap::Args)]
pub struct Of {
    #[arg(long, value_name = "TASK", value_parser = task, help = "The task the proof is for, as T<n>")]
    task: TaskId,
    #[arg(
        long,
        value_name = "PATH",
        value_parser = clean_path,
        help = "The proof's repository path, as docs/proofs/<slug>.md"
    )]
    path: String,
    #[arg(
        long,
        value_name = "SHA",
        value_parser = hex40,
        help = "The proof's git blob at the head, git rev-parse <head>:<path>"
    )]
    blob: String,
    #[arg(long, value_name = "FILE", help = "The proof's bytes at the head")]
    file: PathBuf,
}

fn hex40(word: &str) -> Result<String, String> {
    if word.len() == HEX_LEN
        && word
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
    {
        Ok(word.to_owned())
    } else {
        Err(format!(
            "{word} is not {HEX_LEN} lowercase hexadecimal characters"
        ))
    }
}

fn clean_path(word: &str) -> Result<String, String> {
    match path_problem(word) {
        None => Ok(word.to_owned()),
        Some(why) => Err(format!("{word:?} is not a clean repository path: {why}")),
    }
}

fn read_file(path: &Path) -> Result<String, ClientError> {
    std::fs::read(path)
        .map(|bytes| String::from_utf8_lossy(&bytes).into_owned())
        .map_err(|error| {
            ClientError::local(ItemReason::ConsultsRefused(format!(
                "cannot read {}: {error}",
                path.display()
            )))
        })
}

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

#[derive(Serialize)]
struct Found {
    #[serde(rename = "ref")]
    reference: String,
    recorded: String,
    outcome: &'static str,
    weakest: String,
    reason: String,
}

#[derive(Serialize)]
struct Checked<'a> {
    path: &'a str,
    blob: &'a str,
    covers: Vec<String>,
    problems: Vec<String>,
    audit: Option<Found>,
}

/// The task's recorded audit consults, each read by its ref; one a reader cannot parse is not a
/// candidate.
fn records(client: &Client, task: &TaskId) -> Result<Vec<Record>, ClientError> {
    let listed = client.consult_list(&ConsultListQuery {
        task: Some(task.to_string()),
        ..ConsultListQuery::default()
    })?;
    let refs: BTreeSet<String> = listed
        .consults
        .into_iter()
        .filter(|consult| consult.outcome == "recorded" && consult.mode == "audit")
        .filter_map(|consult| consult.reference)
        .collect();
    let mut records = Vec::new();
    for reference in refs {
        let shown = client.consult_list(&ConsultListQuery {
            reference: Some(reference),
            ..ConsultListQuery::default()
        })?;
        records.extend(
            shown
                .consults
                .into_iter()
                .find_map(|consult| consult.text)
                .and_then(|text| Record::parse(&text).ok()),
        );
    }
    Ok(records)
}

fn token_of(path: &str, blob: &str) -> String {
    format!(
        "{path}@{}",
        blob.chars().take(TOKEN_LEN).collect::<String>()
    )
}

fn checked<'a>(of: &'a Of, text: &str, records: &[Record]) -> Checked<'a> {
    let (covers, mut problems) = match Proof::parse(text) {
        Ok(proof) => (proof.covers().to_vec(), Vec::new()),
        Err(problems) => (Vec::new(), problems),
    };
    let token = token_of(&of.path, &of.blob);
    let remedy = "write its packet with team proof packet and audit it";
    let audit = match team_model::proof::audit_of(&of.path, &of.blob, text, records) {
        Audit::Found {
            reference,
            recorded,
            outcome,
            weakest,
            reason,
        } => Some(Found {
            reference,
            recorded: recorded.to_string(),
            outcome: outcome.as_str(),
            weakest,
            reason,
        }),
        Audit::Unbound { reference, why } => {
            problems.push(format!(
                "the audit {reference} of {token} {why}: {remedy} again"
            ));
            None
        }
        Audit::Stale { reference, blob12 } => {
            problems.push(format!(
                "the newest audit of {}, {reference}, names blob {blob12}, not the head's {}: {remedy} again",
                of.path,
                of.blob.chars().take(TOKEN_LEN).collect::<String>()
            ));
            None
        }
        Audit::Missing => {
            problems.push(format!(
                "no audit of {token}: write its packet with team proof packet and audit it by the consult skill"
            ));
            None
        }
    };
    Checked {
        path: &of.path,
        blob: &of.blob,
        covers,
        problems,
        audit,
    }
}

/// The command's text and its exit code: 1 when the proof has any problem, the text still printed.
pub fn run(platform: &dyn Platform, command: Command) -> Result<(String, u8), ClientError> {
    match command {
        Command::Check { proof } => {
            let text = read_file(&proof.file)?;
            let records = records(&client(platform)?, &proof.task)?;
            let answer = checked(&proof, &text, &records);
            let code = u8::from(!answer.problems.is_empty());
            let json = serde_json::to_string(&answer).map_err(|error| {
                ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
            })?;
            Ok((format!("{json}\n"), code))
        }
        Command::Packet { proof, head } => {
            let text = read_file(&proof.file)?;
            let packet = packet_head(&proof.task, &proof.path, &proof.blob, &head, &text);
            Ok((packet, 0))
        }
    }
}
