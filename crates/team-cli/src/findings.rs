use std::path::{Path, PathBuf};

use clap::Subcommand;
use serde::Serialize;
use team_api::client::{Client, ClientError};
use team_api::wire::{
    FindingListed, FindingsFate, FindingsListAnswer, FindingsLookQuery, FindingsNumbersAnswer,
    FindingsNumbersQuery, FindingsRecordRequest, FindingsTriageRequest,
};
use team_model::error::{ItemReason, PlatformReason, TeamdReason};
use team_model::ids::{FindingId, ProposalId, TaskId, Ts};
use team_model::memory::valid_name;
use team_platform::Platform;

use crate::queue::{bin, proposal, task};
use crate::{notes_look, queue_review};

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Record a review's plain notes as findings in the task's proposals for them",
        after_long_help = "Sends the findings_record verb to teamd, which reads the review from the ledger and its project from the registry: each of its plain notes that it did not send back becomes a finding of the project's open review-notes proposal for the task, <project>-t<n>-review-notes, or the next free -<k> once that one is opened or gone (or, in a notes_look project, approved), whose body gets the review's section, each note's text copied from FILE, each review once. In a project that sets design_watch the proposal stays proposed and its findings pending, for the architecture review's triage; in a project that sets notes_look and not design_watch, the notes the review's user list marks go into <project>-t<n>-user-notes, approved at priority 2, their findings kept at once, held until T<n> merges after the review or closes (the next free -<k> once that has happened or it is opened or gone), and every other note's proposal stays proposed and its findings pending, for the notes look; in any other project it is approved by rule and its findings kept at once. A finding left pending 14 days after its review expires at a heartbeat mark. A finding's id names no project, so a review of another project logged at the same second as one recorded already, its notes holding the same ids, is refused."
    )]
    Record {
        #[arg(value_name = "TASK", value_parser = task, help = "The task, as T<n>")]
        task: TaskId,
        #[arg(value_name = "PROJECT", help = "The project the review is of")]
        project: String,
        #[arg(value_name = "REVIEW", value_parser = time, help = "The review's time in the ledger")]
        review: Ts,
        #[arg(
            value_name = "FILE",
            help = "The review's findings file, or - for none"
        )]
        file: PathBuf,
    },
    #[command(
        about = "Give a recorded finding its fate",
        after_long_help = "Sends the findings_triage verb to teamd."
    )]
    Triage {
        #[arg(
            value_name = "FINDING",
            value_parser = finding,
            help = "The finding's id, <task>/<its review's time>/<its number>"
        )]
        finding: FindingId,
        #[command(subcommand)]
        fate: Fate,
    },
    #[command(
        about = "List the findings",
        after_long_help = "Reads teamd's findings_list answer: one line a finding, its id, state, note and proposal and the text its proposal's body holds, or with --json the answer as teamd gives it, {findings: [...]}."
    )]
    List {
        #[arg(long, help = "Only those with no fate yet")]
        pending: bool,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Say how many tasks fix review notes, how long their chains are and what became of the notes",
        after_long_help = "Reads teamd's findings_numbers answer for the project, from SINCE to UNTIL, now with no --until, from the ledger as it stood at UNTIL: nothing logged after it counts.\nA task fixes review notes when a proposal it opened holds a note kept as a patch, or takes a proposal that does, whatever its title. A chain is counted in tasks, the task whose review left the note, the task that fixed it, and on; it ends in a task opened in the window and is followed back past SINCE.\nPrints five lines: \"<project>, <since> to <until>\"; \"tasks opened: <n>; fix review notes: <f> (<p>%, <q> for each 100 notes recorded); of those, fix notes another such task left: <s>\"; \"deepest chain: <d> tasks, ending in T<n>\", or \"deepest chain: 0 tasks\" with no such task; \"notes: <r> recorded, <u> marked user, <x> dropped, <e> expired; taken by those tasks: <t>, <w> of them left by such tasks (<z>%); left by their reviews: <l>\"; and \"those tasks: <m> merged, <v> reviews\". The notes recorded, dropped and expired are those of the window. A percentage or a rate with nothing to divide by is -.\nThen one line for each look, a task of the path notes-look, opened in the window: \"look T<n>, opened <ts>: <c> causes, <o> opened as tasks, whose reviews left <l> notes\". Its causes are the work proposals that name the look's task in their from, and <l> counts the notes that the reviews of their opened tasks left.\n--json prints one object of schema team-findings-numbers/1: {schema, project, since, until, tasks_opened, fix_notes, fix_notes_percent, fix_notes_per_hundred_notes, fix_notes_after_another, deepest_chain, deepest_chain_task, notes_recorded, notes_user, notes_dropped, notes_expired, notes_taken, notes_taken_left, notes_taken_left_percent, notes_left_by_their_reviews, tasks_merged, reviews, looks}, each of looks {task, opened, causes, tasks_opened, notes_left}, null where the text prints - or names no task.\nWrites nothing.\nExits 0, 1 for a project the registry does not hold, naming it, 2 a malformed command line, --until before --since included, 75 when teamd does not answer."
    )]
    Numbers {
        #[arg(value_name = "PROJECT", help = "A project of the registry")]
        project: String,
        #[arg(long, value_name = "TS", value_parser = time, help = "Where the window starts, as 2026-12-10T09:30:00Z")]
        since: Ts,
        #[arg(long, value_name = "TS", value_parser = time, help = "Where the window ends; now without it")]
        until: Option<Ts>,
        #[arg(long, help = "Print one JSON object")]
        json: bool,
    },
    #[command(
        about = "Say whether a project's weekly notes look is due, list what it reads, or check or apply its files",
        after_long_help = "Without an option, reads teamd's findings_look answer for the project, which sets notes_look and not design_watch, and the reset of the weekly quota from team-quota status --json.\nA note waits while it is pending in a review-notes proposal of the project that is still proposed, once its task has merged later than its review or has closed.\nPrints one line, the first that holds:\n\"notes look open: T<n>, opened <ts>\", while a task of the path notes-look is open in the project and does not wait on Daniel;\n\"notes look due since <since>: <n> notes wait (last look T<m>, opened <ts>)\", or \"(no look yet)\", when a waiting note's review and the last look's opening are both older than the last weekly reset, or with no reading of the reset when 7 days have passed since the later of the two, the oldest waiting note's review standing for the first;\n\"notes look not due: no note waits\";\n\"notes look not due: <n> notes wait, the oldest from <ts>; the next look after the reset at <next>\", or \"the next from <next> (no quota reading)\".\nThe last look is the one opened last that is still open or whose planner reported done.\n\n--list prints what a look reads, from teamd's answer alone: comment lines, then one tab-separated row for each waiting note, ordered by task, review time and note number.\nThe comment lines are \"# notes look list <ts>\"; \"# project <name>\"; \"# first look T<n>, opened <ts>\" and \"# earlier look ...\", the one opened last, each none before there is one; \"# notes <n>, shards <k>\"; \"# expired unread since then: <findings>\", since the earlier look, or within 14 days with none; \"# not merged yet: <findings>\", notes a later look reads; and \"# still open: <tasks>\", the listed notes' tasks that have not ended.\nThen a tab-separated \"# pattern\" line for each known pattern: its slug; the tasks that count towards a search now, or -; its last search, \"<proposal> standing\" or \"<proposal> ended <ts>\", each with its task when it has one, or -; its newest finding; and that note's first line.\nThen a tab-separated \"# kept\" line for each note of the project kept for a task, patch or design, whose proposal still stands in the queue or is being built: the finding, its proposal, the proposal's priority and the note's first line.\n\"# columns\" names the columns of a row: finding, shard (from 1, at most 25 notes each), scope (change or before), design (yes or -), body (the proposal's body, proposals/<hash>.md in the team home, or - with no proposal) and text (the note's first line, or - when the body cannot be read).\nA pattern's tasks are the distinct tasks whose notes carry it, reviewed within the last 28 days and after its last search ended. None count while a search stands, and 3 make a search due.\n\n--check reads DIR alone, with no teamd and no registry: list.tsv, the list as --list printed it; rows.tsv, one line for each note of the list; causes.tsv, one line for each cause; and causes/<cause>.md, its body: what the cause is, what must hold once it is fixed and how a builder shows it. A line of rows.tsv or causes.tsv that is blank or starts with # is skipped.\nrows.tsv is finding, fate, cause, pattern, ground and reason, tab-separated. The fate is patch or drop. The cause is a slug for a patch, of lower-case letters, digits and hyphens, and - for a drop. The pattern is the slug of the kind of code or test problem a patch is about, or -, and - for a drop. The reason says why.\nThe ground of a patch is user for a fault a user would hit that no reviewer had marked, which takes no pattern and no search's cause, and else -. The ground of a drop is gone (the fault is gone or already fixed), no-effect (a change would have no effect now), repeat (another note says it) or harmless (wording that misleads nobody), and its reason names something a reader can open: a task or hand-off id, a commit, a pull request, a time, a file and line or a URL. A repeat's reason names first the finding that stays, a patch of these rows or one on a # kept line. A user fault is dropped on repeat alone, and only when the finding that stays is a user patch of these rows or a # kept one at priority 2, which --check does not check: it cannot tell which drop is such a fault.\ncauses.tsv is cause, size, path, priority, after and summary, tab-separated. The size is S, for at most 10 notes, or M, and M for a search. The path is bug for a cause with a user fault, else feature for M or a search, else small. The priority is 2 with a user fault, else 3. The after is -, \"T<n> merged\" or \"T<n> phase <k> merged\", on a task of # still open. The summary is one line. The cause rest gathers notes that share nothing.\nA pattern is due when the tasks on its # pattern line and those of these rows come to 3 by the rule above. Only a pattern with a row here competes. The one with the most tasks, then the first by slug, must have its rows in the cause search-<pattern>.\nPrints \"<n> notes: <p> into <c> causes, <d> dropped\", \"dropped: <a> gone, <b> no effect now, <r> repeats, <h> harmless wording\", \"<u> faults a user would hit that no reviewer had marked\", \"search: <pattern> (<tasks>)\" or \"search: none\", and \"also due: <patterns>\" for the other due ones; or one line for each problem found.\n\n--apply DIR --task T<n> turns those files into the queue's proposals, with teamd and no registry, so it works in a project that has turned notes_look off since. --task takes any task the ledger holds. It runs --check first and prints what that finds. It refuses, before writing anything, a cause whose proposal id is taken by a proposal whose from does not name the task.\nIt then works in this order: each cause is proposed, of kind work, as <project>-notes-<cause>-<t<n>>, a search as <project>-search-<pattern>-<t<n>>, its body the cause's text and then \"## Notes\" with each note's id and whole block, its from the notes' tasks and T<n>, its after that of its row alone; each note gets its fate, patches before drops, with its pattern; and each proposal still proposed is amended, its body and its from, when its body's notes are not the cause's, as after one was left, then approved, by coordinator, for the reason \"notes look T<n>\".\nA note that expired or got another fate before this look gave it one is left: it is in no body this look approves, and a cause with no note remaining is not proposed, or is dropped. A proposal already approved is not touched, so a note its body does not hold is left too. A cause's proposal that was dropped or expired before any approval is named while the cause still has a note. A repeat is dropped only while the note it names is kept, or is about to be, in a proposal that stands, is being built or has merged; else it is left too. A note that these rows patch, but that was kept in another proposal meanwhile, counts only once that proposal's task has merged.\nPrints \"left: <finding>: <its state>\" for each note left and \"left: <proposal>: <its state>\" for each such proposal, then --check's counts, then \"## Dropped\" and one line for each drop, \"<finding> (<ground>): <text, at most 120 characters>: <reason>\", the harmless ones first.\nRun again after any stop, it makes what is missing and writes nothing twice.\n\nWithout --apply, writes nothing.\nExits 0; 1, with neither --check nor --apply, for a project the registry does not hold, one that does not set notes_look or one that sets design_watch beside it, naming it; 1 with --check or --apply for a problem found or a file it cannot read; 1 with --apply for a note or a proposal left, a taken id, a task the ledger does not hold or a write teamd refuses; 2 a malformed command line; 75, without --check, when teamd does not answer."
    )]
    Look {
        #[arg(
            value_name = "PROJECT",
            help = "A project of the registry that sets notes_look"
        )]
        project: String,
        #[arg(
            long,
            help = "Print every waiting note with the known patterns, for a look to read"
        )]
        list: bool,
        #[arg(
            long,
            value_name = "DIR",
            conflicts_with = "list",
            help = "Check a look's files in DIR: list.tsv, rows.tsv, causes.tsv and causes/"
        )]
        check: Option<PathBuf>,
        #[arg(
            long,
            value_name = "DIR",
            conflicts_with_all = ["list", "check"],
            requires = "task",
            help = "Apply a look's checked files in DIR: a proposal for each cause, a fate for each note"
        )]
        apply: Option<PathBuf>,
        #[arg(
            long,
            value_name = "T<n>",
            value_parser = task,
            requires = "apply",
            help = "The look's task, which --apply names the proposals after"
        )]
        task: Option<TaskId>,
    },
}

#[derive(Debug, Subcommand)]
pub enum Fate {
    #[command(
        about = "Keep it as a patch, in a proposal",
        after_long_help = "Sends the findings_triage verb to teamd.\n--pattern names the kind of code or test problem the patch is about, a slug of lower-case letters, digits and hyphens that starts with a letter or a digit; any other value is refused."
    )]
    Patch {
        #[arg(value_name = "PROPOSAL", value_parser = proposal, help = "The proposal that carries it")]
        proposal: ProposalId,
        #[arg(
            long,
            value_name = "SLUG",
            help = "The kind of code problem it shows, which the looks count across tasks"
        )]
        pattern: Option<String>,
    },
    #[command(
        about = "Keep it as a design change, in a proposal",
        after_long_help = "Sends the findings_triage verb to teamd."
    )]
    Design {
        #[arg(value_name = "PROPOSAL", value_parser = proposal, help = "The proposal that carries it")]
        proposal: ProposalId,
    },
    #[command(
        about = "Let it go",
        after_long_help = "Sends the findings_triage verb to teamd."
    )]
    Drop,
}

fn time(word: &str) -> Result<Ts, String> {
    Ts::new(word).map_err(|error| error.to_string())
}

fn finding(word: &str) -> Result<FindingId, String> {
    FindingId::new(word).map_err(|error| error.to_string())
}

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

pub fn run(platform: &dyn Platform, command: Command) -> Result<(String, u8), ClientError> {
    let done = |text| (text, 0);
    match command {
        Command::Record {
            task,
            project,
            review,
            file,
        } => {
            let (file, text) = findings_file(&file)?;
            let request = FindingsRecordRequest {
                task: task.to_string(),
                project,
                review: review.to_string(),
                file,
                text,
                home: std::env::var("HOME").ok().filter(|home| !home.is_empty()),
            };
            let answer = client(platform)?.findings_record(&request)?;
            Ok(done(
                answer
                    .lines
                    .iter()
                    .map(|line| format!("{line}\n"))
                    .collect(),
            ))
        }
        Command::Triage { finding, fate } => {
            let (fate, proposal, pattern) = match fate {
                Fate::Patch { proposal, pattern } => (FindingsFate::Patch, Some(proposal), pattern),
                Fate::Design { proposal } => (FindingsFate::Design, Some(proposal), None),
                Fate::Drop => (FindingsFate::Drop, None, None),
            };
            let request = FindingsTriageRequest {
                finding: finding.to_string(),
                fate,
                proposal: proposal.map(|proposal| proposal.to_string()),
                pattern,
            };
            Ok(done(format!(
                "{}\n",
                client(platform)?.findings_triage(&request)?.line
            )))
        }
        Command::Numbers {
            project,
            since,
            until,
            json,
        } => {
            named(&project)?;
            let query = FindingsNumbersQuery {
                project,
                since: since.to_string(),
                until: until.map(|until| until.to_string()),
            };
            let answer = client(platform)?.findings_numbers(&query)?;
            if json {
                return printed(&answer).map(done);
            }
            Ok(done(numbers(&answer)))
        }
        Command::Look {
            project,
            list,
            check,
            apply,
            task,
        } => {
            named(&project)?;
            if let Some(directory) = check {
                return notes_look::check(&project, &directory);
            }
            if let (Some(directory), Some(task)) = (apply, task) {
                return notes_look::apply(&client(platform)?, project, &task, &directory);
            }
            let query = FindingsLookQuery { project, list };
            let answer = client(platform)?.findings_look(&query)?;
            Ok(done(match answer.list {
                Some(list) => list,
                None => {
                    let reading = queue_review::reading(platform, &bin());
                    let now = jiff::Timestamp::now();
                    format!("{}\n", notes_look::line(reading, &answer.look, now))
                }
            }))
        }
        Command::List { pending, json } => {
            let mut answer = client(platform)?.findings_list()?;
            if pending {
                answer.findings.retain(|found| found.state == "pending");
            }
            if json {
                return printed(&answer).map(done);
            }
            Ok(done(shown(&answer, pending)))
        }
    }
}

fn named(project: &str) -> Result<(), ClientError> {
    if valid_name(project) {
        return Ok(());
    }
    Err(ClientError::local(ItemReason::FindingsRefused(format!(
        "{project:?} is no project's name"
    ))))
}

fn printed<T: Serialize>(answer: &T) -> Result<String, ClientError> {
    serde_json::to_string(answer)
        .map(|text| format!("{text}\n"))
        .map_err(|error| ClientError::local(TeamdReason::AnswerNotSerialized(error.to_string())))
}

fn numbers(answer: &FindingsNumbersAnswer) -> String {
    let count = |found: Option<usize>| found.map_or_else(|| "-".to_owned(), |n| n.to_string());
    let percent = |found: Option<usize>| found.map_or_else(|| "-".to_owned(), |n| format!("{n}%"));
    let ending = answer
        .deepest_chain_task
        .as_ref()
        .map(|task| format!(", ending in {task}"))
        .unwrap_or_default();
    let looks = answer.looks.iter().map(|look| {
        format!(
            "look {}, opened {}: {} causes, {} opened as tasks, whose reviews left {} notes",
            look.task, look.opened, look.causes, look.tasks_opened, look.notes_left,
        )
    });
    [
        format!("{}, {} to {}", answer.project, answer.since, answer.until),
        format!(
            "tasks opened: {}; fix review notes: {} ({}, {} for each 100 notes recorded); of those, fix notes another such task left: {}",
            answer.tasks_opened,
            answer.fix_notes,
            percent(answer.fix_notes_percent),
            count(answer.fix_notes_per_hundred_notes),
            answer.fix_notes_after_another,
        ),
        format!("deepest chain: {} tasks{ending}", answer.deepest_chain),
        format!(
            "notes: {} recorded, {} marked user, {} dropped, {} expired; taken by those tasks: {}, {} of them left by such tasks ({}); left by their reviews: {}",
            answer.notes_recorded,
            answer.notes_user,
            answer.notes_dropped,
            answer.notes_expired,
            answer.notes_taken,
            answer.notes_taken_left,
            percent(answer.notes_taken_left_percent),
            answer.notes_left_by_their_reviews,
        ),
        format!(
            "those tasks: {} merged, {} reviews",
            answer.tasks_merged, answer.reviews
        ),
    ]
    .into_iter()
    .chain(looks)
    .map(|line| format!("{line}\n"))
    .collect()
}

fn findings_file(file: &Path) -> Result<(Option<String>, Option<String>), ClientError> {
    if file == Path::new("-") {
        return Ok((None, None));
    }
    let path = if file.is_absolute() {
        file.to_path_buf()
    } else {
        std::env::current_dir()
            .map_err(|error| {
                ClientError::local(PlatformReason::CurrentDirectoryUnreadable(
                    error.to_string(),
                ))
            })?
            .join(file)
    };
    let text = std::fs::read(&path)
        .ok()
        .map(|bytes| String::from_utf8_lossy(&bytes).into_owned());
    Ok((Some(path.to_string_lossy().into_owned()), text))
}

fn shown(answer: &FindingsListAnswer, pending: bool) -> String {
    if answer.findings.is_empty() {
        return if pending {
            "No finding is pending.\n".to_owned()
        } else {
            "No finding is recorded.\n".to_owned()
        };
    }
    answer.findings.iter().map(line).collect()
}

fn line(found: &FindingListed) -> String {
    let scope = if found.design {
        format!("{}, design", found.note)
    } else if found.user {
        format!("{}, user", found.note)
    } else {
        found.note.clone()
    };
    let fate = found
        .fate
        .as_ref()
        .map(|fate| format!(" as {fate}"))
        .unwrap_or_default();
    let place = found.proposal.as_ref().unwrap_or(&found.recorded_in);
    let text = found.text.as_deref().unwrap_or("its text is in the review");
    let pattern = found
        .pattern
        .as_ref()
        .map(|pattern| format!(", pattern {pattern}"))
        .unwrap_or_default();
    format!(
        "{} {}{fate} ({scope}) in {place}{pattern}: {text}\n",
        found.finding, found.state
    )
}
