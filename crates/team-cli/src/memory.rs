use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::Write;
use std::path::{Path, PathBuf};

use clap::Subcommand;
use team_api::client::{Client, ClientError};
use team_api::wire::{
    MemoryApproveRequest, MemoryCollectRequest, MemoryDropRequest, MemoryDueLimits,
    MemoryDueProject, MemoryDueQuery, MemoryDueReview, MemoryFile, MemoryItem,
    MemoryRegroupRequest, MemoryReviseRequest, MemoryTicketRequest,
};
use team_core::memory::{has_index, indexed_projects, read_directory};
use team_model::error::{ItemReason, TeamdReason};
use team_model::ids::{ProposalId, TaskId};
use team_model::memory as rules;
use team_model::memory::revise::Changes;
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
        after_long_help = "Sends the memory_approve verb to teamd, which content-scans the memory (surface team-memory), refuses a name its project's memory directory holds already unless --replace is given, stamps checked on the text (the day, the text's mark and approve) in place of any checked or asked line of its own, logs proposal-approved by the coordinator, and writes memory/<project>/<name>.md and its line: in the topic note memory/<project>/topic-<name>.md that --topic names, which leaves MEMORY.md as it was, or with --standalone in that directory's MEMORY.md.\nA project that keeps topic notes needs one of the two at each approve without --replace, and such a call with neither is refused naming its topics; a --topic with no note is refused naming them too, and both flags together are refused.\n--replace files the text over the memory of the same name and rewrites its line where it is listed, in the topic note or MEMORY.md, so it takes neither --topic nor --standalone; it is refused when the directory holds no memory of that name, and when the one it holds carries word or asked, since a memory of Daniel's word changes through a memory review's ask.\nA line for MEMORY.md (--standalone, or neither flag on a project with no topic note) is refused when the index would pass its headroom of 150 lines or 18,750 characters; a refused call stages and logs nothing.\nA call is refused too while a copy of the memory that an older teamd staged stands under an old name, until a start of teamd has turned it.\nA rule is refused until the memory review decides it: --rule files it the same way.\nA name is refused when it is MEMORY or starts topic- in any case, or when the project is no directory name.\nThe text is staged first under the team home's ignored .scratch/memory-filing/<id>.md, with where it goes in the record <id>.json beside it (MEMORY.md, a topic note, or over the memory of its name, with the mark of the text its approval judged), so a teamd stopped between the approval and the file finishes it at its next start on the holder, into the same topic, or over the same memory while that still holds the judged text; a filed memory deleted by hand is never filed again.\nLeft staged and named in teamd's log are one with no --replace whose file another memory took meanwhile, one whose topic note is gone, one with --replace whose memory changed, went or came to carry word or asked meanwhile, one whose record does not read, and one an older teamd staged that could not be turned into that form.\nPrints \"filed <file>\", and warns on stderr when the project's MEMORY.md is past the 200 lines or 25,000 characters a session loads or its headroom, and when the topic note passes the 4,096 bytes Claude Code's recall shows."
    )]
    Approve {
        #[arg(value_name = "ID", value_parser = proposal, help = "The memory's proposal id")]
        id: ProposalId,
        #[arg(long, help = "File a rule, as the memory review decided")]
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
        #[arg(
            long,
            help = "File it over the memory of the same name, its line rewritten where it is"
        )]
        replace: bool,
    },
    #[command(
        about = "Drop a memory, unfiled",
        after_long_help = "Sends the memory_drop verb to teamd, which logs proposal-dropped with the reason; a memory filed already loses its file and its line, in MEMORY.md or a topic note, first, but not when the file holds another text and a proposal of the same name was approved later, as after team memory approve --replace, filed yet or not; one approved whose text is still staged loses that staged copy when another memory holds its name, as the one a --replace was to go over does, and that memory stays, a line that is exactly the staged text's put right when that memory's file reads as a memory of that name.\nThe drop of an approved memory is refused when it would remove a memory file that carries word or asked, a memory of Daniel's word, which a memory review's ask retires: nothing is removed or logged, and the proposal keeps its state.\nThe drop of an approved memory is also refused while the file of its name is a link to nothing, and while a copy an older teamd staged cannot be turned into its text and record.\nPrints \"dropped <id>\", and \"removed <file>\" when it removed a filed one's file."
    )]
    Drop {
        #[arg(value_name = "ID", value_parser = proposal, help = "The memory's proposal id")]
        id: ProposalId,
        #[arg(long, value_name = "TEXT", help = "Why it is dropped")]
        reason: String,
    },
    #[command(
        about = "Rebuild a project's topic notes and MEMORY.md from a map",
        after_long_help = "With --map, sends the memory_regroup verb to teamd, which rebuilds memory/<project>/topic-<name>.md for each topic of the map (leaving as it is a note with no broken line that has the map's description and lists the memories the map files in it, in the map's order), memory/<project>/MEMORY.md (a line for each topic, then each memory kept in it), removes the topic notes the map drops and the memories it retires, as the coordinator's job of the memory writer; the map is tab-separated, one row a line, # lines and blank lines skipped: \"topic<TAB><name><TAB><description>\", \"<memory><TAB><topic>\", \"<memory><TAB>index\" for a line kept in MEMORY.md and \"<memory><TAB>retire<TAB><reason>\".\nIt refuses, writing nothing, a map with a wrong row, a memory file with no row, a topic note, or a memory the map does not retire, whose front-matter name does not make its file name, a MEMORY.md that would pass its headroom, and a topic note or MEMORY.md that holds prose; it replaces a cut or broken index line and names it.\nIt refuses the same way a retire of a memory that carries word or asked, a memory of Daniel's word, which a memory review's ask retires, naming every such memory the map retires.\nIt writes the changed topic notes, then MEMORY.md, then removes the dropped topic notes, then the retired files, so the same map run again finishes a stopped run.\nPrints \"topic-<name>.md: <n> memories, <b> bytes\" for each topic, \"MEMORY.md: <n> lines, <c> characters\", \"retired <name>: <reason>\" and \"removed topic-<name>.md\", and warns on stderr, prefixed \"team memory regroup: \", of each topic note past the 4,096 bytes Claude Code's recall shows, and of each line of a note it leaves as it is that is not the line the memory's description gives.\n--dry-run prints \"dry run: nothing written\" first, then the same lines, and writes nothing.\n--print-map reads the team home with no teamd and prints the map of what is there: a topic row for every topic note, those MEMORY.md links first, each memory in each note, each memory kept in MEMORY.md, and after the line \"# reached by no index line:\" an index row for each memory file nothing reaches, so print, edit and apply is a split or a move.\nA memory two notes list stays in the first, and a # line of the map names the note that loses it, as one names a note that lists a memory with no file. --print-map refuses a file it cannot read and a topic note that holds prose or whose front-matter name does not make its file name."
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
        about = "Apply a memory review's changes file: keep, replace, retire or ask, and decide its waiting rules",
        after_long_help = "Sends the memory_revise verb to teamd, which applies the rows of the changes file to the memory directories of the task's project, as the coordinator's job of the memory writer; the task is an open task of the path memory-review.\nThe file is tab-separated, one row a line, # lines and blank lines skipped:\n  \"keep<TAB><directory><TAB><memory><TAB><mark>\": it was read and is right, and gets today's stamp.\n  \"replace<TAB><directory><TAB><memory><TAB><mark><TAB><reason>\": its new text is the file <directory>/<memory>.md beside the changes file, and the line that links it is rewritten in place from the new description.\n  \"retire<TAB><directory><TAB><memory><TAB><mark><TAB><reason>\": it goes, with its line in MEMORY.md or a topic note.\n  \"ask<TAB><directory><TAB><memory><TAB><mark><TAB><question>\": its change is Daniel's to decide, and it gains the line asked: <TASK>, and no stamp.\n  \"file<TAB><proposal><TAB><topic, or index>\": the waiting rule becomes a memory listed in that topic note, or in MEMORY.md for index, as team memory approve --rule files it, stamped with the task.\n  \"ticket<TAB><proposal><TAB><summary>\": the waiting rule becomes a work proposal, as team memory ticket makes it.\n  \"drop<TAB><proposal><TAB><reason>\": the waiting rule is dropped, as team memory drop does it.\nThe mark is the one team memory due --list or team memory mark gave for the text that was read, \"-\" for a file that cannot be read.\nIt refuses the whole file, writing nothing, with a line \"line <n>: <why>\" for each problem, a missing replacement first and alone, before the other rows are judged: a wrong row, a directory of another project, two rows for one memory or proposal, a keep, a replace or an ask of a memory that is not there, a memory changed since it was read, a replacement that is not that memory, has an until that is no condition or that the content scan (surface team-memory) finds a secret in, a keep or an ask of a file that is no readable memory, a keep of a memory whose until is met or is no condition, and, while the ledger holds no answer of Daniel's to the ask memory of the task, a replace or a retire of a memory that carries word or asked, or a replace that adds word. A replace that only adds a word, an until or both where there was none needs no answer, nor does a retire of a memory whose until is met. It refuses it too for a rule row of a proposal that is not a waiting rule of the task's project, and for a file row whose topic is not there, of whose memory an older teamd's staged copy stands under an old name, that the content scan refuses, that MEMORY.md has no room for, or whose rule has the name of a memory the directory holds or of another file row's rule.\nIt writes the replaces, then the keeps and asks, then the rule rows, then the retires, so the same file run again finishes a stopped run: a row it finds done is \"already replaced\" or \"already gone\", a rule row \"already done\", and a rule it approved but could not file is filed. Each write to a memory checks its mark once more, and stops the run there when the memory changed since the rows were judged.\nPrints \"replaced <directory>/<memory>\", \"asked <directory>/<memory>\", \"retired <directory>/<memory>: <reason>\", \"unguarded: <directory>/<memory> was no readable memory\" for a row applied to such a file, and \"<directory>: <k> kept, <r> replaced, <t> retired, <a> asked\" for each directory, and for rule rows \"filed <proposal> as <file>\", \"ticketed <proposal>\", \"dropped <proposal>\" and \"rules: <f> filed, <t> ticketed, <d> dropped\", and warns on stderr, prefixed \"team memory revise: \", of a replaced memory no line links and of what filing a rule warns of.\n--dry-run prints \"dry run: nothing written\" first, then the same lines, and writes nothing; a row that lacks only Daniel's answer is not refused there and prints \"waits for Daniel's answer: <directory>/<memory>\".\nExits 0, 1 when it is refused, a missing file included, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Revise {
        #[arg(value_name = "TASK", value_parser = task, help = "The review's task, as T<n>")]
        task: TaskId,
        #[arg(
            long,
            value_name = "FILE",
            help = "The changes file, each replacement beside it as <directory>/<memory>.md"
        )]
        file: PathBuf,
        #[arg(long, help = "Print what would be done and write nothing")]
        dry_run: bool,
    },
    #[command(
        about = "Check each project's memory index against its caps, and every memory's reachability",
        after_long_help = "Reads the team home with no teamd, memory/<project>/ for each project named, or each memory/<name>/ that holds a MEMORY.md when none is: its MEMORY.md against the 200 lines or 25,000 characters a session loads and the headroom of 150 lines or 18,750 characters, every memory file reached by a link line in MEMORY.md or in a topic note it links, each link whose file is missing, each index line with no whole link, and each topic note past the 4,096 bytes Claude Code's recall shows.\nPrints \"<project>: MEMORY.md <n> lines, <c> characters\" and a line for each finding: \"<project>: unreachable <file>\", \"<project>: <file> links <target>, which is missing\", \"<project>: <file> line <n> is an index line with no whole link\", \"<project>: <file> is <b> bytes, past the 4,096 bytes recall shows\", \"<project>: <file> cannot be read\", and the index past its cap or its headroom.\n--json prints {limits: {lines, characters, headroom_lines, headroom_characters, note_bytes}, projects}, each project {project, index: {lines, characters, kept, past_cap, past_headroom} or null, unreachable, missing: [{file, link}], broken: [{file, line}], large: [{file, bytes}], unread}.\nExits 0 with no finding, 1 with any (the JSON is still printed), 2 a malformed command line, 75 when memory/ or a project's directory cannot be read, or a project's MEMORY.md is a link or a directory, naming the path it could not read."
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
        about = "Say which projects' memories are due for a check, and list one project's",
        after_long_help = "Reads teamd's memory_due answer, for each project named, or every project of the registry in its order when none is: how many of its memories and waiting rules are due for a check, how late the oldest check of a memory with no asked line is, counted from the project's first review at the earliest and 0 before one, its last review (a task of path memory-review), one still open, and whether the next one is due. The team's own project counts memory/coordinator/, memory/assistant/ and each directory of memory/ that no project owns beside its own.\nA memory is due when its until has come (ended) or cannot be judged, when its file cannot be read or its front matter is broken (both unreadable), when it was never checked or was edited since its last check, and when that check is as old as the days between checks; a rule is due when it has waited its days for a decision. A memory whose asked names an open task waits on Daniel and is not due.\nPrints a line for each project: \"<project>: <d> due of <n> memories and <w> waiting rules (<e> ended, <u> unreadable, <c> never checked or edited since, <o> checked <days> days ago or more, <r> rules waiting <days> days), oldest check <l> days late, <a> asked of Daniel; last review <T<m>, opened <date>|none>; <state>\", the state \"review due: <reason>\", \"review open: T<n>\" or \"not due\"; the reason \"a memory has ended\" is given for an until that cannot be judged too.\n--list prints one project's due memories and every waiting rule, due or not, up to --limit rows, in the order a review takes them, after three lines that start with #: the project, its previous review, and the standing text to read or the review that last read it. A row is tab-separated: \"memory<TAB><directory><TAB><name><TAB><mark><TAB><reason>\", or \"rule<TAB><id><TAB><n>d<TAB><file><TAB><summary>\", the file, under the team home, holding the rule's whole text.\n--json prints one object of schema team-memory-due/1: {schema, limits: {days_between_checks, days_a_rule_waits, rows_a_review, days_between_reviews}, projects, findings}, each project {project, directories, memories, waiting_rules, due: {ended, unreadable, unchecked, aged, rules}, late_days, asked, standing: {task, opened} or null, last: {task, opened} or null, open, review_due, reason}, and a finding {task, kind, session, name, next, text} of kind memory-due for each project whose review is due; with --list it holds the list's text as list.\nWrites nothing.\nExits 0 whatever is due, 1 for a project the registry does not hold, naming it, 2 a malformed command line, --list with no project or with two included, 75 when teamd does not answer, or when memory/ or a project's directory cannot be read, naming the path it could not read."
    )]
    Due {
        #[arg(
            value_name = "PROJECT",
            help = "A project of the registry; none answers for every one"
        )]
        projects: Vec<String>,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
        #[arg(
            long,
            help = "List the one project's due memories and its waiting rules"
        )]
        list: bool,
        #[arg(
            long,
            value_name = "N",
            requires = "list",
            help = "At most this many rows in the list; without it, the rows a review takes"
        )]
        limit: Option<usize>,
    },
    #[command(
        about = "Print the mark of a memory file as it is now",
        after_long_help = "Reads each file itself, with no teamd, and prints \"<mark><TAB><file>\" for each, in the order given: the mark team memory due --list gives a memory, which its check's stamp holds, so a memory whose mark has changed was edited since. The stamp itself and the keys a check writes are outside the mark.\nA file that cannot be read has the mark \"-\".\nWrites nothing.\nExits 0, 1 when a file is not there, naming it and printing no mark, 2 a malformed command line."
    )]
    Mark {
        #[arg(value_name = "FILE", required = true, help = "A memory's file")]
        files: Vec<PathBuf>,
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
        Command::Due {
            projects,
            json,
            list,
            limit,
        } => due(
            platform,
            &MemoryDueQuery {
                projects,
                list,
                limit,
            },
            json,
        ),
        Command::Mark { files } => marks(platform, &files),
        Command::Approve {
            id,
            rule,
            topic,
            standalone,
            replace,
        } => {
            let answer = client(platform)?.memory_approve(&MemoryApproveRequest {
                id: id.to_string(),
                rule,
                topic,
                standalone,
                replace,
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
        Command::Revise {
            task,
            file,
            dry_run,
        } => revise(platform, &task, &file, dry_run, stderr),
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
    path: &Path,
    dry_run: bool,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let map = text_of(platform, path)?;
    let answer = client(platform)?.memory_regroup(&MemoryRegroupRequest {
        project,
        map,
        dry_run,
    })?;
    for warning in &answer.warnings {
        let _ignored = writeln!(stderr, "team memory regroup: {warning}");
    }
    Ok(printed_lines(&answer.lines))
}

fn revise(
    platform: &dyn Platform,
    task: &TaskId,
    file: &Path,
    dry_run: bool,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let changes = text_of(platform, file)?;
    let mut replacements = BTreeMap::new();
    let mut missing = Vec::new();
    for row in Changes::parse(&changes).replaces() {
        let path = file.with_file_name(format!("{}.md", row.key()));
        match platform.read(&path)? {
            Some(bytes) => {
                replacements.insert(row.key(), String::from_utf8_lossy(&bytes).into_owned());
            }
            None => missing.push(format!(
                "line {}: its replacement {} is not there",
                row.line,
                path.display()
            )),
        }
    }
    if !missing.is_empty() {
        return Err(ClientError::local(ItemReason::MemoryRefused(
            missing.join("\n"),
        )));
    }
    let answer = client(platform)?.memory_revise(&MemoryReviseRequest {
        task: task.to_string(),
        changes,
        replacements,
        dry_run,
    })?;
    for warning in &answer.warnings {
        let _ignored = writeln!(stderr, "team memory revise: {warning}");
    }
    Ok(printed_lines(&answer.lines))
}

fn text_of(platform: &dyn Platform, path: &Path) -> Result<String, ClientError> {
    platform.read(path)?.map_or_else(
        || {
            Err(ClientError::local(ItemReason::MemoryRefused(format!(
                "{} is not there",
                path.display()
            ))))
        },
        |bytes| Ok(String::from_utf8_lossy(&bytes).into_owned()),
    )
}

fn printed_lines(lines: &[String]) -> String {
    lines.iter().map(|line| format!("{line}\n")).collect()
}

fn printed(platform: &dyn Platform, project: &str) -> Result<String, ClientError> {
    let home = platform.team_home()?;
    rules::printed_map(&read_directory(platform, &home, project)?)
        .map_err(|problems| ClientError::local(ItemReason::MemoryRefused(problems.join("\n"))))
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
        platform.directories_in(&home.join(rules::DIRECTORY))?;
        for project in projects {
            has_index(platform, &home, project)?;
        }
        projects.to_vec()
    };
    let mut reports = Vec::new();
    for project in &projects {
        reports.push((
            project.clone(),
            rules::check(&read_directory(platform, &home, project)?),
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

fn due(platform: &dyn Platform, query: &MemoryDueQuery, json: bool) -> Result<String, ClientError> {
    if let Some(name) = query.projects.iter().find(|name| !rules::valid_name(name)) {
        return Err(ClientError::local(ItemReason::MemoryRefused(format!(
            "{name:?} is no project's name"
        ))));
    }
    let answer = client(platform)?.memory_due(query)?;
    if json {
        let text = serde_json::to_string(&answer).map_err(|error| {
            ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string()))
        })?;
        return Ok(format!("{text}\n"));
    }
    Ok(answer.list.unwrap_or_else(|| {
        answer
            .projects
            .iter()
            .map(|project| due_line(project, &answer.limits))
            .collect()
    }))
}

fn due_line(project: &MemoryDueProject, limits: &MemoryDueLimits) -> String {
    let due = &project.due;
    let last = project.last.as_ref().map_or_else(
        || "none".to_owned(),
        |MemoryDueReview { task, opened }| format!("{task}, opened {opened}"),
    );
    let state = match (&project.reason, &project.open) {
        (Some(reason), _) => format!("review due: {reason}"),
        (None, Some(task)) => format!("review open: {task}"),
        (None, None) => "not due".to_owned(),
    };
    format!(
        "{}: {} due of {} memories and {} waiting rules ({} ended, {} unreadable, {} never checked or edited since, {} checked {} days ago or more, {} rules waiting {} days), oldest check {} days late, {} asked of Daniel; last review {last}; {state}\n",
        project.project,
        due.total(),
        project.memories,
        project.waiting_rules,
        due.ended,
        due.unreadable,
        due.unchecked,
        due.aged,
        limits.days_between_checks,
        due.rules,
        limits.days_a_rule_waits,
        project.late_days,
        project.asked,
    )
}

fn marks(platform: &dyn Platform, files: &[PathBuf]) -> Result<String, ClientError> {
    let mut text = String::new();
    for path in files {
        let read = match platform.read(path) {
            Ok(None) => {
                return Err(ClientError::local(ItemReason::MemoryRefused(format!(
                    "{} is not there",
                    path.display()
                ))));
            }
            Ok(Some(bytes)) => Some(String::from_utf8_lossy(&bytes).into_owned()),
            Err(_) => None,
        };
        let _ = writeln!(text, "{}\t{}", rules::mark(read.as_deref()), path.display());
    }
    Ok(text)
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
