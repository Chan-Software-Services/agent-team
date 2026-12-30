use std::io::Write;
use std::path::{Path, PathBuf};

use clap::{ArgGroup, Args, Subcommand};
use team_api::client::{Client, ClientError};
use team_api::wire::{
    AppendRequest, PushDue, QueueAmendRequest, QueueApproveRequest, QueueChangeAnswer,
    QueueDropRequest, QueueFields, QueueProposeRequest, QueueReadyRequest, QueueSetRequest,
    QueueTakeRequest,
};
use team_model::error::ItemReason;
use team_model::event::{ProposalSize, proposal_paths};
use team_model::ids::{ProposalId, TaskId};
use team_platform::Platform;

use crate::{queue_audit, queue_dependabot, queue_list, queue_review};

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Propose work for the queue, under an id no other proposal has",
        after_long_help = "Sends the queue_propose verb to teamd, which writes the body to the team home's proposals/ and logs proposal-proposed, and prints \"proposed <id>\".\nThe defaults are kind work, priority 2 and size M, and an empty --waits is none. A proposal stays Proposed until it is approved, and one nobody approved expires 30 days after it was proposed, at a heartbeat mark.\nRefuses an id another proposal has, a project projects.toml does not name, a summary of more than one line and a proposal that takes itself and an after condition that is none of the forms team queue check reads (T<n> merged, T<n> merged after <ts>, T<n> phase <k> merged, T<n> closed, a YYYY-MM-DD date, a proposal's id); whether the task or proposal it names exists is check's to say.\nExits 0 done, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Propose {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id, a slug")]
        id: ProposalId,
        #[arg(long, value_name = "NAME", help = "The project it is for")]
        project: String,
        #[arg(long, value_name = "TEXT", help = "One line saying what the work is")]
        summary: String,
        #[arg(long, value_name = "FILE", help = "The file of its body, in Markdown")]
        body: PathBuf,
        #[command(flatten)]
        fields: Fields,
    },
    #[command(
        about = "Change a proposed or approved proposal's fields or its body",
        after_long_help = "Sends the queue_amend verb to teamd, which logs proposal-amended with each field given, and a new body's hash, and prints \"amended <id>\".\nAn empty value, as --after=, clears an optional field; the project and the summary cannot be cleared.\nRefuses an opened, dropped or expired proposal, an after condition that propose would refuse, and an amend that leaves every field as it was, which logs nothing; but when it gives the text of a body file that is missing, it puts the file back, says so and exits 0, still logging nothing.\nExits 0 done, 1 refused, 2 a malformed command line, 75 when teamd does not answer.",
        group(
            ArgGroup::new("change")
                .required(true)
                .multiple(true)
                .args(["project", "summary", "body", "kind", "priority", "size", "path", "after", "waits", "from", "guarded", "alone", "takes"])
        )
    )]
    Amend {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id")]
        id: ProposalId,
        #[arg(long, value_name = "NAME", help = "The project it is for")]
        project: Option<String>,
        #[arg(long, value_name = "TEXT", help = "One line saying what the work is")]
        summary: Option<String>,
        #[arg(
            long,
            value_name = "FILE",
            help = "The file of its new body, in Markdown"
        )]
        body: Option<PathBuf>,
        #[command(flatten)]
        fields: Fields,
    },
    #[command(
        about = "Clear every wait of a proposal, so a task may open it",
        after_long_help = "Sends the queue_ready verb to teamd, which logs proposal-amended with the proposal's after and waits emptied, and prints \"<id> is ready: its waits are cleared\".\nLogs nothing and prints \"<id> is ready already: it waits on nothing\" for a proposal that is ready as it stands.\nRefuses a proposal that would still not be ready with no wait, naming what holds it: its approval, a problem of its own, a proposal that takes it, or the task that opened it; it then logs nothing and its waits stay as they were.\nExits 0 when the proposal is ready, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Ready {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id")]
        id: ProposalId,
    },
    #[command(
        about = "Approve a proposal, on a message of Daniel's or by the coordinator",
        after_long_help = "Sends the queue_approve verb to teamd and prints \"approved <id> on message <message id>\" or \"approved <id> by the coordinator\".\nWith --message, teamd reads Daniel's message back from #coordinator and verifies it as their approval of the proposal, sent after its body was last set, and logs proposal-approved by daniel with the message; it refuses the approval when the body changed in the meantime, since the word was given for another body.\nWith --by coordinator, it logs proposal-approved by coordinator, the reason its note.\nRefuses a fact or a rule, which team memory approve files.\nThen runs bin/lib/ledger-push when teamd's answer says push.\nExits 0 done, 1 refused, 2 a malformed command line, 75 when teamd or the door does not answer.",
        group(ArgGroup::new("word").required(true).args(["message", "by"]))
    )]
    Approve {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id")]
        id: ProposalId,
        #[arg(
            long,
            value_name = "MESSAGE",
            value_parser = crate::ask::discord_id,
            help = "The id of Daniel's message approving it"
        )]
        message: Option<String>,
        #[arg(
            long,
            value_name = "WHO",
            value_parser = ["coordinator"],
            requires = "reason",
            help = "Who approves it with no message: coordinator"
        )]
        by: Option<String>,
        #[arg(
            long,
            value_name = "TEXT",
            requires = "by",
            conflicts_with = "message",
            help = "Why the coordinator approves it"
        )]
        reason: Option<String>,
    },
    #[command(
        about = "Drop a proposal from the queue, unbuilt",
        after_long_help = "Sends the queue_drop verb to teamd, which logs proposal-dropped with the reason, and prints \"dropped <id>: <reason>\".\nRefuses a fact or a rule, which team memory drop drops, a dropped or expired proposal, and an opened one unless the task that opened it closed with no whole merge; propose that work again under a new id with team queue propose.\nExits 0 done, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Drop {
        #[arg(value_name = "ID", value_parser = proposal, help = "The proposal's id")]
        id: ProposalId,
        #[arg(long, value_name = "TEXT", help = "Why it is dropped")]
        reason: String,
    },
    #[command(
        about = "Take approved proposals for the task that builds them",
        after_long_help = "Sends the queue_take verb to teamd, which logs proposal-opened for T<n> for each proposal, and prints \"took <id> for T<n>\" for each; a proposal the task already opened changes nothing.\nWith --part, for a task that builds only part of each, it prints \"T<n> builds part of <id>\" for each, and adds T<n> once to the from of each proposed or approved one; an opened one, another task's included, only gets the line.\nIt judges every proposal first and logs nothing on any refusal, printing each: a task with no opened in the ledger or with a closed, a proposal not queued (never proposed, dropped or expired), one whose project is none of the task's (its opened's and worktree-added's), and, but with --part, one not approved, one another task opened or one another proposal takes.\nteam-open --queued runs it once the task is open.\nExits 0 done, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Take {
        #[arg(value_name = "TASK", value_parser = task, help = "The task, as T<n>")]
        task: TaskId,
        #[arg(value_name = "ID", value_parser = proposal, required = true, help = "Each proposal's id")]
        ids: Vec<ProposalId>,
        #[arg(
            long,
            help = "The task builds a part of each, which stays in the queue"
        )]
        part: bool,
    },
    #[command(
        about = "Set the fields of many proposals from a table",
        after_long_help = "Sends the queue_set verb to teamd: the table is tab-separated, its header's first column proposal and its others fields (kind, project, summary, priority, size, after, waits, from, guarded, alone, takes), each once; each line after it but a blank one names a proposal and sets each column's field to its cell, trimmed, an empty cell clearing it.\nIt judges the whole table first and logs nothing on any refusal, printing each as \"<line>: <reason>\": a header not as above, a row of more or fewer cells, a proposal not queued or on two rows, and a value amend refuses. Else it logs one proposal-amended for each row that changes something and prints \"set <n> proposals\".\nExits 0 done, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Set {
        #[arg(value_name = "TABLE", help = "The file of the table")]
        table: PathBuf,
    },
    #[command(
        about = "List the queue, ranked",
        after_long_help = "Reads teamd's queue answer and says whether the level has room for one more task, from team-capacity plan --json (the file --plan names when the caller holds one already) and team-capacity costs --json: it fits when the level is not none, the plan has a budget and is not over it, the plan's cpu_load is not full (the machine's cores are full; a plan with no cpu_load is not), the plan's week is not held (its usage at its reserve; a plan with no week is not), no task waits to resume or to launch but for one something holds, the budget less what is reserved is at least the builder's estimate, and no open task has an opened with no launch after it and no standing park on Daniel or outside the team.\nIts line, the first that holds: \"no room: the plan cannot be read: <why>\", \"no room: the level is none\", \"no room: no reading of the machine's load, so no budget\", \"no room: over budget\", \"no room: <cpu_load.says>\" (team-capacity's line naming the CPU: the load, the cores and the figure new work waits at), \"no room: <week.says>\" (team-capacity's line naming the week: its usage, the reserve and when it resets), \"no room: T<n> waits to resume\", \"no room: T<n> waits to launch\", \"no room: the costs cannot be read: <why>\", \"no room: the costs give no builder's estimate\", \"no room: <free> free at <level> (<share>%), a builder needs <need>\", \"no room: T<n>, opened at <HH:MM>, has no worker yet\", else \"room for one more task at <level> (<share>%): <free> of <budget> free, a builder needs <need>\".\nWhile it fits, it reads the worktree pools of the ready proposals' projects in rank order until one has a free tree (a git pool always has one; a treehouse pool when treehouse status --json reports a slot available or fewer slots than its max_trees), the line naming each full pool, \"; <project>'s pool is full (<n> of <max> trees, none free)\", and one that does not answer, \"; <project>'s pool cannot be read (treehouse status --json did not answer)\".\nThe queue's summary line is \"<n> ready\" or \"nothing ready\", then, while approved proposals wait, \"; <n> approved proposals wait: <n> on <root> since <day and time>, ...\", and, while proposals wait on nothing but Daniel's approval, \"; <n> proposals wait on Daniel's approval\". A root is what a wait ends at: a task, a step of the Rust core, a proposal, a date, Daniel or a wait's own words, a proposal that waits on several counting behind each. Its time, in Daniel's zone, is the earliest over the approved proposals behind it of the later of the proposal's approval and the line that first gave it a wait on its present target. A step has landed when docs/rust-core.md's steps table names the task that did it; a table that cannot be read leaves each step undone, with a warning in teamd's log.\nThe text is the room's line, the summary line, then tasks/queue.md's sections, each wait's age after it in parentheses.\n--json prints one line, {schema: \"team-queue/2\", room: {fits, says}, summary, roots: [{target, proposals, since}], ready, waiting, opened and unranked (each [item] as teamd's answer gives it), problems: [{proposal, problem}], findings}, findings being team-sweep's: queue-ready while the room fits and a proposal of a project with a free tree is ready, \"queue: <the room's line>: open <id> (<project>, priority <p>, <size>): <summary, cut to 80 characters>[; it runs alone: hold <project>'s other open tasks (T<a>, T<b>) first]; next: team-open --queued <id>\", and queue while there are problems, \"queue: <n> problems in the queue: <the first two>; next: fix each proposal team queue check names\", then the queue's check, each \"queue: <what is wrong>; next: <next>\": wait-broken:<target>, a wait the queue cannot see met, since its task closed with its plan not merged whole or its proposal was dropped or expired; blocker-unowned:<proposal>, one others wait on that could have started 48 hours ago and has no task; blocker-idle:<task>, an open one others wait on with no event for 72 hours, or for 7 days when it is stowed with approved proposals behind it, never one parked on Daniel; triage-unowned:<kind>, unapproved review-notes or redesign proposals while no architecture task is open; and approvals-waiting, the proposals that wait on nothing but the coordinator's approval, Daniel's being in the summary line alone; dependabot-due, only while a Dependabot check is due (team queue dependabot says when), that command's due line and \": run the dependabot skill\"; queue-audit-due, only while a queue audit is due (team queue audit says when), that command's due line and \": run the queue-audit skill\"; and queue-review-due, last and only while a queue review is due (team queue review says when), \"queue review due since <since> (the week's reset; last review <ts> or none): run the queue-review skill\" or, with no reading of the week's reset from team-quota status --json, \"queue review due since <since> (no quota reading: 7 days after the last review at <ts>): run the queue-review skill\".\nWarns on stderr of each proposal no task opened whose branch a worker deny rule matches.\nA plan or costs that cannot be read is no room, and a team-quota that fails, times out or prints no team-quota/1 object is no reading of the week's reset, never a failure. A task's plan, a body file or the view that cannot be read fails the whole answer, naming its path. An opened proposal leaves the queue once its task merges whole or closes, but one whose task built by merging closed with no whole merge stays, a problem until it is dropped; a fact or rule leaves once it is filed, and an after condition naming one is a problem.\nExits 0 listed, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    List {
        #[arg(long, help = "Print one JSON object")]
        json: bool,
        #[arg(
            long,
            value_name = "FILE",
            help = "The capacity plan to use, team-capacity plan --json's answer in a file"
        )]
        plan: Option<PathBuf>,
    },
    #[command(
        about = "Show the queue review: whether it is due, each wait sorted by a hint and the clocks, or log that it was done",
        after_long_help = "Reads teamd's queue answer, the week's reset from team-quota status --json (its seven_day window's resets_at, as list reads it) and the steps table of docs/rust-core.md in the code checkout, and prints the due line, each waiting proposal under a hint, the clocks that run out within 8 days and a count.\nThe due line is the first that holds: \"queue review due since <since> (the week's reset; last review <ts> or none)\", \"queue review due since <since> (no quota reading: 7 days after the last review at <ts>)\", \"queue review not due: last review <ts>, the next after the reset at <next>\", \"queue review not due: last review <ts>, the next from <ts + 7 days> (no quota reading)\", else \"queue review not due: no quota reading and no review yet\". A review is due when the last review is before the last reset at or before now, from a reading of any age, or there is none; with no reading, 7 days after the last review. A team-quota that fails, times out or prints no team-quota/1 object is no reading, never a failure. team queue list adds the due line to its findings as queue-review-due.\nEach waiting proposal gets the first hint that holds: stale (an after that can never be met, a named task unbuilt, or a named proposal dropped or expired), daniel (a named Daniel, or a proposed proposal of kind work or redesign, whose approval is Daniel's), ready (the proposal is approved, every after is met, its waits text names at least one task, proposal or step, each has ended, a task merged or closed, a proposal left, a step landed, and no date is ahead; a past date alone never makes ready), else team. Only waiting items are listed: a proposal whose after names a dropped or expired proposal is unranked, never reaches the review, and is left to team queue check.\nThe text is the due line, then the sections \"## Ready now\", \"## Waits on Daniel\", \"## Waits on the team\" and \"## Stale\", each only when it has items, in the queue's rank order, each item \"- <id> (<project>, <state>, priority <p>, <size>): <reasons, joined by \", \">; <facts>\". The facts are each named fact as \"<text> <state>\" (\"T517 merged\", \"2026-12-19 ahead\", \"step 5b not landed\", \"Daniel named\") and each never-met after as \"after <condition> can never be met\". When the waits text names a task still open or a date still ahead and the item still waits, the line ends \"; move to --after: <conditions>\", a task whose path builds by merging written as \"T<n> merged\" and any other task as \"T<n> closed\". Then \"## Clocks\", each clock within 8 days of now, soonest first: \"- <id>: <n> pending findings, the first expires <ts>\" or \"- <id>: proposed, expires <ts> unless approved\". The last line is \"<r> ready now, <d> on Daniel, <t> on the team, <s> stale; <c> clocks within 8 days\".\nA step is landed when its Done by cell names a task, not landed when it does not, and unknown when the table has no row for it; a bare step with lettered rows is landed when every lettered row is. When the table cannot be read, every step is unknown and stderr says \"team queue review: steps table not read: <why>\".\n--json prints one line, {schema: \"team-queue-review/1\", due: {due, since, basis, reset, next, last: {ts, handoff} or null, says}, items: [{proposal, kind, state, project, priority, size, hint, reasons, after, waits, named, expires, findings}], clocks: [{proposal, kind: \"findings\" or \"proposal\", at, pending}], counts: {ready, daniel, team, stale, clocks}}, basis being reset, weekly or null, hint ready, daniel, team or stale, and pending only on a findings clock.\nWith --done, it logs queue-reviewed on the team task through teamd's append verb (writer team), with --handoff's id when given, runs bin/lib/ledger-push, and prints \"queue review logged at <ts>\", then \", hand-off H<n>\" when given. --done takes no --json.\nExits 0 whatever it finds, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Review {
        #[arg(long, conflicts_with = "done", help = "Print one JSON object")]
        json: bool,
        #[arg(long, help = "Log that a queue review was done")]
        done: bool,
        #[arg(
            long,
            value_name = "ID",
            value_parser = handoff,
            requires = "done",
            help = "The hand-off the review left, H<n>"
        )]
        handoff: Option<String>,
    },
    #[command(
        about = "Say whether a queue audit, a task of the path queue-audit, is due, list the items it reads, or check the rows it wrote",
        after_long_help = "Reads teamd's queue answer and the week's reset from team-quota status --json, as team queue review does, and prints one line, the first that holds: \"queue audit open: T<n>, opened <ts>\", while an audit is open and does not wait on Daniel; \"queue audit due since <since> (the week's reset; last audit T<m> opened <ts>)\", \"last audit none\" when there is none; \"queue audit due since <since> (no quota reading: 7 days after T<m> opened at <ts>)\"; \"queue audit not due: last audit T<m> opened <ts>, the next after the reset at <next>\", or \"the next from <next> (no quota reading)\"; \"queue audit not due: no quota reading and no audit yet\".\nAn audit is due when the last one was opened before the last weekly reset at or before now, or there is none; with no reading, 7 days after the last one was opened. The last audit is the newest that is open or whose planner reported done: one closed before that does not count, and one that waits on Daniel's answer holds no other back, the rule reading its opening. team queue list adds the due line to its findings as queue-audit-due.\nWith --list, it prints every item of the queue whatever its readiness: four comment lines, \"# queue audit list <ts>\", \"# earlier audit T<m>, opened <ts>\" or \"# earlier audit none\", \"# items <n>, shards <k>\" and \"# columns\" with the columns' names, then a tab-separated row for each item: item, shard, project, readiness, state, kind, priority, size, opened (its task), takes (the items it carries, joined with \",\"), moved (the last ledger line on it or on its task), waits (its reasons, joined with \"; \"), body (its file in the team home), before (its verdict in the earlier audit) and summary, \"-\" for one with no value; a tab or a line break inside a value is a space. The order is project, waits, id. A new shard starts before the row that would pass 25 rows or 80000 bytes of bodies; a larger body is a shard by itself, and one that cannot be read counts as no bytes.\nThe earlier audit is the newest whose planner reported done, but never the last one opened while that one is open and does not wait on Daniel's answer, since the list is then its own. Its queue-audit/rows.tsv is read from tasks/T<m>/scratch in the team home once it is closed, else from its worktree's task directory; when that cannot be read or breaks the rows' form, the second line ends \", its rows not read: <why>\" and every before is \"-\".\nWith --check <ROWS> --against <LIST>, it checks an audit's rows against the list they were written from, and reads those two files alone, with no teamd. ROWS holds one tab-separated row for each item of the list: item, verdict, who, evidence, action; blank lines and lines starting with \"#\" are skipped. The verdicts:\n  OK       still wanted, its facts hold, its wait is right\n  FIX      still wanted, and its text, wait, priority or size is wrong\n  MET      what it waits for has happened\n  DONE     the work is already built, so the item goes\n  MOOT     not built, and no longer needed\n  STALLED  its task is open and nothing moves it\n  DUP      another item holds the same work, and this is the one to go\n  NEVER    what it waits for can never happen as written\n  UNREAD   not read, and the evidence says why\nwho is \"-\" for OK and UNREAD, daniel for DONE and MOOT, and coordinator or daniel for the others, a DUP whose action is a drop being daniel's; action is \"-\" for OK and UNREAD and says what to do for the others.\nThe evidence of every verdict but UNREAD names something a reader can check: a task T<n>, a hand-off H<n>, PR <n>, a commit of 7 to 40 hex digits (digits alone only after the word commit), a file and its line (<path>:<line>), a URL, a UTC time or another item of the list. It judges the reference's form, never that it is true.\nA DUP names the item it repeats first, and a coordinator's must be one team queue amend can fold: both of one state, neither opened by a task, the other's carrier too, and the one to go taking no others and taken by none itself. An opened item's action never names team queue amend, and two items are not each a DUP of the other.\nIt prints each problem, \"line <n>: <problem>\", then \"<item>: on the list, with no row\", and exits 1. With none it prints the count of each verdict, \"<f> faults: <w> new since T<m>, <l> left over\" (or \"<f> faults, with no earlier audit to compare with\"), \"<c> for the coordinator, <d> for Daniel\" and \"not read: <item>: <why>\" for each UNREAD. A fault is left over when the earlier audit gave its item the same verdict and the item has not moved since that audit was opened; it counts items, so one left untouched that gains a second fault of the same verdict stays left over.\nIt writes nothing.\nExits 0 done, 1 refused or --check found a problem, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Audit {
        #[arg(
            long,
            conflicts_with_all = ["check", "against"],
            help = "Print every item of the queue in shards, each with its earlier verdict"
        )]
        list: bool,
        #[arg(
            long,
            value_name = "ROWS",
            requires = "against",
            help = "Check the file of an audit's rows"
        )]
        check: Option<PathBuf>,
        #[arg(
            long,
            value_name = "LIST",
            requires = "check",
            help = "The file of the list the rows were written from"
        )]
        against: Option<PathBuf>,
    },
    #[command(
        about = "Say whether the weekly check of the open Dependabot PRs is due, or log that it was done",
        after_long_help = "Reads teamd's queue answer and the week's reset from team-quota status --json, as team queue review does, and prints one line, the first that holds: \"dependabot check due since <since> (the week's reset; last check <ts> or none)\"; \"dependabot check due since <since> (no quota reading: 7 days after the last check at <ts>)\"; \"dependabot check not due: last check <ts>, the next after the reset at <next>\"; \"dependabot check not due: last check <ts>, the next from <ts + 7 days> (no quota reading)\"; else \"dependabot check not due: no quota reading and no check yet\".\nA check is due when the last one was logged before the last weekly reset at or before now, from a reading of any age, or there is none; with no reading, 7 days after the last one. A team-quota that fails, times out or prints no team-quota/1 object is no reading, never a failure. team queue list adds the due line to its findings as dependabot-due.\nIt reads no pull request: the coordinator's dependabot skill does the check and then logs it.\nWith --done, it logs dependabot-checked on the team task through teamd's append verb (writer team), runs bin/lib/ledger-push, and prints \"dependabot check logged at <ts>\".\nExits 0 whatever it finds, 1 refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Dependabot {
        #[arg(long, help = "Log that the check was done")]
        done: bool,
    },
    #[command(
        about = "Name each proposal's problems",
        after_long_help = "Reads teamd's queue answer and prints each problem as \"<id>: <problem>\", or alone for one of no proposal (the registry's, or a body file changed by hand). A task's plan, a body file or the view that cannot be read fails the whole answer, naming its path. An opened proposal leaves the queue once its task merges whole or closes, but one whose task built by merging closed with no whole merge stays, a problem until it is dropped; a fact or rule leaves once it is filed, and an after condition naming one is a problem.\nExits 0 with none, 1 when it prints any or refused, 2 a malformed command line, 75 when teamd does not answer."
    )]
    Check,
    #[command(
        about = "Open the proposals the open tasks' plans cite",
        after_long_help = "Sends the queue_tidy verb to teamd, which logs proposal-opened for each approved proposal that is ready, not opened and cited by exactly one open task's plan on a \"From the queue:\" line, as team-open --queued writes it, and prints \"linked <id> to T<n>: its plan cites it\" for each; the heartbeat runs it every 5 minutes.\nExits 0 done, 1 refused, 75 when teamd does not answer."
    )]
    Tidy,
    #[command(
        about = "Import the queue files of tasks/queued/ as proposals, once",
        after_long_help = "Sends the queue_import verb to teamd, which reads each file of tasks/queued/ but index.md, writes its body to proposals/ and logs, under the key import/<file>, so a rerun logs nothing twice: proposal-proposed with its front matter's fields; proposal-approved by import, but for a review-notes file whose waits line names the triage; proposal-opened for one with opened: T<n>; and finding-recorded for each \"- Note <n>\" line under a \"Review: <ts>\" line of a review-notes file, with finding-triaged, fate patch, for each note of one it approves.\nThen it removes each imported file, and index.md once every file is imported; a file it cannot import (no front matter, a key it does not read, a required key missing or malformed) stays, named, and it exits 1.\nThe code checkout's follow, which team-merge, team-open and team-resume share, runs it while tasks/queued/ holds a .md file.\nThen runs bin/lib/ledger-push when teamd's answer says push.\nExits 0 done, 1 refused or a file not imported, 75 when teamd does not answer."
    )]
    Import,
}

#[derive(Debug, Args)]
pub struct Fields {
    #[arg(
        long,
        value_name = "KIND",
        value_parser = ["work", "review-notes", "redesign", "fact", "rule"],
        help = "Its kind: work (the default), review-notes, redesign, fact or rule"
    )]
    pub kind: Option<String>,
    #[arg(
        long,
        value_name = "N",
        value_parser = clap::value_parser!(u8).range(1..=4),
        help = "Its priority, from 1, the first, to 4"
    )]
    pub priority: Option<u8>,
    #[arg(
        long,
        value_name = "SIZE",
        value_parser = size,
        help = "Its size: S, one small PR, M, a ticketed task, or L, several phases"
    )]
    pub size: Option<ProposalSize>,
    #[arg(
        long,
        value_name = "PATH",
        value_parser = path,
        help = "The path its task opens on, feature, bug, small or research, when the size's is not the one: team-open --queued opens a research item only on its path; an empty value, as --path=, clears it"
    )]
    pub path: Option<String>,
    #[arg(
        long,
        value_name = "CONDITIONS",
        help = "What must hold first, joined by commas"
    )]
    pub after: Option<String>,
    #[arg(
        long,
        value_name = "TEXT",
        help = "What it waits for outside the ledger and the calendar"
    )]
    pub waits: Option<String>,
    #[arg(
        long,
        value_name = "TASKS",
        help = "The tasks it came from, joined by commas"
    )]
    pub from: Option<String>,
    #[arg(long, value_name = "TEXT", help = "The guarded areas it touches")]
    pub guarded: Option<String>,
    #[arg(
        long,
        value_name = "YES|NO",
        value_parser = ["yes", "no"],
        help = "yes for work that runs with the project's other tasks held"
    )]
    pub alone: Option<String>,
    #[arg(
        long,
        value_name = "IDS",
        help = "Other proposals it carries, joined by commas, which leave with it"
    )]
    pub takes: Option<String>,
}

pub fn proposal(word: &str) -> Result<ProposalId, String> {
    ProposalId::new(word).map_err(|error| error.to_string())
}

pub fn task(word: &str) -> Result<TaskId, String> {
    TaskId::new(word)
        .ok()
        .filter(|task| !task.is_team())
        .ok_or_else(|| format!("{word} is not a task, which is T<n>"))
}

fn handoff(word: &str) -> Result<String, String> {
    match word.strip_prefix('H') {
        Some(digits) if !digits.is_empty() && digits.bytes().all(|byte| byte.is_ascii_digit()) => {
            Ok(word.to_owned())
        }
        _ => Err("--handoff takes a hand-off's id, H<n>".to_owned()),
    }
}

fn size(word: &str) -> Result<ProposalSize, String> {
    ProposalSize::from_name(word).ok_or_else(|| {
        format!(
            "{word} is not a size, which is {}",
            ProposalSize::CHOICES.join(", ")
        )
    })
}

fn path(word: &str) -> Result<String, String> {
    (word.is_empty() || proposal_paths().contains(&word))
        .then(|| word.to_owned())
        .ok_or_else(|| {
            format!(
                "{word} is not a path, which is {}",
                proposal_paths().join(", ")
            )
        })
}

fn parts(text: Option<String>) -> Option<Vec<String>> {
    text.map(|text| {
        text.split(',')
            .map(str::trim)
            .filter(|part| !part.is_empty())
            .map(str::to_owned)
            .collect()
    })
}

fn queue_fields(fields: Fields, project: Option<String>, summary: Option<String>) -> QueueFields {
    QueueFields {
        kind: fields.kind,
        project,
        summary,
        priority: fields.priority.map(u64::from),
        size: fields.size.map(|size| size.as_str().to_owned()),
        path: fields.path,
        after: parts(fields.after),
        waits: fields.waits,
        from: parts(fields.from),
        guarded: fields.guarded,
        alone: fields.alone.map(|alone| alone == "yes"),
        takes: parts(fields.takes),
    }
}

pub fn read_file(path: &Path) -> Result<String, ClientError> {
    std::fs::read(path)
        .map(|bytes| String::from_utf8_lossy(&bytes).into_owned())
        .map_err(|error| {
            ClientError::local(ItemReason::QueueRefused(format!(
                "cannot read {}: {error}",
                path.display()
            )))
        })
}

fn client(platform: &dyn Platform) -> Result<Client, ClientError> {
    Client::connect(&platform.runtime_dir(), &platform.team_home()?)
}

fn said(answer: &QueueChangeAnswer) -> (String, u8) {
    let text = answer
        .lines
        .iter()
        .chain(&answer.problems)
        .map(|line| format!("{line}\n"))
        .collect();
    (text, u8::from(!answer.problems.is_empty()))
}

fn bin() -> PathBuf {
    let lib = crate::ask::lib();
    lib.parent().map_or_else(|| lib.clone(), Path::to_path_buf)
}

fn logged(
    platform: &dyn Platform,
    kind: &str,
    handoff: Option<&str>,
    stderr: &mut dyn Write,
) -> Result<String, ClientError> {
    let ts = queue_review::now();
    let mut event = serde_json::Map::new();
    event.insert("ts".to_owned(), serde_json::json!(ts));
    event.insert("task".to_owned(), serde_json::json!("team"));
    event.insert("event".to_owned(), serde_json::json!(kind));
    if let Some(handoff) = handoff {
        event.insert("handoff".to_owned(), serde_json::json!(handoff));
    }
    let answer = client(platform)?.append(&AppendRequest {
        writer: "team".to_owned(),
        event: serde_json::Value::Object(event),
        wait_seconds: None,
        key: None,
    })?;
    let push = answer.push.then(|| PushDue {
        tasks: vec![answer.task.clone()],
        kinds: vec![answer.kind.clone()],
    });
    crate::ask::after("team queue", push.as_ref(), stderr);
    Ok(ts)
}

pub fn run(
    platform: &dyn Platform,
    command: Command,
    stderr: &mut dyn Write,
) -> Result<(String, u8), ClientError> {
    let answer = match command {
        Command::Propose {
            id,
            project,
            summary,
            body,
            fields,
        } => client(platform)?.queue_propose(&QueueProposeRequest {
            proposal: id.to_string(),
            fields: queue_fields(fields, Some(project), Some(summary)),
            body: read_file(&body)?,
        })?,
        Command::Amend {
            id,
            project,
            summary,
            body,
            fields,
        } => client(platform)?.queue_amend(&QueueAmendRequest {
            proposal: id.to_string(),
            fields: queue_fields(fields, project, summary),
            body: body.as_deref().map(read_file).transpose()?,
        })?,
        Command::Ready { id } => client(platform)?.queue_ready(&QueueReadyRequest {
            proposal: id.to_string(),
        })?,
        Command::Approve {
            id,
            message,
            by: _,
            reason,
        } => client(platform)?.queue_approve(&QueueApproveRequest {
            proposal: id.to_string(),
            message,
            reason,
        })?,
        Command::Drop { id, reason } => client(platform)?.queue_drop(&QueueDropRequest {
            proposal: id.to_string(),
            reason,
        })?,
        Command::Take { task, ids, part } => client(platform)?.queue_take(&QueueTakeRequest {
            task: task.to_string(),
            proposals: ids.iter().map(ToString::to_string).collect(),
            part,
        })?,
        Command::Set { table } => client(platform)?.queue_set(&QueueSetRequest {
            table: read_file(&table)?,
        })?,
        Command::Tidy => client(platform)?.queue_tidy()?,
        Command::Import => client(platform)?.queue_import()?,
        Command::List { json, plan } => {
            let answer = client(platform)?.queue()?;
            let bin = bin();
            let capacity = queue_list::capacity(platform, &bin, plan.as_deref())?;
            let today = jiff::Timestamp::now().to_string();
            let room = queue_list::room(&capacity, &answer.tasks, today.get(..10).unwrap_or(""));
            let pools = if room.fits {
                queue_list::pools(platform, &queue_list::pool_order(&answer))?
            } else {
                Vec::new()
            };
            for warning in queue_list::warnings(platform, &crate::ask::lib(), &answer)? {
                let _ignored = writeln!(stderr, "{warning}");
            }
            let mut listed =
                queue_list::listed(&answer, room, &pools, &crate::zone::shown(platform));
            let reading = queue_review::reading(platform, &bin);
            let now = jiff::Timestamp::now();
            let audit = queue_audit::audit(reading, &answer.audits, now);
            let due = queue_review::due(reading, answer.reviewed.as_ref(), now);
            let check = queue_dependabot::check(reading, answer.dependabot_checked.as_deref(), now);
            listed.findings.extend(queue_dependabot::finding(&check));
            listed.findings.extend(queue_audit::finding(&audit));
            listed.findings.extend(queue_review::finding(&due));
            let text = if json {
                queue_list::json(&listed)?
            } else {
                queue_list::text(&listed, &answer)
            };
            return Ok((text, 0));
        }
        Command::Audit {
            list: _,
            check: Some(rows),
            against: Some(against),
        } => return queue_audit::check(&rows, &against),
        Command::Audit {
            list,
            check: _,
            against: _,
        } => {
            let answer = client(platform)?.queue()?;
            if list {
                let text = queue_audit::list(platform, &answer, jiff::Timestamp::now())?;
                return Ok((text, 0));
            }
            let said = queue_audit::audit(
                queue_review::reading(platform, &bin()),
                &answer.audits,
                jiff::Timestamp::now(),
            );
            return Ok((format!("{}\n", said.line), 0));
        }
        Command::Review {
            json,
            done: false,
            handoff: _,
        } => {
            let answer = client(platform)?.queue()?;
            let now = jiff::Timestamp::now();
            let due = queue_review::due(
                queue_review::reading(platform, &bin()),
                answer.reviewed.as_ref(),
                now,
            );
            let rows = queue_review::steps(&team_api::paths::code_dir(), stderr);
            let review = queue_review::review(&answer, due, &rows, now);
            let text = if json {
                queue_list::json(&review)?
            } else {
                queue_review::text(&review)
            };
            return Ok((text, 0));
        }
        Command::Review {
            done: true,
            handoff,
            json: _,
        } => {
            let ts = logged(platform, "queue-reviewed", handoff.as_deref(), stderr)?;
            let hand = handoff.map_or_else(String::new, |id| format!(", hand-off {id}"));
            return Ok((format!("queue review logged at {ts}{hand}\n"), 0));
        }
        Command::Dependabot { done: false } => {
            let answer = client(platform)?.queue()?;
            let said = queue_dependabot::check(
                queue_review::reading(platform, &bin()),
                answer.dependabot_checked.as_deref(),
                jiff::Timestamp::now(),
            );
            return Ok((format!("{}\n", said.line), 0));
        }
        Command::Dependabot { done: true } => {
            let ts = logged(platform, "dependabot-checked", None, stderr)?;
            return Ok((format!("dependabot check logged at {ts}\n"), 0));
        }
        Command::Check => {
            let answer = client(platform)?.queue()?;
            return Ok((
                queue_list::check_text(&answer),
                u8::from(!answer.problems.is_empty()),
            ));
        }
    };
    crate::ask::after("team queue", answer.push.as_ref(), stderr);
    Ok(said(&answer))
}
