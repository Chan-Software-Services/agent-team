use std::fmt::Write as _;
use std::io::Write;
use std::path::PathBuf;

use clap::Subcommand;
use team_api::client::{Client, ClientError};
use team_api::wire::{
    MemoryApproveRequest, MemoryCollectRequest, MemoryDropRequest, MemoryFile, MemoryItem,
    MemoryRegroupRequest, MemoryTicketRequest,
};
use team_model::error::{ItemReason, TeamdReason};
use team_model::ids::{ProposalId, TaskId};
use team_model::memory::{self as rules, Directory};
use team_platform::Platform;

use crate::queue::{proposal, task};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Given {
    pub project: String,
    pub path: PathBuf,
}

fn given(word: &str) -> Result<Given, String> {
    match word.split_once(':') {
        Some((project, path)) if !project.is_empty() && !path.is_empty() => Ok(Given {
            project: project.to_owned(),
            path: PathBuf::from(path),
        }),
        _ => Err(format!("{word} is not <project>:<path>")),
    }
}

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Propose each memory a task's sessions wrote",
        after_long_help = "Sends the memory_collect verb to teamd, which opens one proposal for each memory of each --file and of each memory.md the task's archive in the team home holds (tasks/T<n>/scratch*/), kind rule for a memory of type feedback and fact for any other, from the task.\nA memory proposed already with the same body is kept, so a rerun opens none twice; a memory that cannot be read, or an archive's memory.md that is a link, which is never followed, is named on stderr and proposes nothing, and the run still exits 0.\nPrints each proposal it opened, \"proposed <id>\", and each it kept, \"kept <id>\"."
    )]
    Collect {
        #[arg(value_name = "TASK", value_parser = task, help = "The task, as T<n>")]
        task: TaskId,
        #[arg(
            long = "file",
            value_name = "PROJECT:PATH",
            value_parser = given,
            help = "A memory.md of a worktree of the project, repeatable; one that is missing is passed over"
        )]
        files: Vec<Given>,
    },
    #[command(
        about = "List the memory proposals",
        after_long_help = "Reads teamd's memory_list answer: each fact and rule proposal, one line each, \"<id> <state> <kind> <project>: <summary>\", and \"filed <file>\" after an approved one whose file is there.\n--json prints {items}, each {proposal, kind, state, project, summary, body, from, file}."
    )]
    List {
        #[arg(value_name = "TASK", value_parser = task, help = "Only this task's, as T<n>")]
        task: Option<TaskId>,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Approve a memory, which files it",
        after_long_help = "Sends the memory_approve verb to teamd, which content-scans the memory (surface team-memory), refuses a name its project's memory directory holds already, logs proposal-approved by the coordinator, and writes memory/<project>/<name>.md and its line: in the topic note memory/<project>/topic-<name>.md that --topic names, which leaves MEMORY.md as it was, or with --standalone in that directory's MEMORY.md.\nA project that keeps topic notes needs one of the two at each approve, and a call with neither is refused naming its topics; a --topic with no note is refused naming them too, and both flags together are refused.\nA line for MEMORY.md (--standalone, or neither flag on a project with no topic note) is refused when the index would pass its headroom of 150 lines or 18,750 characters; a refused call stages and logs nothing.\nA rule is refused until the architecture review decides it: --rule files it the same way.\nA name is refused when it is MEMORY or starts topic- in any case, or when the project is no directory name.\nThe text is staged first under the team home's ignored .scratch/memory-filing/<id>@<topic>.md (<id>.md for MEMORY.md), so a teamd stopped between the approval and the file finishes it at its next start on the holder, into the same topic; a filed memory deleted by hand is never filed again, and one whose file another memory took meanwhile, or whose topic note is gone, is left staged and named in teamd's log.\nPrints \"filed <file>\", and warns on stderr when the project's MEMORY.md is past the 200 lines or 25,000 characters a session loads or its headroom, and when the topic note passes the 4,096 bytes Claude Code's recall shows."
    )]
    Approve {
        #[arg(value_name = "ID", value_parser = proposal, help = "The memory's proposal id")]
        id: ProposalId,
        #[arg(long, help = "File a rule, as the architecture review decided")]
        rule: bool,
        #[arg(
            long,
            value_name = "NAME",
            help = "File its line in the topic note memory/<project>/topic-<NAME>.md"
        )]
        topic: Option<String>,
        #[arg(
            long,
            help = "File its line in MEMORY.md, while the index stays within its headroom"
        )]
        standalone: bool,
    },
    #[command(
        about = "Drop a memory, unfiled",
        after_long_help = "Sends the memory_drop verb to teamd, which logs proposal-dropped with the reason; a memory filed already loses its file and its line, in MEMORY.md or a topic note, first.\nPrints \"dropped <id>\", and \"removed <file>\" for a filed one."
    )]
    Drop {
        #[arg(value_name = "ID", value_parser = proposal, help = "The memory's proposal id")]
        id: ProposalId,
        #[arg(long, value_name = "TEXT", help = "Why it is dropped")]
        reason: String,
    },
    #[command(
        about = "Rebuild a project's topic notes and MEMORY.md from a map",
        after_long_help = "With --map, sends the memory_regroup verb to teamd, which rebuilds memory/<project>/topic-<name>.md for each topic of the map, memory/<project>/MEMORY.md (a line for each topic, then each memory kept in it), removes the topic notes the map drops and the memories it retires, as the coordinator's job of the memory writer; the map is tab-separated, one row a line, # lines and blank lines skipped: \"topic<TAB><name><TAB><description>\", \"<memory><TAB><topic>\", \"<memory><TAB>index\" for a line kept in MEMORY.md and \"<memory><TAB>retire<TAB><reason>\".\nIt refuses, writing nothing, a map with a wrong row, a memory file with no row, a MEMORY.md that would pass its headroom, and a topic note or MEMORY.md that holds prose; it replaces a cut or broken index line and names it. It writes the changed topic notes, then MEMORY.md, then removes the dropped topic notes, then the retired files, so the same map run again finishes a stopped run.\nPrints \"topic-<name>.md: <n> memories, <b> bytes\" for each topic, \"MEMORY.md: <n> lines, <c> characters\", \"retired <name>: <reason>\" and \"removed topic-<name>.md\", and warns on stderr, prefixed \"team memory regroup: \", of each topic note past the 4,096 bytes Claude Code's recall shows.\n--dry-run prints \"dry run: nothing written\" first, then the same lines, and writes nothing.\n--print-map reads the team home with no teamd and prints the map of what is there: a topic row for each topic note MEMORY.md links, each memory in each note, each memory kept in MEMORY.md, and after the line \"# reached by no index line:\" an index row for each memory file nothing reaches, so print, edit and apply is a split or a move."
    )]
    Regroup {
        #[arg(value_name = "PROJECT", help = "The project, a directory of memory/")]
        project: String,
        #[arg(
            long,
            value_name = "FILE",
            required_unless_present = "print_map",
            conflicts_with = "print_map",
            help = "The map to apply"
        )]
        map: Option<PathBuf>,
        #[arg(
            long,
            conflicts_with = "print_map",
            help = "Print what would be done and write nothing"
        )]
        dry_run: bool,
        #[arg(long, help = "Print the map of what is there, with no teamd")]
        print_map: bool,
    },
    #[command(
        about = "Check each project's memory index against its caps, and every memory's reachability",
        after_long_help = "Reads the team home with no teamd, memory/<project>/ for each project named, or each memory/<name>/ that holds a MEMORY.md when none is: its MEMORY.md against the 200 lines or 25,000 characters a session loads and the headroom of 150 lines or 18,750 characters, every memory file reached by a link line in MEMORY.md or in a topic note it links, each link whose file is missing, each index line with no whole link, and each topic note past the 4,096 bytes Claude Code's recall shows.\nPrints \"<project>: MEMORY.md <n> lines, <c> characters\" and a line for each finding: \"<project>: unreachable <file>\", \"<project>: <file> links <target>, which is missing\", \"<project>: <file> line <n> is an index line with no whole link\", \"<project>: <file> is <b> bytes, past the 4,096 bytes recall shows\", \"<project>: <file> cannot be read\", and the index past its cap or its headroom.\n--json prints {limits: {lines, characters, headroom_lines, headroom_characters, note_bytes}, projects}, each project {project, index: {lines, characters, kept, past_cap, past_headroom} or null, unreachable, missing: [{file, link}], broken: [{file, line}], large: [{file, bytes}], unread}.\nExits 0 with no finding, 1 with any (the JSON is still printed), 2 a malformed command line."
    )]
    Check {
        #[arg(
            value_name = "PROJECT",
            help = "A project, a directory of memory/; none checks each that holds a MEMORY.md"
        )]
        projects: Vec<String>,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Turn a rule into work: the script or hook that could hold it",
        after_long_help = "Sends the memory_ticket verb to teamd, which amends a proposed rule into a work proposal with the summary, the queue's to approve.\nPrints \"<id> is work now\"."
    )]
    Ticket {
        #[arg(value_name = "ID", value_parser = proposal, help = "The rule's proposal id")]
        id: ProposalId,
        #[arg(
            long,
            value_name = "TEXT",
            help = "The work: the script or hook that could enforce the rule"
        )]
        summary: String,
    },
}

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

pub fn run(
    platform: &dyn Platform,
    command: Command,
    stderr: &mut dyn Write,
) -> Result<(String, u8), ClientError> {
    if let Command::Check { projects, json } = command {
        return checked(platform, &projects, json);
    }
    plain(platform, command, stderr).map(|text| (text, 0))
}

fn plain(
    platform: &dyn Platform,
    command: Command,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    match command {
        Command::Collect { task, files } => collect(platform, &task, &files, stderr),
        Command::List { task, json } => list(platform, task.as_ref(), json),
        Command::Check { .. } => Ok(String::new()),
        Command::Approve {
            id,
            rule,
            topic,
            standalone,
        } => {
            let answer = client(platform)?.memory_approve(&MemoryApproveRequest {
                id: id.to_string(),
                rule,
                topic,
                standalone,
            })?;
            for warning in &answer.warnings {
                let _ignored = writeln!(stderr, "team memory approve: {warning}");
            }
            Ok(format!("filed {}\n", answer.file))
        }
        Command::Drop { id, reason } => {
            let answer = client(platform)?.memory_drop(&MemoryDropRequest {
                id: id.to_string(),
                reason,
            })?;
            let mut text = format!("dropped {}\n", answer.proposal);
            if let Some(file) = answer.unfiled {
                let _ = writeln!(text, "removed {file}");
            }
            Ok(text)
        }
        Command::Regroup {
            project,
            map,
            dry_run,
            print_map,
        } => match map {
            Some(path) if !print_map => regroup(platform, project, &path, dry_run, stderr),
            _ => printed(platform, &project),
        },
        Command::Ticket { id, summary } => {
            let answer = client(platform)?.memory_ticket(&MemoryTicketRequest {
                id: id.to_string(),
                summary,
            })?;
            Ok(format!("{} is {} now\n", answer.proposal, answer.kind))
        }
    }
}

fn regroup(
    platform: &dyn Platform,
    project: String,
    path: &std::path::Path,
    dry_run: bool,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let Some(bytes) = platform.read(path)? else {
        return Err(ClientError::local(ItemReason::MemoryRefused(format!(
            "{} is not there",
            path.display()
        ))));
    };
    let answer = client(platform)?.memory_regroup(&MemoryRegroupRequest {
        project,
        map: String::from_utf8_lossy(&bytes).into_owned(),
        dry_run,
    })?;
    for warning in &answer.warnings {
        let _ignored = writeln!(stderr, "team memory regroup: {warning}");
    }
    Ok(answer
        .lines
        .iter()
        .map(|line| format!("{line}\n"))
        .collect())
}

fn directory(
    platform: &dyn Platform,
    home: &std::path::Path,
    project: &str,
) -> Result<Directory, ClientError> {
    let mut files = Vec::new();
    for path in platform.files_in(&home.join(rules::directory(project)?))? {
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        if !Directory::wanted(name) {
            continue;
        }
        match platform.read(&path) {
            Ok(Some(bytes)) => files.push((
                name.to_owned(),
                Some(String::from_utf8_lossy(&bytes).into_owned()),
            )),
            Ok(None) => {}
            Err(_) => files.push((name.to_owned(), None)),
        }
    }
    Ok(Directory::new(project, files))
}

fn printed(platform: &dyn Platform, project: &str) -> Result<String, ClientError> {
    let home = platform.team_home()?;
    rules::printed_map(&directory(platform, &home, project)?)
        .map_err(|problems| ClientError::local(ItemReason::MemoryRefused(problems.join("\n"))))
}

fn indexed_projects(
    platform: &dyn Platform,
    home: &std::path::Path,
) -> Result<Vec<String>, ClientError> {
    let root = home.join(rules::DIRECTORY);
    let mut projects = Vec::new();
    for entry in std::fs::read_dir(&root).into_iter().flatten().flatten() {
        let Some(project) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        if rules::valid_name(&project)
            && platform
                .file_state(&root.join(&project).join(rules::INDEX))?
                .is_some()
        {
            projects.push(project);
        }
    }
    projects.sort();
    Ok(projects)
}

fn checked(
    platform: &dyn Platform,
    projects: &[String],
    json: bool,
) -> Result<(String, u8), ClientError> {
    let home = platform.team_home()?;
    let projects = if projects.is_empty() {
        indexed_projects(platform, &home)?
    } else {
        projects.to_vec()
    };
    let mut reports = Vec::new();
    for project in &projects {
        reports.push((
            project.clone(),
            rules::check(&directory(platform, &home, project)?),
        ));
    }
    let code = u8::from(reports.iter().any(|(_, report)| !report.clean()));
    if json {
        let answer = serde_json::json!({
            "limits": rules::limits(),
            "projects": reports
                .iter()
                .map(|(project, report)| report.json(project))
                .collect::<Vec<_>>(),
        });
        let text = serde_json::to_string(&answer).map_err(|error| {
            ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
        })?;
        return Ok((format!("{text}\n"), code));
    }
    let text = reports
        .iter()
        .flat_map(|(project, report)| report.lines(project))
        .map(|line| format!("{line}\n"))
        .collect();
    Ok((text, code))
}

fn collect(
    platform: &dyn Platform,
    task: &TaskId,
    given: &[Given],
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let mut files = Vec::new();
    for file in given {
        if let Some(bytes) = platform.read(&file.path)? {
            files.push(MemoryFile {
                project: file.project.clone(),
                path: file.path.display().to_string(),
                text: String::from_utf8_lossy(&bytes).into_owned(),
            });
        }
    }
    let answer = client(platform)?.memory_collect(&MemoryCollectRequest {
        task: task.to_string(),
        files,
    })?;
    for why in &answer.unread {
        writeln!(stderr, "team memory: not proposed: {why}").map_err(|error| {
            ClientError::local(TeamdReason::OutputUnwritable(error.to_string()))
        })?;
    }
    let mut text = String::new();
    for id in &answer.opened {
        let _ = writeln!(text, "proposed {id}");
    }
    for id in &answer.kept {
        let _ = writeln!(text, "kept {id}");
    }
    Ok(text)
}

fn list(platform: &dyn Platform, task: Option<&TaskId>, json: bool) -> Result<String, ClientError> {
    let mut answer = client(platform)?.memory_list()?;
    if let Some(task) = task {
        answer
            .items
            .retain(|item| item.from.iter().any(|from| *from == task.as_str()));
    }
    if json {
        let mut text = serde_json::to_string(&answer).map_err(|error| {
            ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
        })?;
        text.push('\n');
        return Ok(text);
    }
    Ok(answer.items.iter().map(line).collect())
}

fn line(item: &MemoryItem) -> String {
    let mut line = format!(
        "{} {} {} {}: {}",
        item.proposal, item.state, item.kind, item.project, item.summary
    );
    if let Some(file) = &item.file {
        let _ = write!(line, ", filed {file}");
    }
    line.push('\n');
    line
}
