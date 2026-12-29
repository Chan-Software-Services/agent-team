use std::path::{Path, PathBuf};

use clap::Subcommand;
use team_api::client::{Client, ClientError};
use team_api::wire::{DeciderPacketRequest, DeciderScoreRequest};
use team_core::installed;
use team_model::error::ItemReason;
use team_model::ids::TaskId;
use team_model::{cases, preference};
use team_platform::Platform;

use crate::queue::task;

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Print the classifier's packet of one question of a question file",
        after_long_help = "Sends the file's text to teamd (the decider_packet verb), which splits it into questions at its **Q<n>** lines (a file with none is one question) and prints the packet of one: Mode: classify, Task:, Project: (the task's in the ledger), Question id: (<id>, with .Q<n> for a numbered question), the question whole between two marks that carry the first 12 characters of its sha256, and between two more marks the packet of the consult that its Consult: line cites, as recorded, or none.\nThe packet names nobody who asks, so there is no --report and no --from.\nThe classifier subagent takes the printed packet as its whole prompt, and a record lets the question go to the judge only when its packet is this one, trailing blanks aside.\nWrites nothing.\nExits 0; 1 refused (a task never opened, an id that is not letters, digits, dots, underscores and dashes, a file that cannot be read, a --question the file lacks, a file of several questions with none named, a work session); 2 a malformed command line; 75 when teamd does not answer."
    )]
    Packet {
        #[arg(value_name = "TASK", value_parser = task, help = "The task the question is about, as T<n>")]
        task: TaskId,
        #[arg(value_name = "ID", help = "The ask's id the question is put under")]
        id: String,
        #[arg(
            long,
            value_name = "FILE",
            help = "The file that holds the question, or a round of them"
        )]
        file: PathBuf,
        #[arg(
            long,
            value_name = "Q<n>",
            value_parser = number,
            help = "The question of the file, needed when it holds more than one"
        )]
        question: Option<u32>,
    },
    #[command(
        about = "Replay the decider's test on the past questions of a case file",
        after_long_help = "One of --packets and --score, which exclude each other.\n--packets reads the case file and the team home's preferences.md and, for each case, prints whether rule 1 of the routing rule stops it and writes <id>.classify.md, the classifier's packet, and <id>.judge.md, the judge's, each with the test's task on its Task: line; for a file already there it first says whether it is the same byte for byte; last it prints the decider's fingerprint. It makes no call, reads no record and reads $HOME/.claude/agents/classifier.md and consultant.md for the fingerprint.\n--score sends the case file, and the files --tokens and --against name, to teamd (the decider_score verb), which works the score out from the consult records of the test's task, prints the report and logs one decider-scored line: the fingerprint, whether it met the bar, the models and, on a bar not met, the failed cases.\n--tokens reads a line per call, a record's ref and its token count; --against reads an earlier score's report, and the new one names each case whose route differs.\nExits 0; 1 refused, with nothing written and nothing logged (a file that cannot be read; a case file with a malformed case, a second case of one id or a judge packet that does not quote the project's entries of before the day asked, each named by its line; an agent file that is not installed; a malformed tokens file; an earlier score with no table of where each case went; no test task; with --score a standby machine or a task never opened); 2 a malformed command line; 75 when --score finds that teamd does not answer."
    )]
    Replay {
        #[arg(long, value_name = "JSONL", help = "The case file, a case a line")]
        cases: PathBuf,
        #[arg(
            long,
            value_name = "DIR",
            required_unless_present = "score",
            conflicts_with = "score",
            help = "Where to write each case's packets"
        )]
        packets: Option<PathBuf>,
        #[arg(long, help = "Score the test from its consult records, through teamd")]
        score: bool,
        #[arg(
            long,
            value_name = "FILE",
            requires = "score",
            conflicts_with = "packets",
            help = "Each call's token count, a record's ref and a number a line"
        )]
        tokens: Option<PathBuf>,
        #[arg(
            long,
            value_name = "FILE",
            requires = "score",
            conflicts_with = "packets",
            help = "An earlier score's report, to name the cases whose route differs"
        )]
        against: Option<PathBuf>,
        #[arg(
            long,
            value_name = "TASK",
            value_parser = task,
            help = "The test's own task, as T<n>; AGENT_TEAM_TASK when not given"
        )]
        task: Option<TaskId>,
    },
}

fn number(word: &str) -> Result<u32, String> {
    word.strip_prefix('Q')
        .filter(|digits| digits.bytes().all(|byte| byte.is_ascii_digit()))
        .and_then(|digits| digits.parse().ok())
        .ok_or_else(|| format!("{word} is not a question of a file, which is Q<n>"))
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

fn refused(why: String) -> ClientError {
    ClientError::local(ItemReason::ConsultsRefused(why))
}

fn test_task(given: Option<TaskId>) -> Result<TaskId, ClientError> {
    if let Some(given) = given {
        return Ok(given);
    }
    let named = std::env::var_os("AGENT_TEAM_TASK")
        .and_then(|named| named.into_string().ok())
        .filter(|named| !named.is_empty())
        .ok_or_else(|| {
            refused("no test task: give --task T<n>, or set AGENT_TEAM_TASK".to_owned())
        })?;
    task(&named).map_err(refused)
}

fn marks(platform: &dyn Platform) -> Result<installed::Marks, ClientError> {
    let home = std::env::var_os("HOME").unwrap_or_default();
    installed::marks(platform, Path::new(&home), &team_api::paths::code_dir())
        .map_err(|why| refused(why.to_string()))
}

fn write_packet(dir: &Path, name: &str, text: &str) -> Result<Option<String>, ClientError> {
    let file = dir.join(name);
    let cannot = |why: std::io::Error| refused(format!("cannot write {}: {why}", file.display()));
    let there = match std::fs::read(&file) {
        Ok(there) if there == text.as_bytes() => Some(format!("{name}: the same as the one there")),
        Ok(_) => Some(format!("{name}: differs from the one there")),
        Err(why) if why.kind() == std::io::ErrorKind::NotFound => None,
        Err(why) => return Err(cannot(why)),
    };
    std::fs::write(&file, text).map_err(cannot)?;
    Ok(there)
}

fn write_packets(
    platform: &dyn Platform,
    cases: &Path,
    dir: &Path,
    task: &TaskId,
) -> Result<String, ClientError> {
    let preferences = read_file(&platform.team_home()?.join(preference::FILE))?;
    let cases =
        cases::read(&read_file(cases)?, &preferences).map_err(|why| refused(why.to_string()))?;
    let fingerprint = marks(platform)?.fingerprint();
    std::fs::create_dir_all(dir)
        .map_err(|why| refused(format!("cannot make {}: {why}", dir.display())))?;
    let mut lines = Vec::new();
    for case in &cases {
        if let Some(why) = case.stopped_by_rule_1() {
            lines.push(format!("{}: rule 1 stops it: {why}", case.id));
        }
        let packets = case.packets(task);
        for (kind, text) in [("classify", packets.classifier), ("judge", packets.judge)] {
            lines.extend(write_packet(dir, &format!("{}.{kind}.md", case.id), &text)?);
        }
    }
    lines.push(format!(
        "wrote the packets of {} cases to {}",
        cases.len(),
        dir.display()
    ));
    lines.push(format!("fingerprint: {fingerprint}"));
    Ok(lines.join("\n") + "\n")
}

pub fn run(platform: &dyn Platform, command: Command) -> Result<String, ClientError> {
    match command {
        Command::Packet {
            task,
            id,
            file,
            question,
        } => {
            let request = DeciderPacketRequest {
                task: task.to_string(),
                id,
                text: read_file(&file)?,
                question,
            };
            let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
            Ok(client.decider_packet(&request)?.text)
        }
        Command::Replay {
            cases,
            packets,
            score: _,
            tokens,
            against,
            task,
        } => {
            let task = test_task(task)?;
            match packets {
                Some(packets) => write_packets(platform, &cases, &packets, &task),
                None => {
                    let request = DeciderScoreRequest {
                        task: task.to_string(),
                        cases: read_file(&cases)?,
                        tokens: tokens.as_deref().map(read_file).transpose()?,
                        against: against.as_deref().map(read_file).transpose()?,
                    };
                    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
                    Ok(client.decider_score(&request)?.text)
                }
            }
        }
    }
}
