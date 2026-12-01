#!/usr/bin/env python3
"""command-guard's rule table: whether a worker's Bash call runs a guarded thing.

Usage: python3 -I command_rules.py   (the hook's input JSON on stdin)

bin/hooks/command-guard runs this file once per Bash call it does not pass at once, and refuses
the call when it prints a line. It reads tool_input.command from the hook's input, takes its code
text in parts as command_text.code_parts gives them (the command with each heredoc's body left
out unless a shell may read it, then each string a shell, eval, env -S and find -exec run, and
what is piped into a shell, a part of its own, so a quote one leaves open hides no other, then the
parts of each script the command writes to a file and runs, by a heredoc, a here-string, echo or
printf, as its header says), each heredoc a part still opens blanked (blank_heredocs) so that
every line of it is code, and walks each simple
command each part runs, then each one the command's own text runs (its heredocs'
bodies left out as Bash reads them, so a substitution a body leaves open in the code text hides
no line after it), as command_text.commands yields them: past the wrappers env, nohup, command,
builtin, exec, time, nice, ionice, stdbuf, timeout, setsid, sudo, doas, xargs, parallel, watch
and flock with its file, their options and env's assignments, into the substitutions in
arithmetic, and into the strings a shell's -c, eval, trap's action, su's and script's -c, env -S,
flock -c, watch and parallel, and find -exec run, a shell's script file and what source or .
reads among them, by its name.
For each row of the table in order, and each command in the walk's order, the first command a
row refuses ends the walk: it prints one JSON line, {"rule": <id>, "reason": <text>, "allowed":
<text or null>, "where": <text or null>}, the reason being the text command-guard puts after
"Blocked by command-guard: ",
and the allowed way the row's, or one a delete row's refusal names of its own (a relative path
read from a cd's directory) or team-home-git's for a command it cannot read plainly, null for every row but force-push, team-home-git, env-unread, docker-run and the kill and delete rows; where, for a call of
more than one line, "It stands on line <n> of the call: <the line>", the first line whose own walk
runs the refused command, else the first holding each of its words (one outside a heredoc's body
first), and, after a heredoc's closing line, "; the heredoc opened on line <n> (<its operator and
marker>) ended at line <n>, so Bash runs the lines after it as commands", with ", and line <n> is
<marker> again: that heredoc may have ended earlier than you meant" when a later line is its
closing line again, ending in a full stop; null for a call of one line, or when no line of it
holds the refused command. It prints nothing when no row refuses, and exits 0
either way. Any error of its own exits 1 with one line on stderr, "command_rules.py: <ErrorType>:
<message>", or "<row id>: <ErrorType>: <message>" when a row raised, so the hook refuses: a guard
that cannot decide refuses. A RecursionError's message names Python's recursion limit, which its
own does not: "RecursionError: a reading nested deeper than Python's recursion limit of <n> frames".

A command's name is its first word's basename, its quotes removed, so a path or a quoted name is
the name; and as a reading of where a command starts took it, a word past a wrapper's options
(and flock's file) that the walk took as an option's value may be the name too, the words after
it its arguments; a word holding a blank never is.
The rows, in order:
  ops-launch: team-worker or team-load-check with ops among its words before team-worker's --, or
    a word ending in =ops (--role=ops). Reason: an ops session is the coordinator's to launch, on
    Daniel's request.
  capture-script: the frontend toolkit's capture script, a command named ui-capture, or run by
    node, deno (run), bun (run), npx, source or . past their options. Reason: it is Daniel's own
    sessions'.
  role-assigned: an assignment of AGENT_TEAM_ROLE or AGENT_TEAM_TASK (+= too), or of an element
    of either (AGENT_TEAM_ROLE[0]=x), alone, before a command or through env; either, or an
    element, named by export, declare, typeset, local, readonly, let, read, mapfile or readarray;
    or by printf -v. Reason: a worker's role and task are its settings' (bin/lib/team.sh's
    worker_refusal reads them).
  role-unset: either, or an element of either, named by unset, or either by env's -u (alone or
    ending a short cluster, its value joined or next) or --unset. The same reason.
  login-assigned: an assignment of GH_CONFIG_DIR, GH_TOKEN or GITHUB_TOKEN (LOGIN_VARIABLES,
    bin/lib/github-login.sh's), in every form role-assigned reads, by the same reader. Reason: a
    session's GitHub login is its settings' (bin/lib/github-login.sh's worker_login_env), whether
    or not bin/lib/worker-login names one.
  login-unset: any of them, or an element, in every form role-unset reads, by the same reader.
    The same reason.
  environment-emptied: a command named team-<anything>, claude-coordinator, claude-assistant or
    claude-assistant-read behind env -i (alone or among env's short options), env
    --ignore-environment (or a prefix GNU takes), env - or exec -c, past any wrappers between or
    in a string a shell runs there: it would run with no AGENT_TEAM_ROLE, so its own role check
    would not see the worker.
  lease-steal: team-lease or team-resume with --steal among its words before its --. Reason: a
    lease steal is Daniel's word, through the coordinator.
  coordinator-commands: team-ask, team-answer, team-inbox or team-run-approved with any words or
    none, or team-thread with a task id (T and digits) or archive as its first word (team-thread
    wait T<n> passes, which each role's settings allow or deny); for the assistant alone
    (AGENT_TEAM_ROLE assistant), the coordinator's read forms pass: any of the four with a first
    word --help or -h, which the library answers before the script does anything, and team-inbox
    --item <n> with no other word, which reads waiting.json alone.
  assistant-acts, for the assistant alone (AGENT_TEAM_ROLE assistant): the coordinator's acts, which
    its deny rules held by any call naming the script until this row (but team-quota usage, the
    heartbeat's usage reading, which no deny rule held): team-checkpoint, team-handoff,
    team-load-check, team-ops-end, team-records-rewrite, team-resume, team-review-comment, team-stow
    and claude-coordinator with any words; team-capacity install or place, team-config apply or
    capture, team-heavy run, team-lease take, renew or release, team-quota usage, team-secrets
    restore or save, team-stack down, seed, stop or up and team-timers disable, enable or run, any
    of those among the words before a --; either kind passing with a first word --help or -h, which
    the library answers before the script does anything. Reason: the coordinator's acts, which an
    assistant session never runs (<the act and its subcommand>); its --help and a read of its file
    pass. Each act but team-heavy run also refuses the assistant itself (assistant_refusal in
    bin/lib/team.sh), where the walk cannot read a call.
  assistant-github-write, for the assistant alone: a GitHub write by gh or gh-axi, which its deny
    rules held by any gh api call with a field and any release, secret or variable call until this
    row, and the other groups' writes, many of which (gh gist create, gh workflow run) no deny
    rule held, the pr, issue and repo writes its settings still deny among them. gh api (after
    gh's own options, as cobra finds its command) with a last -X or --method (joined too, any
    case) other than GET or HEAD, with --input, or with a field (-f, -F, --field, --raw-field,
    joined too) and no method, its endpoint being its first word that is no option and no option's
    value; but for the endpoint graphql, whose fields pass, whatever the method, only as a query:
    a query field (and every one) whose value begins with no @, holds no $ or backtick (a GraphQL
    variable reads as the shell's expansion, the walk having dropped the quotes) and has no
    mutation or subscription as a whole name. Any other gh or gh-axi call whose group (the first
    word that is no option and no option's value, a long option without = and a two-character
    short one taking the next word, but --help and -h) and subcommand are not among the reads
    GITHUB_READS lists for each: a group it lists no read of (a user alias, an extension, gh co,
    copilot, preview, gh-axi setup and update but its --check), a subcommand outside its group's
    reads, a subcommand's own outside its reads (repo deploy-key, repo autolink, gh-axi issue
    subissue), gh auth status with -t or --show-token, which prints the token, gh config get of a
    key gh config list does not name (GH_CONFIG_KEYS; a host's oauth_token is its token), and gh
    repo clone or gh gist clone with words after --, which it passes to git clone. gh alone, a
    group GITHUB_READS lists with no subcommand, and the groups that read with any words (search,
    browse, status, licenses, completion, help, version) pass. Reason: a GitHub write, which an
    assistant session never makes (<the method, the body, the field, the mutation, the query it
    cannot read, or the group and subcommand>).
  topic-github-write, for a topic session alone: the same reading of every gh or gh-axi call, but
    with a topic's reads (TOPIC_GITHUB_READS) in place of the assistant's: gh pr view, list and
    diff, gh issue view and list, gh run view and list, gh repo view, gh search and gh auth status,
    and gh-axi's same, so its clones, downloads, gh pr checks, gh browse and gh status are refused
    too, by any path or wrapper its settings' gh deny rules never matched. Reason: a GitHub write,
    which a topic session never makes (<what it read, as the assistant's row says it>).
  upload: a curl or wget sending a file or body to a literal host outside the team's own,
    directly or through a proxy, as bin/lib/outbound.py decides each command (its header says
    which flags and hosts); a host held in a variable is not seen.
  force-push, for a session with a role (a worker or the assistant; a gate agent has none, and
    never had the deny rules this row took over): git, past its own options, running push with a
    long option that names --force, --force-with-lease or --force-if-includes by a prefix of three
    letters or more, f among a short cluster's flags before -o's value (-f, -uf), or a refspec
    starting with + (after a -- too). Reason: it rewrites what others pushed. Its allowed way:
    push without forcing, or start a fresh local branch from the moved remote one.
  team-home-git, for every session but the assistant (a planner, builder, reviewer, ops or topic
    session, and a gate agent, which has no role; the assistant, whose role has it write and commit
    its own files in the team home, passes), while a team home is named (TEAM_HOME from the hook's
    environment and the first line of ~/.config/agent-team/home, relative to HOME unless absolute,
    as bin/lib/team.sh reads that file, both, each that names a directory, resolved): git, past its
    own options, running push, commit, fetch, merge, pull, update-ref or reset in or at the team
    home: its directory (in a plain sequence, the cwd and each cd or pushd before it in order, as
    the delete rows read it; else the cwd and any cd or pushd target anywhere in the call; then the
    last -C or --chdir of a plain env right before git, -CDIR and --chdir=DIR too; then each of
    git's own -C in turn), its --git-dir or --work-tree, or a GIT_DIR or GIT_WORK_TREE assigned
    before it (env's too), at or under the team home; or git push whose repository (its first
    operand, or without one its --repo, as git takes them, its variables read) is a path, a file://
    URL's too, at or under it. Closed by default, by Daniel's decision, the row reads only plain
    shapes and refuses any such git command in a call with one it cannot read plainly: a git push
    with an option outside its plain list (an abbreviation, --receive-pack or --exec, a cluster
    holding -o) or a repository the guard cannot read or reads as empty or as an option; an env
    whose words before git are not -i, -u, -C, their long names with a value and assignments (a
    cluster, an abbreviation, -S, a --, a variable or substitution the shell may drop or turn into
    an option; an assignment whose name before its first = holds a $, a backtick or a quote; a word
    holding an =, an assignment to env whatever its name, is never git, a value ending in /git among
    them) that runs git, a shell or a wrapper, or find, eval, su or script (GIT_RUNNERS; no curl or
    wget); a command right behind an env whose first word holds $ or a backtick, before a git after
    it that names one of those commands; an env with a directory that runs a shell, its string, the
    script it reads, a wrapper, find, eval, su or script, rather than git itself; or one before git
    whose directory the guard cannot read; what runs behind an env that empties the environment is
    left to login-emptied, which refuses it, and any env -S, an assignment whose name holds a dot, a
    $ or a backtick, and a bare variable or substitution where env reads its command or an option's
    value are env-unread's, which refuses them git or not. An absolute path is judged after a -C the
    guard cannot read. Reason: the team home's records change only through the team's own scripts,
    which run git there in their own processes, never in a Bash call's text, and the assistant's own
    commits. Its allowed way, chosen for the command it refuses, the first in the walk's order: for
    a command it cannot read plainly, write the git command plainly in a call of its own
    (HOME_GIT_WAY); for one it reads in or into the team home, none. A path the guard cannot read in
    git's -C, --git-dir, --work-tree or a cd (a substitution, a variable the call leaves unread, a
    relative path after a -C it cannot read) is not judged, nor git's alias of one of those
    commands, a remote named for the team home's path, a GIT_DIR exported by an earlier command, or
    another command that changes its refs.
  cd-secrets, for a session with a role: cd or pushd whose first operand, as written, holds
    .config/agent-team, or for a worker .claude/channels, or for the assistant whose last
    component is discord or discord-assistant. Reason: they hold the team's keys and the Discord
    bot's files. Each read command by command, never across a call's other commands, as the deny
    rules they replace in settings/worker.json and assistant.settings.json did (the coordinator,
    which runs no command-guard, keeps its own).
  docker-run, for a planner, builder, reviewer or topic session alone (a gate agent, the assistant
    and an ops session pass): docker, past its global options (-H, --host, -c, --context, --config,
    -l, --log-level and the --tls options with a value, joined or next; -D, --debug, --tls and
    --tlsverify alone), running run or create, or container run or container create, but with
    --help as the first word after it. Reason: a container started by hand outlives the session
    with its volumes, and the reaper never removes it. Its allowed way, but for a topic session,
    whose settings deny team-stack up too, so its refusal names none: start the worktree's stack
    with team-stack up, or run the project's own script for a one-off server.
  The kill rows, bin/lib/kill_rules.py's (its header holds their wording): a kill by name or
    pattern, tmux's kill-*, a kill of PIDs read from input, of a PID the guard cannot read before
    it runs, of a process group, every process or PID 0 or 1, and of a literal PID not proven the
    session's to stop (gone, or the user's, not the session's own and working inside a root, as
    the process table says at the time of the call), each naming its allowed way.
  The delete rows, bin/lib/delete_rules.py's (its header holds their wording and how a path is
    resolved): a recursive delete (rm -r, find -delete or find -exec rm) of a path outside the
    worktree and the job tmp, of either of them, the worktree's .scratch/task or a directory
    holding one, of a repository's .git, of a variable the command leaves empty, by a find with no
    start path, and of a path the guard cannot read before it runs, each naming its allowed way.
  env-unread, for every session but the assistant, after each row above, so a team home git
    command, a kill or a delete behind such an env speaks first: an env, git or not, whose words,
    read as env reads them (its -a, -C and -u and their long names taking the next word whatever it
    is named, a -- ending its options), hold a -S or --split-string by any spelling, an assignment
    whose name before its first = holds a dot, a $ or a backtick, or, where env takes its command
    or an option's value, a word holding a substitution ($( or a backtick) or starting with $ unless
    its text as written starts with a double quote wherever it stands (env "$HOME/bin/git" passes).
    Reason: the guard cannot read such an env plainly, since the shell may split, drop or turn
    such a word into an option and env splits its -S string by rules of its own (Daniel's
    decision). Its allowed way: write the command plainly (ENV_UNREAD_WAY), as git -C <dir> or
    cd <dir> && git.
  login-emptied, last so each row above speaks first: any other command behind an emptied
    environment, as environment-emptied reads one: it would run with no GH_CONFIG_DIR, so gh and
    git in it, directly or through any program or script, answer as the machine's own login.
    Reason: a session's GitHub login is its settings', as for the login rows.
Each row is given the call's context (Context): the command's text, the hook input's cwd, the
worktree, the job tmp, the roots, the kept paths, the role and the team home's paths, each read on a
row's first use of it; only the kill, delete and team-home-git rows read the process table or a file
from it (the team-home-git row ~/.config/agent-team/home, the team home's paths and each path it
judges, resolved, cd targets, -C, --git-dir, --work-tree and a push's repository among them, only
for a call by any session but the assistant that runs one of its git commands), so any other call
reads no process or file for it.
A row reads every command the walk yields, a shell's script file and a sourced one among them (a
file named team-worker that bash runs is team-worker), but for the upload and delete rows, which
read no file's name as curl or rm.
Contract: the kill and delete rows refuse the forms an agent writes when it means no harm, each
form tests/command-guard-kill.bats and tests/command-guard-delete.bats hold, plainly spelled, run
directly or through the walk's wrappers and strings (bash -c, eval, a heredoc or here-string a
shell reads, a pipe into a shell, xargs, sudo, env, nohup, a path to the program, a quoted name,
a script written and run in the same command). Each refusal names what it refused and the
allowed way. An ordinary command, one an agent writes for its work, is never refused for a
guarded name it only mentions; but a delete of a variable, a relative path or a glob may be
unread in a call that names a variable or shell option that changes what the path means, even in
prose (delete_rules.py's header lists them). When the guard cannot decide (its reader fails, or a
process or path it needs cannot be read), it refuses. They do not promise to see a spelling
chosen to hide a name or a path from the reader, nor what Not seen lists below: those are for a
kernel layer to hold where a machine has one, which this guard is not.
Not seen: a name built by a substitution or held in a variable; a function of one's own, a
script of one's own written by an earlier call or the Write tool (one this call writes and runs is
read), or a copy or link of a guarded one; a string another interpreter runs (python3 -c, node -e,
perl -e, a require of the capture script); a file a shell reads on stdin (cat x | bash); what
command_text.commands does not walk (its header lists it: ssh's remote command, nsenter, chroot,
unshare, systemd-run, tmux send-keys, git rebase's --exec); each under an emptied environment
too, so a team script one of those runs there goes unseen. Of a kill or a delete, not seen: one in
a script file written by an earlier call or the Write tool, a package script (npm run, make),
systemctl, launchctl, docker kill or docker rm, ssh's remote command, a single file's rm, git
clean (which the worker settings deny); of a delete, a link or a move the same command makes
before it (ln -s /tmp l && rm -rf l/x). Nor, of a kill or a delete, the four families of
spellings chosen to hide one: a name or option built at run time; a shell option or variable
that changes what a path means; a program's own decoding of what it runs; and an interpreter's
own delete or kill (python3 -c "os.kill(...)", perl -e 'unlink ...'). Some of those the rows
read still, but none is promised.
It is a speed bump, as a deny rule is, which the role's rule against reaching a refused thing
another way holds.
"""

import functools
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from typing import Callable

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from command_text import (  # noqa: E402
    ASSIGNMENT, METACHARACTERS, SHELLS, TOOLS, WRAPPERS, call_commands, command_name, commands, env_assignment,
    env_option, env_splits, from_wrappers, has_blank, heads,
    leads, quoted_words, read_command, short_cluster,
)
import delete_rules  # noqa: E402
import kill_rules  # noqa: E402
import outbound  # noqa: E402

ROLE_VARIABLES = ("AGENT_TEAM_ROLE", "AGENT_TEAM_TASK")
# The names that choose a session's GitHub login, bin/lib/github-login.sh's LOGIN_VARIABLES.
LOGIN_VARIABLES = ("GH_CONFIG_DIR", "GH_TOKEN", "GITHUB_TOKEN")
DECLARERS = frozenset("export declare typeset local readonly let read mapfile readarray".split())
# What runs a script by its path, with its options before it.
INTERPRETERS = frozenset(("node", "deno", "bun", "npx", "source", "."))
COORDINATOR = frozenset(("team-ask", "team-answer", "team-inbox", "team-run-approved"))
# The launchers, the team scripts whose names do not begin team-.
LAUNCHERS = frozenset(("claude-coordinator", "claude-assistant", "claude-assistant-read"))
TASK_ID = re.compile(r"T[0-9]+")
# env's -u, alone or ending a short cluster, with its value joined (-uAGENT_TEAM_ROLE) or next.
ENV_UNSET = re.compile(r"-[A-Za-z0-9]*u")
# The options that empty the environment of what a command runs, each with the form of it whose
# value is the next word: env's -i among its short options (one after it that takes a value
# with it), its --ignore-environment by a prefix, or a lone -; exec's -c among its short options.
EMPTIES = {
    "env": (
        re.compile(r"-[A-Za-z0-9]*i(?:[A-Za-z0-9]*[CuS].*|[A-Za-z0-9]*)|--ignore-e[a-z-]*|-"),
        re.compile(r"-[A-Za-z0-9]*i[A-Za-z0-9]*[CuS]"),
    ),
    "exec": (
        re.compile(r"-[A-Za-z0-9]*c(?:[A-Za-z0-9]*a.*|[A-Za-z0-9]*)"),
        re.compile(r"-[A-Za-z0-9]*c[A-Za-z0-9]*a"),
    ),
}


@dataclass(frozen=True)
class Row:
    """A rule: its id, its test over one Command and the call's context, which refuses by
    returning True (the row's reason), a reason of its own, or a reason and an allowed way of its
    own as a tuple, its reason and its allowed way (None: the refusal names none)."""

    id: str
    test: Callable
    reason: str | None
    allowed: str | None = None


# A session id's first 8 characters, which name a background session's job directory.
JOB_ID = re.compile(r"[A-Za-z0-9-]{8}")


class Context:
    """The call's context, each part read on a row's first use of it, so only a call with a kill
    or a recursive delete in it reads the process table or the file system: the command's text;
    cwd, the hook input's, resolved; the worktree, CLAUDE_PROJECT_DIR when it is a directory, else
    the git top level of cwd; the job tmp, $CLAUDE_JOB_DIR/tmp when it is a directory, else
    ~/.claude/jobs/<the session id's first 8 characters>/tmp when that is one; the roots, those of
    the two that exist, resolved; the kept paths, each root and the worktree's .scratch/task; and
    the role, AGENT_TEAM_ROLE, empty in a gate agent. The assistant's session is read the same
    way, so its worktree is its directory, the team home."""

    def __init__(self, call, environ=None):
        self.call = call
        self.environ = os.environ if environ is None else environ
        self.text = call["tool_input"]["command"]

    @functools.cached_property
    def cwd(self):
        cwd = self.call.get("cwd")
        return os.path.realpath(cwd) if isinstance(cwd, str) and cwd else None

    @functools.cached_property
    def worktree(self):
        project = self.environ.get("CLAUDE_PROJECT_DIR")
        if project and os.path.isdir(project):
            return os.path.realpath(project)
        if self.cwd is None:
            return None
        try:
            found = subprocess.run(
                ["git", "-C", self.cwd, "rev-parse", "--show-toplevel"],
                capture_output=True, text=True, timeout=5, check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            return None
        top = found.stdout.strip()
        return os.path.realpath(top) if found.returncode == 0 and top and os.path.isdir(top) else None

    @functools.cached_property
    def job_tmp(self):
        job = self.environ.get("CLAUDE_JOB_DIR")
        if job and os.path.isdir(os.path.join(job, "tmp")):
            return os.path.realpath(os.path.join(job, "tmp"))
        session = self.call.get("session_id")
        home = self.environ.get("HOME")
        if isinstance(session, str) and JOB_ID.match(session) and home:
            tmp = os.path.join(home, ".claude", "jobs", session[:8], "tmp")
            if os.path.isdir(tmp):
                return os.path.realpath(tmp)
        return None

    @functools.cached_property
    def roots(self):
        return tuple(root for root in (self.worktree, self.job_tmp) if root)

    @functools.cached_property
    def kept(self):
        task = (os.path.realpath(os.path.join(self.worktree, ".scratch", "task")),) if self.worktree else ()
        return self.roots + task

    @functools.cached_property
    def role(self):
        return self.environ.get("AGENT_TEAM_ROLE", "")

    @functools.cached_property
    def team_homes(self):
        """The team home's paths, resolved, each that names a directory: TEAM_HOME from the hook's
        environment, and the first line of ~/.config/agent-team/home, relative to HOME unless it is
        absolute, as bin/lib/team.sh reads that file; both, so a session's environment hides
        neither."""
        found = [self.environ.get("TEAM_HOME", "")]
        home = self.environ.get("HOME")
        if home:
            try:
                with open(os.path.join(home, ".config", "agent-team", "home"), encoding="utf-8") as named:
                    line = named.readline().rstrip("\n")
            except (OSError, UnicodeDecodeError):
                line = ""
            if line:
                found.append(os.path.join(home, line))
        return tuple(dict.fromkeys(os.path.realpath(path) for path in found if path and os.path.isdir(path)))


def _before_end(args):
    """A command's words up to its first --."""
    return args[: args.index("--")] if "--" in args else args


def _named(names, test=None):
    """A test refusing a command named one of names, whose words after the name pass test."""

    def named(command, context):
        for words in heads(command):
            if words and command_name(words[0]) in names and (test is None or test(list(words[1:]))):
                return True
        return False

    return named


def _ops(args):
    return any(word == "ops" or word.endswith("=ops") for word in _before_end(args))


def _capture(command, context):
    for words in heads(command):
        if not words:
            continue
        name = command_name(words[0])
        if name == "ui-capture":
            return True
        if name in INTERPRETERS:
            args = list(words[1:])
            if name in ("deno", "bun") and args[:1] == ["run"]:
                args = args[1:]
            reached = leads(args, wrappers=False)
            if any(command_name(args[k]) == "ui-capture" and not has_blank(args[k]) for k in reached):
                return True
    return False


def _names_word(variables, word, ends):
    """Whether word names one of variables, followed by nothing or by one of ends."""
    for variable in variables:
        if word.startswith(variable):
            rest = word[len(variable) :]
            if not rest or rest[0] in ends:
                return True
    return False


def _assigned(variables):
    """A test refusing an assignment of one of variables, or of an element of one, alone, before
    a command or through env, or one named by a declarer or printf -v."""

    def assigned(command, context):
        if any(_names_word(variables, word, "=+[") and ASSIGNMENT.match(word) for word in command.assignments):
            return True
        for words in heads(command):
            if not words:
                continue
            name, args = command_name(words[0]), list(words[1:])
            if name in DECLARERS and any(_names_word(variables, word, "=+[<) \t\n'\";&|") for word in args):
                return True
            if name == "printf":
                for k, word in enumerate(args):
                    if word == "-v" and k + 1 < len(args) and args[k + 1].startswith(variables):
                        return True
                    if word.startswith(tuple("-v" + variable for variable in variables)):
                        return True
        return False

    return assigned


def _env_unsets(variables, words):
    """Whether env's words unset one of variables: -u or --unset with it, joined or next."""
    for k, word in enumerate(words):
        following = words[k + 1] if k + 1 < len(words) else ""
        unset = ENV_UNSET.fullmatch(word) or word == "--unset"
        if unset and following.startswith(variables):
            return True
        joined = ENV_UNSET.match(word)
        if joined and word[joined.end() :].startswith(variables):
            return True
        if word.startswith("--unset=") and word[len("--unset=") :].startswith(variables):
            return True
    return False


def _unset(variables):
    """A test refusing one of variables, or an element of one, named by unset, or one by env's -u
    or --unset."""

    def unset(command, context):
        for words in heads(command):
            if not words:
                continue
            name, args = command_name(words[0]), list(words[1:])
            if name == "unset" and any(_names_word(variables, word, "[") for word in args):
                return True
            if name == "env" and _env_unsets(variables, args):
                return True
        return any(
            command_name(words[0]) == "env" and _env_unsets(variables, list(words[1:]))
            for words in from_wrappers(command)
        )

    return unset


def _team_script(word):
    """Whether a word names a team script: team-<anything> or a launcher, by any path."""
    name = command_name(word)
    if has_blank(word) or word.startswith("-"):
        return False
    return name in LAUNCHERS or (name.startswith("team-") and len(name) > len("team-"))


def _empties(wrapper):
    """Whether a wrapper's words empty the environment of what it runs: env -i, env
    --ignore-environment, env - or exec -c."""
    pattern = EMPTIES.get(command_name(wrapper[0])) if wrapper else None
    return pattern is not None and any(pattern[0].fullmatch(word) for word in wrapper[1:])


def _command_word(word):
    """Whether a word may name a command: any but an option."""
    return bool(word) and not word.startswith("-")


def _behind_emptied(runs):
    """A test refusing a command whose name runs(word) accepts behind an emptied environment."""

    def emptied(command, context):
        # What runs behind an emptied environment, a string a shell runs there among it.
        if command.words and runs(command.words[0]) and any(_empties(w) for w in command.wrappers):
            return True
        # One past env's or exec's options where the walk took it as an option's value.
        return _past_emptying_options(command, runs)

    return emptied


def _past_emptying_options(command, runs):
    for words in from_wrappers(command):
        for k in leads(words):
            pattern = EMPTIES.get(command_name(words[k]))
            if pattern is None:
                continue
            empties, valued = pattern
            rest = words[k + 1 :]
            for e in leads(rest, wrappers=False):
                if not empties.fullmatch(rest[e]):
                    continue
                after = rest[e + 1 :]
                starts = (0, 1) if valued.fullmatch(rest[e]) else (0,)
                if any(runs(after[j]) for j in leads(after, starts)):
                    return True
    return False


def _steal(args):
    return "--steal" in _before_end(args)


def _thread(args):
    return bool(args) and (TASK_ID.fullmatch(args[0]) is not None or args[0] == "archive")


# The first words the library answers with the calling script's header before the script does anything.
HELP = ("--help", "-h")


def _coordinator_read(name, args):
    """Whether the words after one of the coordinator's commands are a read the assistant may run:
    a first --help or -h, or team-inbox --item <n> alone."""
    return (bool(args) and args[0] in HELP) or (name == "team-inbox" and len(args) == 2 and args[0] == "--item")


def _coordinator(command, context):
    reads = context is not None and context.role == "assistant"
    for words in heads(command):
        if not words:
            continue
        name, args = command_name(words[0]), list(words[1:])
        if name in COORDINATOR and not (reads and _coordinator_read(name, args)):
            return True
        if name == "team-thread" and _thread(args):
            return True
    return False


# The coordinator's acts, which an assistant session never runs: the whole scripts, refused with
# any arguments, and the scripts whose listed subcommands act, refused when one of them is among
# the words before a --. Either passes with a first word --help or -h, which the library answers
# with the script's header before the script does anything.
ASSISTANT_WHOLE_ACTS = frozenset((
    "team-checkpoint", "team-handoff", "team-load-check", "team-ops-end", "team-records-rewrite", "team-resume",
    "team-review-comment", "team-stow", "claude-coordinator",
))
ASSISTANT_SUBCOMMAND_ACTS = {
    "team-capacity": ("install", "place"),
    "team-config": ("apply", "capture"),
    "team-heavy": ("run",),
    "team-lease": ("take", "renew", "release"),
    "team-quota": ("usage",),
    "team-secrets": ("restore", "save"),
    "team-stack": ("down", "seed", "stop", "up"),
    "team-timers": ("disable", "enable", "run"),
}
ACTS_REASON = (
    "the coordinator's acts, which an assistant session never runs ({}); its --help and a read of its file pass"
)


def _assistant_act(command, context):
    """The assistant's run of one of the coordinator's acts, the reason naming it and its
    subcommand; any other role's call is not this row's."""
    if context is None or context.role != "assistant":
        return None
    for words in heads(command):
        if not words:
            continue
        name, args = command_name(words[0]), list(words[1:])
        if args[:1] and args[0] in HELP:
            continue
        if name in ASSISTANT_WHOLE_ACTS:
            return ACTS_REASON.format(name)
        acting = next((word for word in _before_end(args) if word in ASSISTANT_SUBCOMMAND_ACTS.get(name, ())), None)
        if acting is not None:
            return ACTS_REASON.format(f"{name} {acting}")
    return None


# The GitHub CLIs whose writes an assistant session never makes, and gh api's options: those that
# take a value (joined, or the next word), its fields among them, and its methods that only read.
GITHUB_CLIS = frozenset(("gh", "gh-axi"))
API_VALUED_SHORT = "XHfFqtp"
API_VALUED_LONG = frozenset((
    "--method", "--header", "--raw-field", "--field", "--input", "--jq", "--template", "--hostname", "--cache",
    "--preview",
))
API_FIELDS = frozenset(("-f", "-F", "--raw-field", "--field"))
API_LONG = {"-X": "--method", "-H": "--header", "-f": "--raw-field", "-F": "--field", "-q": "--jq",
            "-t": "--template", "-p": "--preview"}
API_READS = frozenset(("GET", "HEAD"))
# The reads of gh's and gh-axi's groups, each group's subcommands that only read (ls where list
# is one, as gh aliases it), a subcommand's own reads where it is a group too (None: any words
# after it), and ANY_READ for a group all of whose subcommands read; any other group or
# subcommand is a write, an unknown group (a user alias, an extension) among them.
ANY_READ = "any"


def _reads(*subcommands, **groups):
    table = {sub: None for sub in subcommands}
    if "list" in table:
        table["ls"] = None
    table.update({sub.replace("_", "-"): frozenset(reads) for sub, reads in groups.items()})
    return table


GITHUB_READS = {
    "gh": {
        "auth": _reads("status"), "codespace": _reads("list", "view", "logs"), "discussion": _reads("list", "view"),
        "gist": _reads("list", "view", "clone"), "issue": _reads("list", "status", "view"), "org": _reads("list"),
        "pr": _reads("list", "status", "checks", "diff", "view"),
        "project": _reads("list", "view", "field-list", "item-list"),
        "release": _reads("list", "view", "download", "verify", "verify-asset"),
        "repo": _reads("list", "view", "clone", "gitignore", "license", "read-dir", "read-file",
                       autolink=("list", "ls", "view"), deploy_key=("list", "ls")),
        "skill": _reads("list", "search", "preview"), "cache": _reads("list"),
        "run": _reads("list", "view", "watch", "download"), "workflow": _reads("list", "view"),
        "agent-task": _reads("list", "view"), "alias": _reads("list"),
        "attestation": _reads("download", "trusted-root", "verify"), "config": _reads("get", "list"),
        "extension": _reads("list", "search"), "gpg-key": _reads("list"), "ssh-key": _reads("list"),
        "label": _reads("list"), "ruleset": _reads("check", "list", "view"), "search": ANY_READ,
        "secret": _reads("list"), "variable": _reads("list", "get"),
        # The commands with no subcommand, each a read with any words.
        "browse": ANY_READ, "status": ANY_READ, "licenses": ANY_READ, "completion": ANY_READ, "help": ANY_READ,
        "version": ANY_READ,
    },
    "gh-axi": {
        "issue": _reads("list", "view", subissue=("list",)), "pr": _reads("list", "view", "checks", "diff"),
        "run": _reads("list", "view", "watch", "download"), "workflow": _reads("list", "view"),
        "release": _reads("list", "view", "download"), "repo": _reads("view", "list"), "label": _reads("list"),
        "secret": _reads("list"), "variable": _reads("list"), "search": ANY_READ,
    },
}
# The keys gh config get may read, those gh config list names (gh 2.103): any other is a host's
# key of its hosts file, oauth_token among them, which gh config get -h <host> prints as the token.
GH_CONFIG_KEYS = frozenset((
    "api_host", "git_protocol", "editor", "prompt", "prefer_editor_prompt", "expiring_credentials", "pager",
    "http_unix_socket", "browser", "clipboard", "color_labels", "accessible_colors", "accessible_prompter", "spinner",
    "telemetry",
))
# GraphQL's operation keywords that write or stream, as whole names (case-sensitive, as GraphQL's are).
GRAPHQL_WRITES = re.compile(r"(?<![_0-9A-Za-z])(?:mutation|subscription)(?![_0-9A-Za-z])")
GITHUB_REASON = "a GitHub write, which an assistant session never makes ({})"
# A topic session's reads, fewer than the assistant's: the spec's list (gh pr view, list and diff,
# gh issue view and list, gh run view and list, gh repo view and gh search), gh auth status, which
# a load check's login attempts run, and gh api's reads; every other group and subcommand, the
# assistant's clones, downloads, gh pr checks, gh browse and gh status among them, is no read of a
# topic's, since a clone or a download writes outside its task directory.
TOPIC_GITHUB_READS = {
    "gh": {
        "auth": _reads("status"), "issue": _reads("list", "view"), "pr": _reads("list", "view", "diff"),
        "repo": _reads("view"), "run": _reads("list", "view"), "search": ANY_READ,
    },
    "gh-axi": {
        "issue": _reads("list", "view"), "pr": _reads("list", "view", "diff"), "repo": _reads("view"),
        "run": _reads("list", "view"), "search": ANY_READ,
    },
}
TOPIC_GITHUB_REASON = "a GitHub write, which a topic session never makes ({})"


def _cobra_commands(args):
    """Where the words gh reads as its command and subcommands stand, as cobra finds them: every
    word that is no option and no option's value, up to a --, a long option without = and a short
    one of two characters taking the next word as its value, but for --help and -h."""
    found, k = [], 0
    while k < len(args):
        word = args[k]
        if word == "--":
            break
        if word.startswith("-") and word not in ("--help", "-h"):
            k += 2 if (word.startswith("--") and "=" not in word) or len(word) == 2 else 1
            continue
        if not word.startswith("-"):
            found.append(k)
        k += 1
    return found


def _api_options(args):
    """gh api's words read as gh reads them: its last method (upper case, "" when it has no value)
    or None, whether it has --input, its fields' key=value texts and its endpoint, its first word
    that is no option and no option's value."""
    method, has_input, fields, endpoint, k = None, False, [], None, 0
    while k < len(args):
        word = args[k]
        k += 1
        if word == "--":
            endpoint = endpoint if endpoint is not None else (args[k] if k < len(args) else None)
            break
        if not word.startswith("-") or word == "-":
            endpoint = word if endpoint is None else endpoint
            continue
        if word.startswith("--"):
            name, joined, value = word.partition("=")
            if name not in API_VALUED_LONG:
                continue
            if not joined:
                value = args[k] if k < len(args) else ""
                k += 1
        else:
            _, flag, value = short_cluster(word, API_VALUED_SHORT)
            if flag is None:
                continue
            name = API_LONG[f"-{flag}"]
            if not value:
                value = args[k] if k < len(args) else ""
                k += 1
        if name == "--method":
            method = value.upper()
        elif name == "--input":
            has_input = True
        elif name in API_FIELDS:
            fields.append(value)
    return method, has_input, fields, endpoint


def _graphql_write(fields):
    """Why a GraphQL call's fields are no query the guard can read, or None for a query: a literal
    query field holding neither mutation nor subscription."""
    queries = [value.partition("=")[2] for value in fields if value.partition("=")[0] == "query"]
    if not queries:
        return "gh api graphql with a field but no query"
    for query in queries:
        if query.lstrip()[:1] == "@":
            return "a GraphQL query from a file or stdin the guard cannot read"
    # The walk drops a word's quotes, so a GraphQL variable ($n in single quotes) and the shell's
    # expansion ($M in double quotes) read alike: neither passes.
    for query in queries:
        if "$" in query or "`" in query:
            return "a GraphQL query holding a $ or a backtick, which may be a shell expansion: write its values into the query"
    if any(GRAPHQL_WRITES.search(query) for query in queries):
        return "a GraphQL mutation or subscription"
    return None


def _api_write(args):
    """What makes gh api's words a write, or None for a read."""
    method, has_input, fields, endpoint = _api_options(args)
    if method is not None and method not in API_READS:
        return f"gh api --method {method}"
    if has_input:
        return "gh api --input, a request body"
    if endpoint == "graphql" and fields:
        return _graphql_write(fields)
    if fields and method is None:
        return "gh api with a field and no --method GET or HEAD, which sends a POST"
    return None


def _github_write(command, context):
    """The assistant's GitHub write by gh or gh-axi, the reason naming what it read; any other
    role's call is not this row's."""
    if context is None or context.role != "assistant":
        return None
    return _gh_write(command, GITHUB_READS, GITHUB_REASON)


def _topic_github_write(command, context):
    """A topic session's gh or gh-axi call that is none of its reads (TOPIC_GITHUB_READS), the
    reason naming what it read; any other role's call is not this row's."""
    if context is None or context.role != "topic":
        return None
    return _gh_write(command, TOPIC_GITHUB_READS, TOPIC_GITHUB_REASON)


def _gh_write(command, table, reason):
    """The first gh or gh-axi call of <command> that is no read by <table>, as <reason> words it,
    or None."""
    for words in heads(command):
        if not words or command_name(words[0]) not in GITHUB_CLIS:
            continue
        name, args = command_name(words[0]), list(words[1:])
        found = _cobra_commands(args)
        group = args[found[0]] if found else None
        if group == "api":
            write = _api_write(args[found[0] + 1 :])
            if write is not None:
                return reason.format(write)
        elif group is not None and (write := _group_write(name, args, found, table)) is not None:
            return reason.format(write)
    return None


def _group_write(name, args, found, table=GITHUB_READS):
    """What makes a gh or gh-axi call past its group no read, or None: a group the guard knows no
    read of, a subcommand (or a subcommand's own) outside its reads, gh auth status showing the
    token, and gh-axi update but its --check. A group with no subcommand prints its help."""
    group = args[found[0]]
    if name == "gh-axi" and group == "update":
        return None if "--check" in args else f"{name} update, a command the guard knows no read of"
    reads = table[name].get(group)
    if reads is None:
        return f"{name} {group}, a command the guard knows no read of"
    if reads == ANY_READ or len(found) < 2:
        return None
    sub = args[found[1]]
    if sub not in reads:
        return f"{name} {group} {sub}"
    if reads[sub] is not None and len(found) > 2 and args[found[2]] not in reads[sub]:
        return f"{name} {group} {sub} {args[found[2]]}"
    shows = any(word == "-t" or word.startswith("--show-token") or re.fullmatch(r"-[A-Za-z]*t[A-Za-z]*", word)
                for word in args[found[1] + 1 :])
    if (name, group, sub) == ("gh", "auth", "status") and shows:
        return "gh auth status --show-token, which prints the token"
    after = list(args[found[1] + 1 :])
    if (name, group, sub) == ("gh", "config", "get"):
        key = _config_key(after)
        return None if key is None or key in GH_CONFIG_KEYS else f"gh config get {key}, a key gh config list does not name"
    if name == "gh" and sub == "clone" and "--" in after and after.index("--") + 1 < len(after):
        return f"gh {group} clone with words after --, which it passes to git clone"
    return None


def _config_key(args):
    """The first word gh config get takes as its key among its words after get, or None: a word
    that is no option and no value of its -h or --host."""
    k = 0
    while k < len(args):
        word = args[k]
        if word in ("-h", "--host"):
            k += 2
            continue
        if not word.startswith("-"):
            return word
        k += 1
    return None


def _upload(command, context):
    return outbound.uploads_outside(command)


# git's options before its subcommand that take the next word as their value.
GIT_VALUED = frozenset(("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env", "--exec-path"))
# git push's long options that force, any of which a prefix of three letters or more names.
FORCES = ("force", "force-with-lease", "force-if-includes")


def _git_parts(words):
    """git's words read: (each -C directory in order, each --git-dir and --work-tree path, the
    command, its words), or None when the words run no git command."""
    words = list(words)
    if not words or command_name(words[0]) != "git":
        return None
    dirs, places, k = [], [], 1
    while k < len(words) and words[k].startswith("-"):
        word = words[k]
        name, joined, value = word.partition("=")
        if word in ("-C", "--git-dir", "--work-tree"):
            if k + 1 < len(words):
                (dirs if word == "-C" else places).append(words[k + 1])
            k += 2
        elif joined and name in ("--git-dir", "--work-tree"):
            places.append(value)
            k += 1
        else:
            k += 2 if word in GIT_VALUED else 1
    return (dirs, places, words[k], list(words[k + 1 :])) if k < len(words) else None


def _git_push(words):
    """git push's words after push, when words run git push past git's own options, else None."""
    parts = _git_parts(words)
    return parts[3] if parts is not None and parts[2] == "push" else None


def _forces(args):
    """Whether git push's words force: a long option naming one of FORCES by a prefix, f among a
    short cluster's flags before -o's value, or a refspec starting with +."""
    ended = False
    for word in args:
        if ended or not word.startswith("-"):
            if word.startswith("+"):
                return True
        elif word == "--":
            ended = True
        elif word.startswith("--"):
            name = word[2:].partition("=")[0]
            if len(name) >= 3 and any(force.startswith(name) for force in FORCES):
                return True
        elif "f" in short_cluster(word, "o")[0]:
            return True
    return False


def _force_push(command, context):
    """A worker's or the assistant's force push; a gate agent, which has no role, never had the
    deny rules this row took over."""
    if not context.role:
        return False
    return any((args := _git_push(words)) is not None and _forces(args) for words in heads(command))


# The git commands that change a repository's refs or its origin's, which a session other than the
# assistant never runs in or at the team home.
HOME_GIT = frozenset(("push", "commit", "fetch", "merge", "pull", "update-ref", "reset"))
# The plain git push the team-home-git row reads (Daniel's decision): its long options that take no
# value, those that take one joined by = alone, those that take one joined or as the next word, its
# short flags that take none, alone or in a cluster, and -o, alone with its value next. Any other
# option (an abbreviation, --receive-pack or --exec, a cluster holding o) is no plain push.
PUSH_PLAIN = frozenset(
    "quiet verbose all branches mirror delete tags dry-run porcelain force force-if-includes thin no-thin"
    " set-upstream progress no-progress prune no-verify verify follow-tags atomic ipv4 ipv6 signed no-signed"
    " force-with-lease".split()
)
PUSH_JOINED = frozenset(("force-with-lease", "signed"))
PUSH_VALUED = frozenset(("repo", "push-option", "recurse-submodules"))
PUSH_FLAGS = "qvdnfu46"
# The variables that name git's repository or work tree for the command they are assigned before.
GIT_PLACES = ("GIT_DIR", "GIT_WORK_TREE")


def _push_repository(args):
    """A git push's words read plainly: (True, the repository they name, its first operand, which
    git takes over --repo, or else its last --repo's value, or None with neither), or (False, None)
    when a word is no plain push option (PUSH_PLAIN)."""
    k, repo, operand = 0, None, None
    while k < len(args):
        word = args[k]
        if word == "--":
            operand = operand or (args[k + 1] if k + 1 < len(args) else None)
            break
        name, joined, value = word[2:].partition("=")
        if not word.startswith("-"):
            operand = operand or word
        elif word.startswith("--") and name in PUSH_VALUED:
            if not joined:
                if k + 1 >= len(args):
                    return False, None
                value, k = args[k + 1], k + 1
            repo = value if name == "repo" else repo
        elif word.startswith("--") and not (name in PUSH_PLAIN and (not joined or name in PUSH_JOINED)):
            return False, None
        elif word == "-o":
            if k + 1 >= len(args):
                return False, None
            k += 1
        elif not word.startswith("--") and (len(word) < 2 or any(flag not in PUSH_FLAGS for flag in word[1:])):
            return False, None
        k += 1
    return True, operand if operand is not None else repo


# The commands that may run git or a command that runs it (git, a shell, a wrapper, find, eval, su
# and script, but no curl or wget), which an env the row cannot read plainly, or one with a
# directory but before git itself, never runs in a call with a team home git command.
GIT_RUNNERS = frozenset(("git",)) | SHELLS | WRAPPERS | (TOOLS - {"curl", "wget"})


def _git_word(word):
    """Whether one of env's words names git: no option, holding no = (an assignment as env takes
    one, whatever its name, and a value ending in /git are none) and no blank."""
    return command_name(word) == "git" and not has_blank(word) and not word.startswith("-") and "=" not in word


def _hidden_assignment(word):
    """Whether one of env's words is an assignment whose name, before its first =, holds a $, a
    backtick or a quote, which the shell may turn into an option or another word ($x=1 with
    x=-C)."""
    name = word.partition("=")[0]
    return env_assignment(word) and any(c in name for c in "$`'\"")


def _env_read(wrapper):
    """One env's own words read plainly, up to a git among them (the walk takes the command env
    runs among them after a joined option, as in env -uNAME git push): (True, the directory its
    last -C or --chdir names, or None, that git or None), or (False, None, None) when a word before
    it is none of -i, --ignore-environment, -u and --unset with a name, -C and --chdir with a
    directory (-uNAME, -CDIR, --unset=NAME and --chdir=DIR too) and an assignment: a cluster, an
    abbreviation, -S, a --, any other option and any other word (a variable or substitution the
    shell may drop or turn into an option, before the git or shell after it, _hidden_assignment's
    among them) are no plain env."""
    words, k, directory = list(wrapper[1:]), 0, None
    while k < len(words):
        word = words[k]
        if _git_word(word):
            return True, directory, word
        if (env_assignment(word) and not _hidden_assignment(word)) or word in ("-i", "--ignore-environment"):
            pass
        elif word in ("-C", "-u", "--chdir", "--unset"):
            if k + 1 >= len(words):
                return False, None, None
            k += 1
            directory = words[k] if word in ("-C", "--chdir") else directory
        elif word.startswith(("--chdir=", "--unset=")) or (word[:2] in ("-C", "-u") and len(word) > 2):
            value = word.partition("=")[2] if word.startswith("--") else word[2:]
            directory = value if word.startswith(("-C", "--chdir=")) else directory
        else:
            return False, None, None
        k += 1
    return True, directory, None


@functools.lru_cache(maxsize=None)
def _unreadable(context):
    """Whether the call has an env the row cannot read plainly before what may run git: one whose
    words are no plain env (_env_read) that runs one of GIT_RUNNERS or holds one among its words (a
    -- before git), or one with a directory that runs one of them but git itself (a shell, its
    string or the script it reads, a wrapper, find, eval, su or script), or git with a directory the
    guard cannot read; an env that empties the environment is left to login-emptied."""
    for command in call_commands(context.text):
        for k, wrapper in enumerate(command.wrappers):
            # What runs behind an emptied environment is login-emptied's, refused with its reason.
            if not wrapper or command_name(wrapper[0]) != "env" or _empties(wrapper):
                continue
            plain, directory, runs = _env_read(wrapper)
            if runs is None:
                runs = command.wrappers[k + 1][0] if k + 1 < len(command.wrappers) else (command.words or [""])[0]
            named = {command_name(word) for word in (runs, *wrapper[1:])}
            if not plain and named & GIT_RUNNERS:
                return True
            if directory is not None and command_name(runs) in GIT_RUNNERS and (
                command_name(runs) != "git" or not _expanded(directory, command, context)
            ):
                return True
    return False


# What parts a shell's string splits into, for _names_home_git: at each of the shell's
# metacharacters (blanks, ; & | ( ) < >) and each white space character, which env -S splits at
# too (a carriage return, a vertical tab, a form feed).
SHELL_SPLIT = re.compile(r"[\s" + re.escape("".join(sorted(METACHARACTERS))) + "]+")


def _names_home_git(words):
    """Whether words, split into parts at each of the shell's metacharacters (blanks, ; & | ( ) <
    >) and white space (SHELL_SPLIT; quotes stripped at a part's ends), name git before a push, commit, fetch,
    merge, pull, update-ref or reset."""
    parts = [part.strip("'\"") for word in words for part in SHELL_SPLIT.split(word) if part]
    return any(command_name(part) == "git" and set(parts[k + 1 :]) & HOME_GIT for k, part in enumerate(parts))


def _dropped_git(command):
    """Whether the command runs right behind an env with a first word the shell may drop or turn
    into an option (one holding $ or a backtick: e=; env -C X $e git commit), before a git after it
    that names one of the row's commands; an env holding an assignment whose name holds a $ or a
    backtick is env-unread's."""
    words, wrappers = command.words, command.wrappers
    return bool(words and wrappers and wrappers[-1] and command_name(wrappers[-1][0]) == "env"
                and ("$" in words[0] or "`" in words[0]) and _names_home_git(words[1:]))


def _env_git(command):
    """Each git the walk took among an env's own words (_git_word), with what follows it, read
    where it stands whatever the words before it hold (heads stops at a word holding a blank)."""
    for k, wrapper in enumerate(command.wrappers):
        if not wrapper or command_name(wrapper[0]) != "env":
            continue
        rest = tuple(word for later in command.wrappers[k + 1 :] for word in later) + tuple(command.words)
        for j, word in enumerate(wrapper[1:], 1):
            if _git_word(word):
                yield tuple(wrapper[j:]) + rest


def _git_heads(command):
    """The command's word lists that may start with git: heads' and _env_git's."""
    return (*heads(command), *_env_git(command))


def _home_git(command):
    """Whether the command runs a git push, commit, fetch, merge, pull, update-ref or reset (git
    among an env's words too, _git_heads), or names one behind a word the shell may drop or turn
    into an option (_dropped_git)."""
    return _dropped_git(command) or any(
        (parts := _git_parts(words)) is not None and parts[2] in HOME_GIT for words in _git_heads(command)
    )


def _unread_word(word, quoted):
    """Whether a word env takes as its command or an option's value may be split, dropped or made
    by the shell into another: one holding a substitution ($( or a backtick), or starting with $
    unless its text as written starts with a double quote wherever it stands (quoted_words)."""
    return "$(" in word or "`" in word or (word.startswith("$") and word not in quoted)


def _env_unread(command, context):
    """Every session's but the assistant's env, git or not, whose words, read as env reads them
    (its -a, -C and -u and their long names taking the next word whatever it is named, a -- ending
    its options), hold a -S or --split-string by any spelling, an assignment whose name before its
    first = holds a dot, a $ or a backtick, or, where env takes its command or an option's value, an
    _unread_word."""
    if context.role == "assistant":
        return False
    for k, wrapper in enumerate(command.wrappers):
        if not wrapper or command_name(wrapper[0]) != "env":
            continue
        runs = command.wrappers[k + 1][:1] if k + 1 < len(command.wrappers) else command.words[:1]
        words, j, ended = [*wrapper[1:], *runs], 0, False
        quoted = quoted_words(context.text)
        while j < len(words):
            word = words[j]
            if not ended and word == "--":
                ended = True
            elif not ended and word.startswith("-") and word != "-":
                if env_splits(word):
                    return True
                value = env_option(word)
                if value is None:
                    j += 1
                    value = words[j] if j < len(words) else ""
                if value and _unread_word(value, quoted):
                    return True
            elif env_assignment(word):
                if any(c in word.partition("=")[0] for c in ".$`"):
                    return True
            elif word != "-" or ended:
                if _unread_word(word, quoted):
                    return True
                break
            j += 1
    return False


def _local_path(repository):
    """A push's repository as a path on this machine (a file:// URL's path, or a word holding a /
    before any :, or . or ..), or None for a remote's name or another URL."""
    if repository.startswith("file://"):
        return repository[len("file://") :]
    if "://" in repository:
        return None
    head = repository.partition(":")[0]
    if ":" in repository and "/" not in head:
        return None
    return repository if "/" in repository or repository in (".", "..") else None


def _expanded(word, command, context):
    """The values a word may take where command stands; none when the guard cannot read it."""
    try:
        return delete_rules.expand(word, context, command)
    except delete_rules.Unread:
        return []


def _resolved(paths, bases):
    """Each path resolved, an absolute one as it is and a relative one from each of bases."""
    return [os.path.realpath(path if path.startswith("/") else os.path.join(base, path))
            for path in paths for base in (bases if not path.startswith("/") else [""])]


def _paths(word, command, context, bases):
    """The paths a word may name, an absolute one whatever bases are and a relative one from each
    of them; none when the guard cannot read it."""
    return _resolved(_expanded(word, command, context), bases)


def _directories(command, context):
    """The directories the command may run in, before its own -C: in a plain sequence, from the
    cwd and each cd before it in order (delete_rules' reading); else the cwd and every cd target
    in the call; else, when a cd cannot be followed, the cwd and each that can be, or the cwd."""
    try:
        return [base.path for base in delete_rules.bases_at(context, command)]
    except delete_rules.Unread:
        pass
    try:
        return [base.path for base in delete_rules.reachable(context)]
    except delete_rules.Unread:
        return [context.cwd] if context.cwd else []


def _env_bases(command, context, bases):
    """bases moved by the env right before git, when it has a directory: its last -C or --chdir,
    read from where it starts. An env with a directory before anything else that may run git is
    _unreadable's, but one that empties the environment, which is login-emptied's."""
    for k, wrapper in enumerate(command.wrappers):
        if not wrapper or command_name(wrapper[0]) != "env":
            continue
        _, directory, runs = _env_read(wrapper)
        last = k + 1 == len(command.wrappers)
        if directory is not None and command_name(runs or (command.words[0] if last and command.words else "")) == "git":
            bases = _paths(directory, command, context, bases)
    return bases


def _in_team_home(paths, context):
    return any(delete_rules.within(path, home) for path in paths for home in context.team_homes)


def _team_home_git(command, context):
    """A git push, commit, fetch, merge, pull, update-ref or reset run in or at the team home (its
    directory, past a plain env's directory and each -C, its --git-dir, --work-tree, GIT_DIR or
    GIT_WORK_TREE), a git push into the team home's path, or, closed by default by Daniel's
    decision, one the row cannot read plainly (_unreadable's env, _dropped_git's word, a push that
    is not plain, or whose repository it cannot read or reads
    as empty or an option), by any session but the assistant, the team home's own writer by its
    role: a worker, a topic session and a gate agent, which has no role, are held. One it reads in or into the team home names no allowed way;
    one it cannot read names HOME_GIT_WAY."""
    if context.role == "assistant":
        return False
    if not _home_git(command) or not context.team_homes:
        return False
    unread = _dropped_git(command) or _unreadable(context)
    for words in _git_heads(command):
        parts = _git_parts(words)
        if parts is None or parts[2] not in HOME_GIT:
            continue
        dirs, places, name, args = parts
        bases = _env_bases(command, context, _directories(command, context))
        for directory in dirs:
            bases = _paths(directory, command, context, bases)
        places = places + [
            value for assignment in command.assignments
            for variable, _, value in [assignment.partition("=")] if variable in GIT_PLACES
        ]
        if _in_team_home(bases, context) or any(_in_team_home(_paths(p, command, context, bases), context) for p in places):
            return True
        if name != "push":
            continue
        plain, repository = _push_repository(args)
        values = _expanded(repository, command, context) if repository else []
        # A variable read as nothing or as an option leaves git another repository than the guard's.
        if not plain or (repository and (not values or any(not value or value.startswith("-") for value in values))):
            unread = True
            continue
        local = [path for value in values if (path := _local_path(value)) is not None]
        if _in_team_home(_resolved(local, bases), context):
            return True
    return (True, HOME_GIT_WAY) if unread else False


# The directories a cd may not enter, by role: a worker's and the assistant's.
WORKER_KEPT_OUT = (".config/agent-team", ".claude/channels")
ASSISTANT_KEPT_OUT = (".config/agent-team",)
# The Discord bot's directories the assistant keeps out of, by their last component.
DISCORD = ("discord", "discord-assistant")


def _cd_into(command, context):
    """A worker's or the assistant's cd or pushd whose target, as written, names one of the
    directories its role keeps out of."""
    if not context.role:
        return None
    assistant = context.role == "assistant"
    for words in heads(command):
        if not words or command_name(words[0]) not in ("cd", "pushd"):
            continue
        targets = [word for word in words[1:] if not word.startswith("-")]
        target = targets[0] if targets else ""
        kept = ASSISTANT_KEPT_OUT if assistant else WORKER_KEPT_OUT
        if any(name in target for name in kept) or (
            assistant and target.rstrip("/").rpartition("/")[2] in DISCORD
        ):
            return CD_ASSISTANT if assistant else CD_SECRETS
    return None


# The roles the docker-run row holds: the workers whose roles forbid docker run.
DOCKER_ROLES = frozenset(("planner", "builder", "reviewer", "topic"))
# docker's global options before its command that take a value, long and short; the rest
# (-D, --debug, --tls, --tlsverify) stand alone.
DOCKER_VALUED = frozenset(("--host", "--context", "--config", "--log-level", "--tlscacert", "--tlscert", "--tlskey"))
DOCKER_VALUED_SHORT = frozenset("Hcl")
DOCKER_STARTS = frozenset(("run", "create"))


def _docker_command(words):
    """The words from docker's command on, past its global options (their values joined or next,
    a short cluster's last flag taking the next word), up to a --."""
    k = 0
    while k < len(words) and words[k].startswith("-") and words[k] != "-":
        word = words[k]
        k += 1
        if word == "--":
            break
        if word.startswith("--"):
            if "=" not in word and word in DOCKER_VALUED:
                k += 1
            continue
        for i, flag in enumerate(word[1:], 1):
            if flag in DOCKER_VALUED_SHORT:
                k += 1 if i == len(word) - 1 else 0
                break
    return words[k:]


def _docker_run(command, context):
    """A planner's, builder's, reviewer's or topic session's docker run or create, or docker
    container run or create, past docker's global options; --help first after it passes. A topic's
    refusal names no allowed way, since its settings deny team-stack up too."""
    if context.role not in DOCKER_ROLES:
        return False
    for words in heads(command):
        if not words or command_name(words[0]) != "docker":
            continue
        rest = _docker_command(list(words[1:]))
        if rest[:1] == ["container"]:
            rest = _docker_command(rest[1:])
        if rest[:1] and rest[0] in DOCKER_STARTS and rest[1:2] != ["--help"]:
            return (True, None) if context.role == "topic" else True
    return False


FORCE_REASON = (
    "a force push (git push with --force, --force-with-lease, --force-if-includes, -f or a +refspec),"
    " which rewrites what others pushed"
)
FORCE_WAY = (
    "push without forcing; when the remote branch moved under you, start a fresh local branch from it under a new"
    " name and carry your commits over"
)
HOME_GIT_REASON = (
    "the team home's records change only through the team's own scripts and the assistant (a git push, commit, fetch,"
    " merge, pull, update-ref or reset run in the team home, or a git push into it; one beside a git push or env the guard"
    " cannot read plainly is refused as one)"
)
ENV_UNREAD_REASON = (
    "an env the guard cannot read plainly, git or not: an env -S string, an assignment whose name holds a dot,"
    " a $ or a backtick, or a variable or substitution where env reads its command or an option's value, which"
    " the shell may split, drop or turn into an option"
)
ENV_UNREAD_WAY = (
    "write the command plainly, its directory and command as written, as git -C <dir> ... or cd <dir> && git ...:"
    " no env -S, each variable set as NAME=value with no dot, $ or backtick in its name, and no bare variable or"
    " substitution where env reads its command or an option's value"
)
HOME_GIT_WAY = (
    "write the git command plainly in a call of its own, as git -C <worktree> push <remote> <branch>: no env,"
    " shell or wrapper around it, no option abbreviated or clustered with -o, and no variable that may hold"
    " an option or nothing"
)
DOCKER_REASON = (
    "a container started by hand outlives the session with its volumes, and the reaper never removes it"
    " (docker run or docker create)"
)
DOCKER_WAY = (
    "start the worktree's stack with ~/agent-team/bin/team-stack up, or run the project's own script for a one-off"
    " server (Conventioner's scripts/real-mongo-test.sh)"
)
CD_SECRETS = "a cd into ~/.config/agent-team or ~/.claude/channels, which hold the team's keys and the Discord bot's files"
CD_ASSISTANT = "a cd into ~/.config/agent-team or the Discord bot's directories, which hold the team's keys and the bot's files"
ROLE_REASON = "a worker's role and task are its settings' ({})"
LOGIN_REASON = "a session's GitHub login is its settings' ({})"

ROWS = (
    Row(
        "ops-launch",
        _named({"team-worker", "team-load-check"}, _ops),
        "an ops session is the coordinator's to launch, on Daniel's request (team-worker or team-load-check with ops)",
    ),
    Row(
        "capture-script",
        _capture,
        "the frontend toolkit's capture script is Daniel's own sessions' (run by its path or by an interpreter)",
    ),
    Row(
        "role-assigned",
        _assigned(ROLE_VARIABLES),
        ROLE_REASON.format("an assignment of AGENT_TEAM_ROLE or AGENT_TEAM_TASK"),
    ),
    Row("role-unset", _unset(ROLE_VARIABLES), ROLE_REASON.format("an unset of AGENT_TEAM_ROLE or AGENT_TEAM_TASK")),
    Row(
        "login-assigned",
        _assigned(LOGIN_VARIABLES),
        LOGIN_REASON.format("an assignment of GH_CONFIG_DIR, GH_TOKEN or GITHUB_TOKEN"),
    ),
    Row(
        "login-unset",
        _unset(LOGIN_VARIABLES),
        LOGIN_REASON.format("an unset of GH_CONFIG_DIR, GH_TOKEN or GITHUB_TOKEN"),
    ),
    Row(
        "environment-emptied",
        _behind_emptied(_team_script),
        ROLE_REASON.format(
            "a team script run with its environment emptied, by env -i, env --ignore-environment, env - or exec -c"
        ),
    ),
    Row(
        "lease-steal",
        _named({"team-lease", "team-resume"}, _steal),
        "a lease steal is Daniel's word, through the coordinator (team-lease or team-resume with --steal)",
    ),
    Row(
        "coordinator-commands",
        _coordinator,
        "the coordinator's commands (team-ask, team-answer, team-inbox, team-thread T<n>, team-thread archive and team-run-approved)",
    ),
    Row("assistant-acts", _assistant_act, None),
    Row("assistant-github-write", _github_write, None),
    Row("topic-github-write", _topic_github_write, None),
    Row("upload", _upload, outbound.REASON),
    Row("force-push", _force_push, FORCE_REASON, FORCE_WAY),
    Row("team-home-git", _team_home_git, HOME_GIT_REASON),
    Row("cd-secrets", _cd_into, None),
    Row("docker-run", _docker_run, DOCKER_REASON, DOCKER_WAY),
) + tuple(Row(id, test, None, allowed) for id, test, allowed in kill_rules.ROWS + delete_rules.ROWS) + (
    # After every more particular row, so a team home git command, a kill or a delete behind such
    # an env speaks first.
    Row("env-unread", _env_unread, ENV_UNREAD_REASON, ENV_UNREAD_WAY),
    # Last, so a more particular row behind an emptied environment (a team script, an upload, a
    # kill or a delete) speaks first.
    Row(
        "login-emptied",
        _behind_emptied(_command_word),
        LOGIN_REASON.format(
            "a command run with its environment emptied, by env -i, env --ignore-environment, env - or exec -c"
        ),
    ),
)


# The most characters of a line a refusal quotes.
LINE_CHARACTERS = 160


def _line_number(text, offset):
    return text.count("\n", 0, offset) + 1


def _line_of(found, text):
    """The line number of the call's text the refused command stands on: the first line whose own
    walk runs it, else the first that holds each of its words; lines outside a heredoc's body
    first, then those in one (a body a shell reads); None when none does."""
    lines = text.split("\n")
    bodies = set()
    for heredoc in read_command(text).heredocs:
        bodies.update(range(_line_number(text, heredoc.body[0]), _line_number(text, heredoc.end - 1)))
    order = [n for n in range(1, len(lines) + 1) if n not in bodies] + sorted(bodies)

    def runs(line):
        try:
            return found in list(commands(line))
        except Exception:  # noqa: BLE001 - a line that does not read alone holds no command of its own
            return False

    for matches in (runs, lambda line: bool(found.words) and all(word in line for word in found.words)):
        for n in order:
            if n <= len(lines) and matches(lines[n - 1]):
                return n
    return None


def where(found, text):
    """The second line of a refusal of a call of more than one line: the line its command stands
    on, and the heredoc that ended last before it, with a later line that is its closing line
    again; None for a call of one line, or when no line holds the command."""
    if "\n" not in text.rstrip("\n"):
        return None
    n = _line_of(found, text)
    if n is None:
        return None
    lines = text.split("\n")
    line = lines[n - 1].strip()
    if len(line) > LINE_CHARACTERS:
        line = line[: LINE_CHARACTERS - 3] + "..."
    out = f"It stands on line {n} of the call: {line}"
    ended = [h for h in read_command(text).heredocs if _line_number(text, h.end - 1) < n]
    if ended:
        heredoc = max(ended, key=lambda h: h.end)
        opened, closed = _line_number(text, heredoc.marker[0]), _line_number(text, heredoc.end - 1)
        marker = lines[closed - 1].strip()
        out += (
            f"; the heredoc opened on line {opened} ({text[heredoc.marker[0] : heredoc.marker[1]]}) ended at line"
            f" {closed}, so Bash runs the lines after it as commands"
        )
        again = next((k for k in range(closed + 1, len(lines) + 1) if lines[k - 1].strip() == marker), None)
        if again is not None:
            out += f", and line {again} is {marker} again: that heredoc may have ended earlier than you meant"
    return out + "."


class RowError(Exception):
    """A row that raised, named."""


def error_text(error):
    """An error as "<ErrorType>: <message>", a RecursionError's message naming Python's limit."""
    if isinstance(error, RecursionError):
        return f"RecursionError: a reading nested deeper than Python's recursion limit of {sys.getrecursionlimit()} frames"
    return f"{type(error).__name__}: {error}"


def refusal(command, context=None):
    """The first row, in table order, that refuses any command the text runs, with its reason and
    allowed way, or None; each row is given the call's context."""
    walked = call_commands(command)
    for row in ROWS:
        for found in walked:
            try:
                refused = row.test(found, context)
            except Exception as error:  # noqa: BLE001 - named, then refused by the caller
                raise RowError(f"{row.id}: {error_text(error)}") from error
            if refused:
                reason, allowed = refused if isinstance(refused, tuple) else (refused, row.allowed)
                reason = reason if isinstance(reason, str) else row.reason
                return {"rule": row.id, "reason": reason, "allowed": allowed, "where": where(found, command)}
    return None


def main():
    if sys.argv[1:]:
        sys.stderr.write("usage: python3 -I command_rules.py   (the hook's input JSON on stdin)\n")
        return 2
    try:
        call = json.loads(sys.stdin.buffer.read().decode("utf-8"))
        command = call["tool_input"]["command"]
        if not isinstance(command, str):
            raise TypeError("tool_input.command is not a string")
        found = refusal(command, Context(call))
    except RowError as error:
        sys.stderr.write(f"{error}\n")
        return 1
    except Exception as error:  # noqa: BLE001 - a guard that cannot decide refuses
        sys.stderr.write(f"command_rules.py: {error_text(error)}\n")
        return 1
    if found:
        sys.stdout.write(json.dumps(found, ensure_ascii=False, separators=(",", ":")) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
