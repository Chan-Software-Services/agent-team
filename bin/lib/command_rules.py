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
every line of it is code, and walks each simple command each part runs, then each one the
command's own text runs (its heredocs' bodies left out as Bash reads them, so a substitution a
body leaves open in the code text hides no line after it), as command_text.commands yields them:
past the wrappers env, nohup, command, builtin, exec, time, nice, ionice, stdbuf, timeout, setsid,
sudo, doas, xargs, parallel, watch and flock with its file, their options and env's assignments,
into the substitutions in arithmetic, and into the strings a shell's -c, eval, trap's action, su's
and script's -c, env -S, flock -c, watch and parallel, and find -exec run, a shell's script file
and what source or .
reads among them, by its name.
For each row of the table in order, the first refusal ends the walk: a call row (redirection-unread,
decode-unread and heredoc-early-end among them) is asked once for the whole call, given its context,
even when the walk yields no command, and any other row once for each command in the walk's order,
then, for a call with a backslash-newline, once for each command of the walk of its text with each
dropped, as Bash drops them, given the context of that text. It prints one JSON line, {"rule": <id>,
"reason": <text>, "allowed": <text or null>, "where": <text or null>}, the reason being the text
command-guard puts after "Blocked by command-guard: ", and the allowed way the row's, or one a
delete row's refusal names of its own (a relative path read from a cd's directory) or
team-home-write's for a git push it cannot read plainly, null for every row but redirection-unread,
role-assigned, seam-assigned, coordinator-commands (for the assistant's team inbox), repo-create,
lead-services, assistant-browser-env, assistant-browser, force-push, docker-run, team-home-git,
team-home-write, gate-delete, decode-unread, env-unread, heredoc-early-end and the kill and delete
rows; where, for a call of more than one line, "It stands on line <n> of the call: <the line>", for
a call row the line or lines it names of its own, for any other the first line whose own walk runs
the refused command, else the first holding each of its words (one outside a heredoc's body first),
and, after a heredoc's closing line, "; the heredoc opened on line <n> (<its operator and marker>)
ended at line <n>, so Bash runs the lines after it as commands", with ", and line <n> is <marker>
again: that heredoc may have ended earlier than you meant" when a later line is its closing line
again, ending in a full stop; null for a call of one line, or when no line of it holds the refused
command, a call row names none or only the walk with backslash-newlines dropped finds it. It prints
nothing when no row refuses, and exits 0 either way. Any error of its own exits 1 with one line on
stderr, "command_rules.py: <ErrorType>: <message>", or "<row id>: <ErrorType>: <message>" when a row
raised, so the hook refuses: a guard that cannot decide refuses. A RecursionError's message names
Python's recursion limit, which its own does not: "RecursionError: a reading nested deeper than
Python's recursion limit of <n> frames".

A command's name is its first word's basename, its quotes removed, so a path or a quoted name is
the name; and as a reading of where a command starts took it, a word past a wrapper's options
(and flock's file) that the walk took as an option's value may be the name too, the words after
it its arguments; a word holding a blank never is.
The rows, in order:
  redirection-unread, first, for every session, a call row: a <& or >& whose closing -, past any
    blanks, has anything but a blank, a newline or the end of the call right after it (a word, a #
    or an operator: >&-git, >&-#, >&-;), or a backslash-newline right after a < or a >, or after a
    <& or >& and its blanks, or right before a < or a > with only digits between (a redirection or
    its fd number split by one) (REDIRECTION_JOINED, REDIRECTION_SPLIT). Bash returns that - as a
    token of its own and drops a backslash-newline before it lexes, and the walk's reader, which
    every row below reads, does not read either shape as Bash does; so the guard refuses the shape
    rather than read more of the shell's spelling (ADR 0013). Its plain form passes: a blank or the
    end of the line right after the - (cmd 3>&- ; next), and each redirection written on one line
    with its fd number, a continuation line that starts with one indented. It reads the call's text
    as written, quotes and heredoc bodies too, so a mention of such a shape (a search pattern, a
    commit message) is refused too; and it sees only a call the hook sends to Python: one of more
    than one line with a heredoc's <<, one holding a trigger word, a $', a brace list or range, or
    a printf or echo with a >, a | or tee, or one with a <& or >& whose closing -, past any
    blanks, has anything but a blank or a newline joined to it, as written or with its line
    continuations, quotes and backslashes removed.
    Its where names the line the shape starts on. Reason, as it prints: "a redirection written in a
    shape the guard does not read (a <& or >& whose closing - has a word, a # or an operator joined
    after it, or a redirection or its fd number split by a backslash-newline), so it cannot tell
    what the call runs". Its allowed way: "put a blank, or the end of the line, right after the -
    that closes an fd (cmd 3>&- ; next), and write each redirection with its fd number on one line,
    indenting a continuation line that starts with one (a line ending in a backslash, then an
    indented 2>/dev/null); to search for such a shape, write a pattern that does not spell it; to
    change a file whose text holds such a shape, use the Edit or Write tool".
  ops-launch: team-worker or team-load-check with ops among its words before team-worker's --, or
    a word ending in =ops (--role=ops). Reason: an ops session is the coordinator's to launch, on
    Daniel's request.
  capture-script: the frontend toolkit's capture script, a command named ui-capture, or run by
    node, deno (run), bun (run), npx, source or . past their options. Reason: it is Daniel's own
    sessions'.
  role-assigned: an assignment of AGENT_TEAM_ROLE, AGENT_TEAM_TASK or AGENT_TEAM_SETUP (+= too),
    or of an element of one (AGENT_TEAM_ROLE[0]=x), alone, before a command or through env; one, or
    an element, named by export, declare, typeset, local, readonly, let, read, mapfile or readarray;
    or by printf -v. Reason: a worker's role and task are its settings' (bin/lib/team.sh's
    worker_refusal reads them). Its allowed way: run the command with no role or task assigned,
    leaving unrun one that refuses your role, and a test sets another role in its own code
    (ROLE_WAY).
  role-unset: one of the three, or an element of one, named by unset, or one by env's -u (alone or
    ending a short cluster, its value joined or next) or --unset. The same reason.
  login-assigned: an assignment of GH_CONFIG_DIR, GH_TOKEN or GITHUB_TOKEN (LOGIN_VARIABLES,
    bin/lib/github-login.sh's), in every form role-assigned reads, by the same reader. Reason: a
    session's GitHub login is its settings' (bin/lib/github-login.sh's worker_login_env), whether
    or not bin/lib/worker-login names one.
  login-unset: any of them, or an element, in every form role-unset reads, by the same reader.
    The same reason.
  seam-assigned: an assignment of TEAM_TEAMD or TEAM_LIFECYCLE_FROM (SEAM_VARIABLES), in every
    form role-assigned reads, by the same reader. Reason: they are the ledger's test seams, which
    bin/lib/teamd.sh and teamd read in production too (the teamd an append runs, and from when the
    lifecycle table refuses), set by the tests and CI and never by a session. An unset passes,
    since it leaves the team's own. Its allowed way: run the command with no seam assigned, since
    a checkout's scripts run that checkout's own teamd, and a test sets a seam in its own code
    (SEAM_WAY).
  environment-emptied: a command named team-<anything>, claude-coordinator, claude-assistant or
    claude-assistant-read behind env -i (alone or among env's short options), env
    --ignore-environment (or a prefix GNU takes), env - or exec -c, past any wrappers between or
    in a string a shell runs there: it would run with no AGENT_TEAM_ROLE, so its own role check
    would not see the worker.
  lease-steal: team-resume with --steal among its words before its --, or team (bin/team) with
    lease as its first word and --steal or --accept-ledger among its words before its --. Reason:
    a lease steal, and a take on a ledger that does not extend the anchor, is Daniel's word,
    through the coordinator.
  coordinator-commands: team-run-approved with any words or none, team (bin/team) with ask,
    answer or inbox as its first word, or team-thread with a task id (T and digits) or archive
    as its first word (team-thread wait T<n> passes, which each role's settings allow or deny);
    for the assistant alone (AGENT_TEAM_ROLE assistant), the coordinator's read forms pass:
    team-run-approved or team-thread with a first word --help or -h, which the library answers
    before the script does anything, team ask, team answer or team inbox with a help word before
    its --, which team answers itself, and team inbox's plain reads of teamd's inbox
    (fence_rules.inbox_reads): no other word, --json, --lines, or --item and a number, each
    written out, and not run by xargs or parallel. Any other spelling of team inbox is refused
    unread, its allowed way naming those (INBOX_WAY).
  repo-create, for every session, a call row: unread, any call whose text, as written or with its
    line continuations, the $ of each $"...", its quotes and its backslashes removed (as the hook's
    fast path reads it), holds what the coordinator's settings deny for a new repository, and gh-axi
    api's same endpoints besides: gh or gh-axi as a word of its own, then blanks and repo create or
    repo fork, or api and, anywhere after it, user/repos, orgs/<anything>/repos, /generate, /forks,
    createRepository, cloneTemplateRepository or forkRepository; reads of those endpoints, a help
    word and a mention in a search pattern or a string are refused too. Reason: a new repository,
    which the team makes only by bin/team-repo-create on Daniel's own word (<the pattern, as gh repo
    create or gh api naming user/repos>); that script's own gh repo create runs inside it, where no
    hook sees it, and the coordinator, which command-guard does not run on, holds the same patterns
    by its deny rules, but for gh-axi api's. Not seen: a call that builds gh or the pattern from
    parts at run time (a variable, a command substitution's output), a query read from a file or
    --input's body, a gh alias or extension that makes one (the assistant's and a topic's
    github-write rows refuse those as unknown groups), and curl or wget to GitHub's API, which the
    upload row reads.
  assistant-acts, for the assistant alone (AGENT_TEAM_ROLE assistant): the coordinator's acts, which
    its deny rules held by any call naming the script until this row (but team-quota usage, the
    heartbeat's usage reading, which no deny rule held): team-checkpoint, team-handoff,
    team-load-check, team-ops-end, team-records-rewrite, team-resume, team-review-comment, team-stow
    and claude-coordinator with any words; team-capacity install or place, team-config apply or
    capture, team-heavy run, team-quota usage, team-secrets restore or save, team-stack down,
    seed, stop or up and team-timers disable, enable or run, any of those among the words before a
    --; either kind passing with a first word --help or -h, which the library answers before the
    script does anything; and team (bin/team) with lease as its first word and take, renew or
    release among the words after it before a --, passing with -h, --help or --help=<form> among
    those words, which team answers before it acts. Reason: the coordinator's acts, which an
    assistant session never runs (<the act and its subcommand>); its --help and a read of its file
    pass. Each act but team-heavy run also refuses the assistant itself (assistant_refusal in
    bin/lib/team.sh, team-load-check's worker_refusal and team lease's own refusal in
    crates/team-cli), where the walk cannot read a call.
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
  lead-services, for a lead's session alone (AGENT_TEAM_SETUP lead), in each call that is not a
    helper's (Context.lead_own): gh or gh-axi with any words, reads too, and git push past git's own
    options, in any repository. Reason: the lead has no GitHub login (<gh, gh-axi or git push>). Its
    allowed way: have a helper do it.
  assistant-browser-env, for the assistant alone, a call row: unread, any call whose text, as
    written or unquoted as repo-create reads it, names a CHROME_DEVTOOLS_AXI_ variable, a search
    among them, but for two plain forms, told by the characters around them, in quoted text and a
    heredoc's body too: at the call's start or right after a newline, ;, &, | or ( (but an escaped
    one or a redirection's) and any blanks, CHROME_DEVTOOLS_AXI_HEADED=1 right before
    chrome-devtools-axi, a visible window, and printenv and the one name. Reason: a call naming a
    chrome-devtools-axi variable in neither of its two plain forms.
  assistant-browser, for the assistant alone: a chrome-devtools-axi in none of its plain forms,
    unread, but for what Not seen lists below. It passes only when not run by xargs or parallel,
    with no assignment before it but CHROME_DEVTOOLS_AXI_HEADED=1, and as one of these: alone, or
    with --help or a version flag alone; a listed subcommand and --help alone; open or newpage with
    their own flags and one word that starts http:// or https:// and holds no $ or backquote;
    screenshot, heap, perf-start, perf-stop, lighthouse or network-get with their own flags
    (BROWSER_FILE_FORMS), every word written as the walk reads it wherever it stands in the call
    (plain_words), and each file named ~/.local/state/agent-team/assistant-files/<name>, or the same
    from the home directory's own path, with no directory below it; or a subcommand that opens no
    address and writes no file (BROWSER_FREE), whatever its words. Reason: a chrome-devtools-axi
    call in none of those forms, its allowed way naming them (BROWSER_WAY).
  upload: a curl or wget sending a file or body to a literal host outside the team's own,
    directly or through a proxy, as bin/lib/outbound.py decides each command (its header says
    which flags and hosts); a host held in a variable is not seen.
  force-push, for a session with a role (a worker or the assistant; a gate agent has none, and
    never had the deny rules this row took over): git, past its own options, running push with a
    long option that names --force, --force-with-lease or --force-if-includes by a prefix of three
    letters or more, f among a short cluster's flags before -o's value (-f, -uf), or a refspec
    starting with + (after a -- too). Reason: it rewrites what others pushed. Its allowed way:
    push without forcing, or start a fresh local branch from the moved remote one.
  cd-secrets, for a session with a role: cd or pushd whose first operand, as written, holds
    .config/agent-team, or for a worker .claude/channels, or for the assistant whose last
    component is discord or discord-assistant. Reason: they hold the team's keys and the Discord
    bot's files. Each read command by command, never across a call's other commands, as the deny
    rules they replace in settings/worker.json and assistant.settings.json did (the coordinator,
    which runs no command-guard, keeps its own).
  The broker row, bin/lib/broker_rules.py's broker-write (its header holds its wording), for a
    topic, planner or reviewer session and every call of a lead's session (AGENT_TEAM_SETUP lead)
    alone, whose shell the kernel write-confines: a call asking a broker outside that confinement to
    write the host (systemd-run, systemctl's start and
    unit-file writes, a D-Bus call naming systemd, a docker run, create or compose run mounting a
    host path, a docker volume create binding one, a docker cp to one), before docker-run so a host
    mount is refused as a broker's write. Reason: a broker outside this session's confinement would
    write the host for it (<the form>); it names no allowed way.
  docker-run, for a planner, builder, reviewer or topic session alone (a gate agent, the assistant
    and an ops session pass): docker, past its global options (-H, --host, -c, --context, --config,
    -l, --log-level and the --tls options with a value, joined or next; -D, --debug, --tls and
    --tlsverify alone), running run or create, or container run or container create, but with
    --help as the first word after it. Reason: a container started by hand outlives the session
    with its volumes, and the reaper never removes it. Its allowed way, but for a topic session,
    whose settings deny team-stack up too, so its refusal names none: start the worktree's stack
    with team-stack up, or run the project's own script for a one-off server.
  git-credential, for a planner, builder, reviewer or topic session alone: git, past its own
    options, running credential. Reason: a session's GitHub login is its settings'.
  team-home-git, for the same four: git that may run in the team home (Context's) or a directory
    under it, or that names its --git-dir there. The directories are those a relative delete of
    that command is read from (delete_rules.py's header), taken through each -C in turn; a
    directory or path the guard cannot read is not judged, and with no team home none is. Reason:
    the team's scripts run the team home's git. Its allowed way: read the records' files and
    leave the team home's git to those scripts; for another repository's git, name its directory
    with git -C.
  team-home-write, after team-home-git, which speaks first for the git it refuses, for every
    session but the assistant (a planner, builder, reviewer, ops or topic session, and a gate
    agent, which has no role; the assistant, whose role has it write and commit its own files in
    the team home, passes), while a team home is named (TEAM_HOME from the hook's
    environment and the first line of ~/.config/agent-team/home, relative to HOME unless absolute,
    as bin/lib/team.sh reads that file, both, each that names a directory, resolved): git, past its
    own options, running push, commit, fetch, merge, pull, update-ref or reset in or at the team
    home: its directory (in a plain sequence, the cwd and each cd or pushd before it in order, as
    the delete rows read it; else the cwd and any cd or pushd target anywhere in the call; then
    each of git's own -C in turn), its --git-dir or --work-tree, or a GIT_DIR or GIT_WORK_TREE
    assigned before it (a plain env's too), at or under the team home; or git push whose
    repository (its first operand, or without one its --repo, as git takes them, its variables
    read) is a path, a file:// URL's too, at or under it. Closed by default, by Daniel's decision,
    it also refuses a git push it cannot read plainly, wherever it runs: one with an option outside
    its plain list (an abbreviation, --receive-pack or --exec, a cluster holding -o) or a
    repository the guard cannot read or reads as empty or as an option. An env before git is
    env-unread's. An absolute path is judged after a -C the guard cannot read. Reason: the team
    home's records change only through the team's own scripts, which run git there in their own
    processes, never in a Bash call's text, and the assistant's own commits. Its allowed way,
    chosen for the command it refuses, the first in the walk's order: for a git push it cannot read
    plainly, write it plainly (HOME_WRITE_WAY); for one it reads in or into the team home, none. A
    path the guard cannot read in git's -C, --git-dir, --work-tree or a cd (a substitution, a
    variable the call leaves unread, a relative path after a -C it cannot read) is not judged, nor
    git's alias of one of those commands, a remote named for the team home's path, a GIT_DIR
    exported by an earlier command, or another command that changes its refs.
  gate-delete, after team-home-write, which speaks first for the git push it cannot read plainly,
    for a worker (a session with a role but the assistant, which, like a gate agent, never had the
    deny rules this row took over): a git push the walk finds, past git's own options, with a word
    after push that is not plain, up to and with its remote word, or anywhere when no operand names
    the remote, whatever the remote; or whose remote holds no-mistakes (the gate's remote, or its
    mirror's path) and which is not in the gate's plain form. The remote word is the one that names
    the repository, as team-home-write reads it (the first operand, or without one --repo's value).
    The words before it must be plain, and with no operand all of them, since the shell splits an
    unquoted variable or substitution into words, which may name another remote and a :refspec; so
    a bare git push and git push -u origin HEAD pass. A push with an option outside that reading's
    plain list is refused. A plain word is written of letters, digits and _ . / : , @ % + = -
    alone (PLAIN_WORD), as the walk reads it wherever it stands in the call (plain_words): no
    quote, escape, expansion, glob or tilde, and no word the call also writes quoted. The gate's
    plain form: git [-C <dir>] push [-u] no-mistakes <branch> or HEAD:<branch>, <branch> with no :
    and no leading - or +, each word after push plain, with no wrapper (a shell's -c string among
    them) and no assignment before git. The row reads no other spelling of it (ADR 0013). Reason:
    a :refspec there deletes a branch, and no deny rule can say so, since Claude Code reads a rule
    ending in :* after another * literally and warns of a :* anywhere else. Its allowed way: write
    the push plainly (GATE_DELETE_WAY). git push's deleting flags on that remote are
    settings/worker.json's deny rules.
    Limits until step 8's team-guard (ADR 0014), not seen: a push the walk does not find (a git
    alias for push, a subcommand held in a variable); words the shell splits out of git's own -C
    value or another option before push (git -C $d push, d holding a push of its own); a remote
    and a :refspec git's config names (git -c remote.pushDefault=no-mistakes
    -c remote.no-mistakes.push=:<branch> push); a remote a wrapper appends or substitutes
    (xargs git push, xargs -I R git push R); and another remote's name or path that leads to the
    gate's mirror.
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
  decode-unread, for every session but the assistant, a call row: a base64 decoder outside a plain
    call, behind another command, run by xargs or parallel, or piped into anything but a plain
    reader, whatever it decodes to, since the guard decodes nothing. A plain call holds only ASCII
    letters and digits, _ . / : , @ % + = -, blanks, newlines and | ; & < > (PLAIN_CHARACTERS: no
    quote, backslash, $, backtick, parenthesis, brace, bracket, glob, ~, !, # or ^); each run of <
    in it is one long or three (a here-string), never a heredoc's; read_command reads in it no
    heredoc and no pipeline in a group or a compound command; and no word of it, as WORD finds
    words, is one of Bash's reserved words, alias, hash, enable or trap (UNPLAIN_WORDS), or holds
    PATH. That list is closed: Bash finds what a bare name runs by alias, reserved word, function,
    builtin, hash table and PATH, and a function needs ( or {, which no plain call holds; a reserved
    word would let a compound command or a coproc stand in it, and trap runs its action around other
    commands. So in a plain call every word the shell itself runs stands in the text as it runs (not
    what a wrapper builds, as env -S or xargs does, which the walk reads below), and a decoder's
    output leaves its command only through its pipeline's later segments, its own redirections and
    the call's output. A plain call is judged segment by segment, each read once by the walk's
    reader with its redirections and their targets left out (so >cat bash is no reader, and base64
    2>-- -d decodes): one whose words decode heads its command, and is refused when a later segment
    of its pipeline is empty or its first word, as written, is no plain reader (so no path,
    assignment or wrapper before one): cat, head, tail, xxd, od, hexdump, wc, grep, jq, cmp, file,
    strings or a checksum tool (cksum, sum, md5sum, b2sum, shasum and the sha*sum ones); no pager is
    one, since less runs the program a LESSOPEN names. Any other segment is refused when a run of
    its words from its second on decodes (timeout 5 base64 -d, sudo base64 -d, echo base64 -d | tee
    notes.txt), and else when a word after an xargs or a parallel in it, by any path, is a decoder's
    program (base64, gbase64, basenc or openssl, by any path), or python with -m base64, whatever
    options follow it, since such a command may give the program its options at run time and the
    guard does not read which word it runs (echo -d f | xargs base64); a cost of this rule, a
    mention of such a name after one is refused too, an encode, a search or another openssl command
    among them (ls | xargs base64, xargs grep base64, which parallel openssl, xargs openssl x509).
    Then a plain call is refused when its walk finds a decoder anywhere but at a segment's head, a
    command reached directly with no wrapper whose words decode from their first (a string env -S
    runs, behind xargs too), or a decoder's program after an xargs or a parallel. A call that is not
    plain is refused when the walk finds a decoder in it, as a run of a command's words (its
    wrappers' words, then its own) from some word on, or a decoder's program after an xargs or a
    parallel among those words, wherever the walk reads one (a group, a compound command, a
    substitution, a string a shell, eval or trap runs, a find -exec, a heredoc's body), or, when the
    call holds a backslash-newline, in the walk of its text with each dropped, as Bash drops them;
    one in which the walk finds none passes. A decoder: base64 or gbase64, by any path, with, before
    any --, -d, -D, a short cluster holding either before a letter that takes a value (-w, -b, -o;
    -id and -idw0 among them) or a prefix of --decode; basenc with the same, whatever its encoding;
    openssl base64, or any openssl command with -a or -base64, with -d, each spelled with one dash
    or two; busybox base64 alike; and python's -m base64, the -m a word of its own, ending a cluster
    (-Im base64) or joined to its module (-mbase64), with -d, -D, -u or a prefix of --decode. A
    decode to a file that this call or a later one runs passes, a limit of this rule, as a script
    an earlier call or the Write tool wrote does. Its where names the line the refused segment
    starts on, or the line holding the walked command with the decoder or the program, in a plain
    call or not, or none when only the walk with backslash-newlines dropped finds it. Reasons, as
    they print: "a base64 decoder piped into what is no plain reader (<the decoder's words> into
    <the segment as written>): the guard does not read the decoded text, so it cannot judge what
    that runs"; "a base64 decoder run behind another command (<the segment as written, or the walked
    command's words, its wrappers' first>): the guard passes a decoder only at the head of its own
    command, since it does not read the decoded text"; "a base64 decoder's program run by xargs or
    parallel (<the words from the xargs or parallel on>), which may give it options the call does
    not write: the guard passes a decoder only with its options written in the call, since it does
    not read the decoded text"; and "a base64 decoder (<the decoder's words>) in a call not written
    in plain words: the guard does not read the decoded text, so it passes a decoder only in a call
    it reads whole, with no quote, $, backslash, backtick, bracket, brace, parenthesis, glob, ~, !,
    ^, comment, character outside ASCII, heredoc, shell keyword, alias, hash, enable, trap or PATH".
    Its allowed way: "decode in a call of its own, in plain words, with the decoder at the head of
    its command, its options written in the call, not given by xargs or parallel, and its output
    into a file or a plain reader (base64 -d in.b64 > .scratch/out, then read that file; or base64
    -d in.b64 | head), writing encoded text you hold in a variable or a quoted string to a file
    first; search for a decoder's name, or encode, without xargs or parallel (git grep -l base64;
    base64 a.bin > a.b64); a file of a GitHub repository needs no decoder: gh api -H "Accept:
    application/vnd.github.raw" repos/<owner>/<repo>/contents/<path>".
  login-emptied, after each row above, so each speaks first: any other command behind an emptied
    environment, as environment-emptied reads one: it would run with no GH_CONFIG_DIR, so gh and
    git in it, directly or through any program or script, answer as the machine's own login.
    Reason: a session's GitHub login is its settings', as for the login rows.
  env-unread, so each row above speaks first for what runs behind the env it refuses, for
    every session but the assistant: an env, git or not, by any path and wherever the walk finds
    it, in any form but its plain one (Daniel's decision): env, then any number of plain
    assignments (PLAIN_ASSIGNMENT: a shell name, =, and a value of letters, digits and
    _ . / : , @ % + = - alone), then, when it runs one, a plain command word (PLAIN_WORD, no leading
    - and no =), each written as the walk reads it wherever the same word stands in the call
    (plain_words: no quote, backslash, expansion or brace). Any option, a quoted, escaped or
    expanded word, and anything else is refused; env alone, or with assignments and no command,
    runs nothing and passes. A plain env whose last word ends a shell's one-line string (bash -c
    'env A=1 ls') is refused, since the walk reads the rest of that line too, the string's closing
    quote on its last word. Reason: the guard reads env only in its plain form, since the shell and
    env's own options may turn other words into others. Its allowed way: write env plainly, or do
    without it (ENV_UNREAD_WAY).
  heredoc-early-end, last, so every row above speaks first, for every session, a call row: a
    call of more than one line that opens a heredoc whose word stands alone on more than one of
    its lines (after leading tabs, for <<-). The first such line ends the heredoc, so a text that
    holds one, as a test's own heredoc with the same word, ends it early and Bash runs the rest as
    commands. It reads no meaning into the call: two heredocs that share a word are refused too,
    and so is a << in a quote, a comment or a body whose word stands alone twice. A word holding a
    quote or a backslash that is not 'WORD', "WORD" or \\WORD, WORD being letters, digits and
    _ . - alone, is refused unread, however often it stands. The hook sends a call of more than
    one line with a heredoc's << to Python whatever words it holds, so every row reads it. Not
    seen: an end line that holds more than the word, as WORD) does in a $( ) and WORD' does where
    a quoted string ends on it; a word that holds a backtick or a (, read only up to it; a << that
    a backslash-newline splits; a heredoc in a string whose \\n escapes spell its lines.
    Reason: a heredoc that may end before its writer means it to (HEREDOC_REASON). Its allowed way:
    a word of its own for each heredoc of the call, or the Edit or Write tool, and for a search for
    a <<, a pattern that does not spell it (HEREDOC_WAY).
Each row is given the call's context (Context): the command's text, the hook input's cwd, the
worktree, the job tmp, the roots, the kept paths, the role and the team home, each read on a
row's first use of it; only the team-home-git, team-home-write, kill and delete rows read the
process table or a file for it (team-home-write ~/.config/agent-team/home and each path it judges,
resolved, only for a call by any session but the assistant that runs one of its git commands), so
a call with no git, kill or delete in it reads neither.
A row reads every command the walk yields, a shell's script file and a sourced one among them (a
file named team-worker that bash runs is team-worker), and for a call with a backslash-newline every
command of the walk of its text with each dropped, read in that text's context, but for
redirection-unread, repo-create, assistant-browser-env and heredoc-early-end, which read the call's
text alone, the upload and delete rows, which read no file's name as curl or rm, and decode-unread,
which reads a plain call by its segments' own words and by its walk.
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
Not seen: a name built by a substitution or held in a variable; a function of one's own, a script
of one's own written by an earlier call or the Write tool (one this call writes and runs is read),
or a copy or link of a guarded one; a string another interpreter runs (python3 -c, node -e,
perl -e, a require of the capture script); a file a shell reads on stdin (cat x | bash); a text
decoded by anything but base64, gbase64, basenc, python's -m base64 or an openssl command with
base64, -a or -base64 (xxd -r, gunzip); a decoder's output written to a file (> x.sh, -o, -out)
that this call or a later one runs, as a script an earlier call or the Write tool wrote is; a
decoder's name held in a variable or an alias (b=base64; $b -d); a plain reader replaced by a file
of one's own (a script named cat on a PATH an earlier call set); what command_text.commands does not
walk (its header lists it: ssh's remote command, nsenter, chroot, unshare, systemd-run, tmux
send-keys, git rebase's --exec, and Bash 5.3's ${ cmd; } and ${| cmd; } in an unquoted heredoc's
body or in arithmetic); each under an emptied environment too, so a team script one of those runs
there goes unseen. Of a kill or a delete, not seen: one in a script file written by an earlier call
or the Write tool, a package script (npm run, make), systemctl, launchctl, docker kill or docker rm,
ssh's remote command, a single file's rm, git clean (which the worker settings deny); of a delete, a
link or a move the same command makes before it (ln -s /tmp l && rm -rf l/x). Nor, of a kill or a
delete, the four families of spellings chosen to hide one: a name or option built at run time; a
shell option or variable that changes what a path means; a program's own decoding of what it runs;
and an interpreter's own delete or kill (python3 -c "os.kill(...)", perl -e 'unlink ...'). Some of
those the rows read still, but none is promised. Of the assistant's browser, not seen until step
8's team-guard (ADR 0014): a page's own navigation after a click, a page script's fetch, a CDP
client of the assistant's own bridge port, chrome-devtools-mcp run by another name,
chrome-devtools-axi run through npx or node, or in a string env -S splits by its own rules, a link
inside its files folder, a HOME changed earlier in the call, and a variable's name built at run
time.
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
    ASSIGNMENT, DIRECT, WORD, _segment_commands, call_commands, command_name, commands, from_wrappers, has_blank,
    heads, heads_behind, leads, plain_words, read_command, short_cluster,
)
import broker_rules  # noqa: E402
import delete_rules  # noqa: E402
import fence_rules  # noqa: E402
import kill_rules  # noqa: E402
import outbound  # noqa: E402

ROLE_VARIABLES = ("AGENT_TEAM_ROLE", "AGENT_TEAM_TASK", "AGENT_TEAM_SETUP")
# The names that choose a session's GitHub login, bin/lib/github-login.sh's LOGIN_VARIABLES.
LOGIN_VARIABLES = ("GH_CONFIG_DIR", "GH_TOKEN", "GITHUB_TOKEN")
# The ledger's test seams: the teamd bash runs (bin/lib/teamd.sh) and teamd's lifecycle_from.
SEAM_VARIABLES = ("TEAM_TEAMD", "TEAM_LIFECYCLE_FROM")
DECLARERS = frozenset("export declare typeset local readonly let read mapfile readarray".split())
# What runs a script by its path, with its options before it.
INTERPRETERS = frozenset(("node", "deno", "bun", "npx", "source", "."))
COORDINATOR = frozenset(("team-run-approved",))
# The team launcher's (bin/team's) commands of the coordinator, by its first word.
TEAM_COORDINATOR = frozenset(("ask", "answer", "inbox"))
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
    own as a tuple, its reason and its allowed way (None: the refusal names none); and whether it
    is a call row, whose test takes the call's context alone, once per call, and refuses by
    returning its reason and the refusal's second line (None: none), with the row's allowed way."""

    id: str
    test: Callable
    reason: str | None
    allowed: str | None = None
    call: bool = False


# A session id's first 8 characters, which name a background session's job directory.
JOB_ID = re.compile(r"[A-Za-z0-9-]{8}")

# The agent type of a lead's helper, as the hook's input names it.
LEAD_HELPER = "lead:helper"


class Context:
    """The call's context, each part read on a row's first use of it, so only a call with a kill, a
    recursive delete or git in it reads the process table or the file system: the command's text;
    cwd, the hook input's, resolved; the worktree, CLAUDE_PROJECT_DIR when it is a directory, else
    the git top level of cwd; the job tmp, $CLAUDE_JOB_DIR/tmp when it is a directory, else
    ~/.claude/jobs/<the session id's first 8 characters>/tmp when that is one; the roots, those of
    the two that exist, resolved; the kept paths, each root and the worktree's .scratch/task; the
    role, AGENT_TEAM_ROLE, empty in a gate agent; the setup, AGENT_TEAM_SETUP, lead in a lead's
    session; whether the call is that lead's own (lead_own); the team home, TEAM_HOME, which the
    hook passes, resolved when it is a directory, which the team-home-git row reads; and the
    commands the call runs (walked), call_commands' walk of the text, which refusal and the
    decode-unread row read; and joined, the context of the same call with each backslash-newline of
    its text dropped, as Bash drops them, whose walk and readings refusal and the decode-unread row
    read too. The assistant's session is read the same way, so its worktree is its directory, the
    team home."""

    def __init__(self, call, environ=None):
        self.call = call
        self.environ = os.environ if environ is None else environ
        self.text = call["tool_input"]["command"]

    @functools.cached_property
    def walked(self):
        return call_commands(self.text)

    @functools.cached_property
    def joined(self):
        return self.with_text(self.text.replace("\\\n", ""))

    def with_text(self, text):
        """The context of the same call and environment with text as its command."""
        call = dict(self.call, tool_input=dict(self.call["tool_input"], command=text))
        return Context(call, self.environ)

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
    def setup(self):
        return self.environ.get("AGENT_TEAM_SETUP", "")

    @functools.cached_property
    def lead_own(self):
        """Whether the call is a lead's session's and no helper's: a helper's names its agent_id and
        the agent_type lead:helper, and any other subagent's is held as the lead's."""
        helper = self.call.get("agent_id") and self.call.get("agent_type") == LEAD_HELPER
        return self.setup == broker_rules.LEAD_SETUP and not helper

    @functools.cached_property
    def team_home(self):
        home = self.environ.get("TEAM_HOME")
        return os.path.realpath(home) if home and os.path.isdir(home) else None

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


def _team_lease_take(args):
    """team lease's take by Daniel's word alone: --steal or --accept-ledger among its words."""
    return args[:1] == ["lease"] and any(word in ("--steal", "--accept-ledger") for word in _before_end(args))


def _lease_steal(command, context):
    return _named({"team-resume"}, _steal)(command, context) or _named({"team"}, _team_lease_take)(command, context)


def _thread(args):
    return bool(args) and (TASK_ID.fullmatch(args[0]) is not None or args[0] == "archive")


# The first words the library answers with the calling script's header before the script does
# anything.
HELP = ("--help", "-h")


def _coordinator_read(args):
    """Whether the words after one of the coordinator's commands are a read the assistant may run:
    a first --help or -h."""
    return bool(args) and args[0] in HELP


def _team_help(args):
    """Whether a help word stands before the -- of the team launcher's words, which team answers
    without acting."""
    return any(word in HELP or word.startswith("--help=") for word in _before_end(args))


COORDINATOR_REASON = (
    "the coordinator's commands (team ask, team answer, team inbox, team-thread T<n>, team-thread archive and"
    " team-run-approved)"
)
INBOX_WAY = "team inbox alone, or with --json, --lines or --item <n> and no other word, each written out in the call"


def _coordinator(command, context):
    """A run of one of the coordinator's commands, but the assistant's reads of them; the
    assistant's refused team inbox names the forms that pass."""
    reads = context is not None and context.role == "assistant"
    for words, behind in heads_behind(command):
        if not words:
            continue
        name, args = command_name(words[0]), list(words[1:])
        if name in COORDINATOR and not (reads and _coordinator_read(args)):
            return True
        if name == "team" and args[:1] and args[0] in TEAM_COORDINATOR and not (reads and _team_help(args)):
            if not reads or args[0] != "inbox":
                return True
            if not fence_rules.inbox_reads(args[1:], behind):
                return COORDINATOR_REASON, INBOX_WAY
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
    "team-quota": ("usage",),
    "team-secrets": ("restore", "save"),
    "team-stack": ("down", "seed", "stop", "up"),
    "team-timers": ("disable", "enable", "run"),
}
# The team launcher's (bin/team's) acts of the coordinator, by its first word: the words after it
# that act. team answers a help word anywhere before a -- itself, before it acts.
ASSISTANT_TEAM_ACTS = {"lease": ("take", "renew", "release")}
ACTS_REASON = (
    "the coordinator's acts, which an assistant session never runs ({}); its --help and a read of its file pass"
)


def _team_act(args):
    """The team launcher's act among args, as "team <first word> <act>", or None: none of
    ASSISTANT_TEAM_ACTS's, or a help word before the -- (which team answers without acting)."""
    words = _before_end(args)
    if any(word in HELP or word.startswith("--help=") for word in words):
        return None
    acting = next((word for word in words[1:] if word in ASSISTANT_TEAM_ACTS.get(words[0] if words else "", ())), None)
    return None if acting is None else f"team {words[0]} {acting}"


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
        if name == "team":
            acting = _team_act(args)
            if acting is not None:
                return ACTS_REASON.format(acting)
            continue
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
# GraphQL's operation keywords that write or stream, as whole names (case-sensitive, as GraphQL's
# are).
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
LEAD_REASON = "the lead has no GitHub login ({})"
LEAD_WAY = "have a helper do it"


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


# What the coordinator's settings deny for a new repository (Daniel's decision), and gh-axi api's
# same endpoints besides: gh or gh-axi as a word of its own, then repo and create or fork, or api
# and, anywhere after it, an endpoint or a mutation that makes one; each named in a refusal by the
# words it matched, as gh repo create or gh-axi api naming orgs/*/repos. The hook's fast path sends
# a call to Python on the same pattern (bin/hooks/command-guard's repo_words).
REPO_CREATE_CALL = re.compile(
    r"(?<![0-9A-Za-z_.-])(gh(?:-axi)?)[ \t]+(?:repo[ \t]+(create|fork)|api.*?(user/repos|orgs/.*?/repos|/generate"
    r"|/forks|createRepository|cloneTemplateRepository|forkRepository))",
    re.DOTALL,
)
REPO_CREATE_REASON = "a new repository, which the team makes only by bin/team-repo-create on Daniel's own word ({})"
REPO_CREATE_WAY = (
    "read a repository by gh repo view or gh api repos/<owner>/<repo>, and to search text that names one of these,"
    " write a pattern that does not spell it; a new repository is Daniel's word, through bin/team-repo-create"
)


def _unquoted(text):
    """The call's text as the hook's fast path reads it too: its line continuations, the $ of each
    $"...", its quotes and its backslashes removed."""
    text = text.replace("\\\n", "").replace('$"', '"')
    return re.sub(r"['\"\\]", "", text)


def _repo_create(context):
    """For every session, a call row: the first match of REPO_CREATE_CALL in the call's text as
    written, else in it unquoted (_unquoted), naming the words it matched and, for a match as written, the line it starts on; (reason, where) or None. It reads
    nothing else: no walk, quote, heredoc, option or method, so a mention is refused too."""
    if context is None:
        return None
    text = context.text
    for reading in (text, _unquoted(text)):
        if found := REPO_CREATE_CALL.search(reading):
            name, maker, named = found.groups()
            what = f"{name} repo {maker}" if maker else f"{name} api naming {'orgs/*/repos' if named.startswith('orgs/') else named}"
            where = where_at(_line_number(text, found.start()), text) if reading is text else None
            return REPO_CREATE_REASON.format(what), where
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


def _lead_services(command, context):
    """A lead's own gh, gh-axi or git push, the reason naming which.

    An exception Daniel approved to the review rule on guard rows: it reads only the program names
    the walk finds written out, so it misses one held in a variable, run by a script or named by a
    git alias. A call it misses meets a second lock: in the lead's shell GH_TOKEN is a word that is
    no token, which gh and its credential helper take before any login, unless the call clears it."""
    if context is None or not context.lead_own:
        return None
    for words in heads(command):
        name = command_name(words[0]) if words else None
        if name in GITHUB_CLIS:
            return LEAD_REASON.format(name)
        if _git_push(words) is not None:
            return LEAD_REASON.format("git push")
    return None


BROWSER_ENV_REASON = "a call naming a chrome-devtools-axi variable in neither of its two plain forms"
BROWSER_ENV_WAY = (
    "CHROME_DEVTOOLS_AXI_HEADED=1 right before chrome-devtools-axi, for a visible window, or printenv and the one"
    " name, to read it"
)
# The two plain forms a call may name one of the client's variables in, told by the characters
# around them, in quoted text and a heredoc's body too: at the call's start or after a newline or an
# operator, but an escaped one or a redirection's.
BROWSER_ENV_FORMS = re.compile(
    r"(?:\A|(?<![\\<>])[\n;&|(])[ \t]*(?:CHROME_DEVTOOLS_AXI_HEADED=1[ \t]+chrome-devtools-axi(?![^\s;&|)])"
    r"|printenv[ \t]+CHROME_DEVTOOLS_AXI_[A-Z_]+(?=[ \t]*(?:[\n;&|)]|\Z)))"
)
BROWSER_REASON = "a chrome-devtools-axi call in none of the plain forms the assistant's browser takes"
BROWSER_FOLDER = ".local/state/agent-team/assistant-files"
BROWSER_WAY = (
    "chrome-devtools-axi, its subcommand and its words written out in the call, not run by xargs or parallel, with"
    " no assignment before it but CHROME_DEVTOOLS_AXI_HEADED=1: open or newpage with one http:// or https:// address;"
    " screenshot, heap, perf-start, perf-stop, lighthouse --output-dir or network-get <id> with each file it writes"
    f" named as ~/{BROWSER_FOLDER}/<name>, unquoted, or by the home directory's own path; a subcommand that"
    " opens no address and writes no file, such as snapshot, click or stop; a listed subcommand's"
    " --help; or no word but --help or a version flag"
)
# The client's subcommands the assistant runs. Those that open an address, each with its flags:
BROWSER_OPEN = {"open": ("--full",), "newpage": ("--background", "--full", "--no-snapshot")}
BROWSER_ADDRESS = re.compile(r"https?://[^$`]*", re.IGNORECASE)
# those that write a file, each with the words it takes after its name, joined by one blank, where
# FILE is a name straight under BROWSER_FOLDER and VALUE a plain word (lighthouse with no
# --output-dir writes its reports elsewhere):
BROWSER_FILE_FORMS = {
    "screenshot": r"(?:OPTION)* FILE(?:OPTION)*".replace("OPTION", " --full-page| --uid VALUE| --format VALUE"),
    "heap": r" FILE",
    "perf-start": r"(?: --no-reload| --no-auto-stop| --file FILE)*",
    "perf-stop": r"(?: --file FILE)?",
    "lighthouse": r"(?=.* --output-dir )(?: --device VALUE| --mode VALUE| --output-dir FILE)+",
    "network-get": r" [0-9]+(?: --response-file FILE| --request-file FILE)*",
}
BROWSER_NAME = r"/[A-Za-z0-9_][A-Za-z0-9_.-]*"
BROWSER_VALUE = r"[A-Za-z0-9@][A-Za-z0-9@:_.-]*"
# and those that do neither.
BROWSER_FREE = frozenset(
    """snapshot click fill type press scroll back reload wait eval hover drag fillform dialog pages selectpage
    closepage resize emulate console console-get network perf-insight start stop""".split()
)


def _browser_env(context):
    """The assistant's call naming one of the client's variables, but in BROWSER_ENV_FORMS, in its
    text as written or unquoted (_unquoted)."""
    if context is None or context.role != "assistant":
        return None
    for text in (context.text, _unquoted(context.text)):
        if "CHROME_DEVTOOLS_AXI_" in BROWSER_ENV_FORMS.sub(" ", text):
            return BROWSER_ENV_REASON, None
    return None


def _browser_plain(args, context):
    """Whether the words after chrome-devtools-axi are one of the assistant's plain forms."""
    if not args or args in (("--help",), ("-v",), ("-V",), ("--version",)):
        return True
    act, rest = args[0], args[1:]
    if act not in BROWSER_FREE and act not in BROWSER_OPEN and act not in BROWSER_FILE_FORMS:
        return False
    if act in BROWSER_FREE or rest == ("--help",):
        return True
    if act in BROWSER_OPEN:
        addresses = [word for word in rest if word not in BROWSER_OPEN[act]]
        return len(addresses) == 1 and BROWSER_ADDRESS.fullmatch(addresses[0]) is not None
    home = context.environ.get("HOME")
    folder = f"(?:~|{re.escape(home)})" if home else "~"
    file = f"{folder}/{re.escape(BROWSER_FOLDER)}{BROWSER_NAME}"
    parts = {"FILE": file, "VALUE": BROWSER_VALUE}
    form = re.sub("FILE|VALUE", lambda part: parts[part[0]], BROWSER_FILE_FORMS[act])
    written = "".join(f" {word}" for word in rest)
    return re.fullmatch(form, written) is not None and plain_words(context.text).issuperset(rest)


def _browser(command, context):
    """The assistant's chrome-devtools-axi call in none of its plain forms (_browser_plain), or run
    by xargs or parallel, or with an assignment before it but the visible window's."""
    if context is None or context.role != "assistant":
        return False
    return any(
        ARGUMENT_FEEDERS.intersection(behind)
        or any(word != "CHROME_DEVTOOLS_AXI_HEADED=1" for word in command.assignments)
        or not _browser_plain(tuple(words[1:]), context)
        for words, behind in heads_behind(command)
        if words and command_name(words[0]) == "chrome-devtools-axi"
    )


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
GIT_VALUED = frozenset("-C -c --git-dir --work-tree --namespace --config-env --exec-path --attr-source".split())
# git push's long options that force, any of which a prefix of three letters or more names.
FORCES = ("force", "force-with-lease", "force-if-includes")
def _git_call(words):
    """git's options before its subcommand and the words from the subcommand on, when words run
    git, else None."""
    words = list(words)
    if not words or command_name(words[0]) != "git":
        return None
    k = 1
    while k < len(words) and words[k].startswith("-"):
        k += 2 if words[k] in GIT_VALUED else 1
    return words[1:k], words[k:]


def _git_parts(words):
    """git's words read: (each -C directory in order, each --git-dir and --work-tree path, the
    command, its words), or None when the words run no git command."""
    call = _git_call(words)
    if call is None or not call[1]:
        return None
    options, rest = call
    dirs, places, k = [], [], 0
    while k < len(options):
        word = options[k]
        name, joined, value = word.partition("=")
        if word in ("-C", "--git-dir", "--work-tree"):
            if k + 1 < len(options):
                (dirs if word == "-C" else places).append(options[k + 1])
            k += 2
        elif joined and name in ("--git-dir", "--work-tree"):
            places.append(value)
            k += 1
        else:
            k += 2 if word in GIT_VALUED else 1
    return dirs, places, rest[0], list(rest[1:])


def _git_push(words):
    """git push's words after push, when words run git push past git's own options, else None."""
    call = _git_call(words)
    return call[1][1:] if call and call[1][:1] == ["push"] else None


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
HOME_WRITES = frozenset(("push", "commit", "fetch", "merge", "pull", "update-ref", "reset"))
# The plain git push the team-home-write row reads (Daniel's decision): its long options that take
# no value, those that take one joined by = alone, those that take one joined or as the next word,
# its short flags that take none, alone or in a cluster, and -o, alone with its value next. Any
# other option (an abbreviation, --receive-pack or --exec, a cluster holding o) is no plain push.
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
    git takes over --repo, or else its last --repo's value, or None with neither, and the words
    that can name it: those up to and with that operand, or all of them with no operand), or
    (False, None, None) when a word is no plain push option (PUSH_PLAIN)."""
    k, repo, end, operand = 0, None, len(args), None
    while k < len(args):
        word = args[k]
        if word == "--":
            if not operand:
                operand, end = (args[k + 1], k + 2) if k + 1 < len(args) else (None, len(args))
            break
        name, joined, value = word[2:].partition("=")
        if not word.startswith("-"):
            if not operand:
                operand, end = word, k + 1
        elif word.startswith("--") and name in PUSH_VALUED:
            if not joined:
                if k + 1 >= len(args):
                    return False, None, None
                value, k = args[k + 1], k + 1
            repo = value if name == "repo" else repo
        elif word.startswith("--") and not (name in PUSH_PLAIN and (not joined or name in PUSH_JOINED)):
            return False, None, None
        elif word == "-o":
            if k + 1 >= len(args):
                return False, None, None
            k += 1
        elif not word.startswith("--") and (len(word) < 2 or any(flag not in PUSH_FLAGS for flag in word[1:])):
            return False, None, None
        k += 1
    return (True, repo, args) if operand is None else (True, operand, args[:end])


def _home_write(command):
    """Whether the command runs a git push, commit, fetch, merge, pull, update-ref or reset."""
    return any((parts := _git_parts(words)) is not None and parts[2] in HOME_WRITES for words in heads(command))


# The plain form of env, the one env-unread passes (Daniel's decision): its words, each written of
# letters, digits and _ . / : , @ % + = - alone, which the shell neither quotes, expands, splits nor
# globs; its assignments each a shell name, = and such a value; its command no option and no
# assignment.
PLAIN_WORD = re.compile(r"[A-Za-z0-9_./:,@%+=-]+")
PLAIN_ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:,@%+=-]*")


def _plain_env(words, runs, plain):
    """Whether an env's words (its name first) and the first word of what it runs (none when it
    runs nothing) are its plain form: env, plain NAME=value words, then a plain command word, each
    written as the walk reads it wherever it stands in the call (plain, plain_words)."""
    return (
        all(word in plain for word in (*words, *runs))
        and PLAIN_WORD.fullmatch(words[0]) is not None
        and all(PLAIN_ASSIGNMENT.fullmatch(word) for word in words[1:])
        and all(PLAIN_WORD.fullmatch(word) and not word.startswith("-") and "=" not in word for word in runs)
    )


def _env_unread(command, context):
    """Every session's but the assistant's env, git or not, by any path and wherever the walk finds
    it, in any form but its plain one (_plain_env): an option, a quoted or expanded word or
    anything else in its words or its command's place."""
    if context.role == "assistant":
        return False
    for k, wrapper in enumerate(command.wrappers):
        if not wrapper or command_name(wrapper[0]) != "env":
            continue
        runs = command.wrappers[k + 1][:1] if k + 1 < len(command.wrappers) else command.words[:1]
        if not _plain_env(wrapper, runs, plain_words(context.text)):
            return True
    return False


# The gate's remote, and a branch as a plain push there names it: itself or HEAD:<branch>, never
# a :refspec of its own, an option or a +.
GATE_REMOTE = "no-mistakes"
GATE_BRANCH = re.compile(r"(HEAD:)?[A-Za-z0-9_./,@%=][A-Za-z0-9_./,@%+=-]*")


def _gate_form(command, words, args, plain):
    """Whether a push to the gate is in its plain form: git [-C <dir>] push [-u] no-mistakes
    <branch>, nothing before git, and each word after push written as the walk reads it (plain,
    plain_words)."""
    options = _git_call(words)[0]
    operands = args[1:] if args[:1] == ["-u"] else args
    return (
        not command.wrappers
        and not command.assignments
        and words[0] == "git"
        and (not options or (len(options) == 2 and options[0] == "-C"))
        and len(operands) == 2
        and operands[0] == GATE_REMOTE
        and GATE_BRANCH.fullmatch(operands[1]) is not None
        and all(word in plain for word in args)
    )


def _gate_delete(command, context):
    """A worker's git push with a word that is not plain among those that can name its remote, or
    one to the gate's remote or its mirror outside the gate's plain form; the assistant and a gate
    agent, which has no role, never had the deny rules this row took over."""
    if context.role in ("", None, "assistant"):
        return False
    for words in heads(command):
        args = _git_push(words)
        if args is None:
            continue
        readable, repository, naming = _push_repository(args)
        if not readable:
            return True
        plain = plain_words(context.text)
        if any(word not in plain or PLAIN_WORD.fullmatch(word) is None for word in naming):
            return True
        if repository and GATE_REMOTE in repository and not _gate_form(command, words, args, plain):
            return True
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
    """The directories the command may run in, before its own -C: delete_rules.directories' (in a
    plain sequence, from the cwd and each cd before it in order; else the cwd and every cd target
    in the call; else, when a cd cannot be followed, the cwd and each that can be), or the cwd."""
    return delete_rules.directories(context, command) or ([context.cwd] if context.cwd else [])


def _under_team_home(paths, context):
    return any(delete_rules.within(path, home) for path in paths for home in context.team_homes)


def _team_home_write(command, context):
    """A git push, commit, fetch, merge, pull, update-ref or reset run in or at the team home (its
    directory, past each -C, its --git-dir, --work-tree, GIT_DIR or GIT_WORK_TREE), a git push into
    the team home's path, or, closed by default by Daniel's decision, a git push the row cannot read
    plainly (one that is not plain, or whose repository it cannot read or reads as empty or an
    option), by any session but the assistant, the team home's own writer by its role: a worker, a
    topic session and a gate agent, which has no role, are held; team-home-git, before it, speaks
    first for a planner's, builder's, reviewer's or topic session's git run in the team home. An env before git is env-unread's.
    One it reads in or into the team home names no allowed way; one it cannot read names
    HOME_WRITE_WAY."""
    if context.role == "assistant":
        return False
    if not _home_write(command) or not context.team_homes:
        return False
    unread = False
    for words in heads(command):
        parts = _git_parts(words)
        if parts is None or parts[2] not in HOME_WRITES:
            continue
        dirs, places, name, args = parts
        bases = _directories(command, context)
        for directory in dirs:
            bases = _paths(directory, command, context, bases)
        places = places + [
            value for assignment in command.assignments
            for variable, _, value in [assignment.partition("=")] if variable in GIT_PLACES
        ]
        if _under_team_home(bases, context) or any(_under_team_home(_paths(p, command, context, bases), context) for p in places):
            return True
        if name != "push":
            continue
        plain, repository, _ = _push_repository(args)
        values = _expanded(repository, command, context) if repository else []
        # A variable read as nothing or as an option leaves git another repository than the guard's.
        if not plain or (repository and (not values or any(not value or value.startswith("-") for value in values))):
            unread = True
            continue
        local = [path for value in values if (path := _local_path(value)) is not None]
        if _under_team_home(_resolved(local, bases), context):
            return True
    return (True, HOME_WRITE_WAY) if unread else False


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
DOCKER_STARTS = frozenset(("run", "create"))


def _docker_run(command, context):
    """A planner's, builder's, reviewer's or topic session's docker run or create, or docker
    container run or create, past docker's global options; --help first after it passes. A topic's
    refusal names no allowed way, since its settings deny team-stack up too."""
    if context.role not in DOCKER_ROLES:
        return False
    for words in heads(command):
        if not words or command_name(words[0]) != "docker":
            continue
        rest = broker_rules.docker_command(list(words[1:]))
        if rest[:1] == ["container"]:
            rest = broker_rules.docker_command(rest[1:])
        if rest[:1] and rest[0] in DOCKER_STARTS and rest[1:2] != ["--help"]:
            return (True, None) if context.role == "topic" else True
    return False


# A <& or >& whose closing -, past any blanks, is followed at once by anything but a blank, a
# newline or the end of the call.
REDIRECTION_JOINED = re.compile(r"[<>]&[ \t]*-(?![ \t\n]|\Z)")
# A backslash-newline right after a < or >, or a <& or >& and its blanks, or right before a <
# or > with only digits between.
REDIRECTION_SPLIT = re.compile(r"[<>]&?[ \t]*\\\n|\\\n[0-9]*[<>]")


def _redirection_unread(context):
    """For every session, a call row: the first match, in text order, of REDIRECTION_JOINED or
    REDIRECTION_SPLIT in the call's text as written, which the walk's reader does not read as Bash
    does, so no row could judge what the call runs; (REDIRECTION_REASON, the line the match starts
    on) or None. It reads nothing else: no walk, quote or heredoc."""
    if context is None:
        return None
    text = context.text
    matches = [match for match in (REDIRECTION_JOINED.search(text), REDIRECTION_SPLIT.search(text)) if match]
    if not matches:
        return None
    first = min(matches, key=lambda match: match.start())
    return REDIRECTION_REASON, where_at(_line_number(text, first.start()), text)


# A heredoc's opener, not a here-string's <<<: its -, if any, then its word as written, up to a
# blank, an operator or a backtick.
HEREDOC_OPENER = re.compile(r"(?<!<)<<(?!<)(-?)[ \t]*([^ \t\n;&|()<>`]*)")
# The plain quotings of a heredoc's word: 'WORD', "WORD" and \WORD.
HEREDOC_QUOTED = re.compile(r"""'([\w.-]+)'|"([\w.-]+)"|\\([\w.-]+)""")
# A character that may make a heredoc's word another than it is written.
HEREDOC_UNREAD = re.compile(r"""['"\\]""")


def _heredoc_ends_early(context):
    """For every session, a call row: a call of more than one line holding a heredoc's opener
    (HEREDOC_OPENER) whose word stands alone on more than one of its lines (after its leading tabs,
    for <<-), or is quoted or escaped in a way HEREDOC_QUOTED does not hold, so is not read;
    (HEREDOC_REASON, a line naming where) or None. It reads the call's text alone: no walk, quote,
    comment or body, so each << in it is an opener."""
    if context is None:
        return None
    text = context.text
    lines = text.split("\n")
    if len(lines) == 1:
        return None
    for opener in HEREDOC_OPENER.finditer(text):
        tabs, word = opener.groups()
        quoted = HEREDOC_QUOTED.fullmatch(word)
        if quoted:
            word = quoted[quoted.lastindex]
        elif HEREDOC_UNREAD.search(word):
            return HEREDOC_REASON, where_at(_line_number(text, opener.start()), text)
        ends = [n for n, line in enumerate(lines, 1) if (line.lstrip("\t") if tabs else line) == word]
        if word and len(ends) > 1:
            return HEREDOC_REASON, f"The word {word} stands alone on lines {ends[0]} and {ends[1]} of the call."
    return None


# The commands a decoder's output may be piped into: they read it and print, run nothing of it.
# No pager is one: less runs the program a LESSOPEN names, which a call may spell any way.
PLAIN_READERS = frozenset(
    "cat head tail xxd od hexdump wc grep jq cmp file strings cksum sum md5sum b2sum shasum sha1sum sha224sum"
    " sha256sum sha384sum sha512sum".split()
)
# The most characters a refusal quotes of a decoder's words, a segment as written or a run of a
# walked command's words.
DECODER_CHARACTERS = 80
# The programs that decode base64, but for python's module, which _python_base64 reads.
DECODER_PROGRAMS = ("base64", "gbase64", "basenc", "openssl")


def _decodes(name, args, letters="dD"):
    """Whether a decoder's words after its name decode: for openssl, -d with base64 as its command,
    -a or -base64, each spelled with one dash or two; for the others, before any --, a short
    cluster holding one of letters (d or D, and u too for python's module) before a letter that
    takes a value (-w, -b, -o), or a long option that is a prefix of --decode."""
    if name == "openssl":
        options = {re.sub(r"^--(?=.)", "-", arg) for arg in args}
        return "-d" in options and (args[:1] == ["base64"] or bool({"-a", "-base64"} & options))
    for word in args:
        if word == "--":
            return False
        if word.startswith("--"):
            option = word[2:].partition("=")[0]
            if option and "decode".startswith(option):
                return True
        elif word.startswith("-"):
            for letter in word[1:]:
                if letter in letters:
                    return True
                if letter in "wbo":
                    break
    return False


def _python_base64(args):
    """The words after python's -m base64, else None: the first -m in args, a word of its own, the
    last of a short cluster (-Im base64) or with its module joined (-mbase64, -Imbase64), unless a
    letter that takes a value (-c, -W, -X) comes before it in its cluster."""
    for at, word in enumerate(args):
        if not word.startswith("-") or word.startswith("--"):
            continue
        for j, letter in enumerate(word[1:], 1):
            if letter in "cWX":
                break
            if letter == "m":
                if word[j + 1 :]:
                    module, rest = word[j + 1 :], args[at + 1 :]
                else:
                    module, rest = (args[at + 1] if at + 1 < len(args) else ""), args[at + 2 :]
                return list(rest) if module == "base64" else None
    return None


def _decoder(words):
    """Whether a Command's words run a base64 decoder: one of DECODER_PROGRAMS by any path, as
    _decodes reads its words, busybox's among them, and python's -m base64 (_python_base64) with -d,
    -D, -u or a prefix of --decode."""
    if not words:
        return False
    name, args = command_name(words[0]), list(words[1:])
    if name == "busybox" and args:
        name, args = command_name(args[0]), args[1:]
    elif re.fullmatch(r"python[0-9.]*", name):
        rest = _python_base64(args)
        return rest is not None and _decodes("base64", rest, "dDu")
    return name in DECODER_PROGRAMS and _decodes(name, args)


# The commands that run a command with arguments they read at run time, so a decoder's program
# they run may be given its decode option by them.
ARGUMENT_FEEDERS = frozenset(("xargs", "parallel"))


def _fed(words):
    """The words from the first xargs or parallel, by any path, on, when a later word is a
    decoder's program (one of DECODER_PROGRAMS, by any path, or python with -m base64), whatever
    options are written after it, else None: the guard does not read which word such a command
    runs, nor the options it gives."""
    names = [command_name(word) for word in words]
    at = next((i for i, name in enumerate(names) if name in ARGUMENT_FEEDERS), None)
    if at is None:
        return None
    for k in range(at + 1, len(words)):
        if names[k] in DECODER_PROGRAMS or (
            re.fullmatch(r"python[0-9.]*", names[k]) and _python_base64(list(words[k + 1 :])) is not None
        ):
            return list(words[at:])
    return None


def _quoted(text):
    """A decoder's words joined by spaces, a segment as written or a run of a walked command's
    words, as a refusal quotes it, cut to DECODER_CHARACTERS."""
    return text if len(text) <= DECODER_CHARACTERS else text[: DECODER_CHARACTERS - 3] + "..."


# The characters of a plain call: PLAIN_WORD's, a blank, a newline, and the operators | ; & < >.
# So no quote, backslash, $, backtick, parenthesis, brace, bracket, glob, ~, !, # or ^.
PLAIN_CHARACTERS = re.compile(r"[A-Za-z0-9_./:,@%+=\- \t\n|;&<>]*")
# The words that make a call not plain: Bash's reserved words, so no compound command or coproc
# stands in one, and the builtins that change what a bare name runs (alias, hash, enable) or run
# around other commands (trap). A word holding PATH does too.
UNPLAIN_WORDS = frozenset(
    "case coproc do done elif else esac fi for function if in select then time until while alias hash enable"
    " trap".split()
)


def _plain(text):
    """The call's reading when it is written in plain words, else None: only PLAIN_CHARACTERS; each
    run of < one long or three (a here-string), never a heredoc's; no heredoc and no pipeline in a
    group or a compound command as read_command reads it; and no word, as WORD finds words, in
    UNPLAIN_WORDS or holding PATH. In such a call every word the shell itself runs stands in the
    text as it runs (not what a wrapper builds, as env -S or xargs does, which the walk reads), and
    a decoder's output leaves its command only through its pipeline's later segments, its own
    redirections and the call's output."""
    if not PLAIN_CHARACTERS.fullmatch(text):
        return None
    if any(len(run) == 2 or len(run) > 3 for run in re.findall(r"<+", text)):
        return None
    reading = read_command(text)
    if reading.heredocs or any(parent is not None for parent, _ in reading.pipelines):
        return None
    if any(word in UNPLAIN_WORDS or "PATH" in word for word in WORD.findall(text)):
        return None
    return reading


def _segment_words(text, start, end):
    """A plain segment's words as the walk reads them (_segment_commands), its redirections and
    their targets left out, so a target is never read as a command's name or a decoder's word."""
    return [word for command in _segment_commands(text, start, end, {}, {}) for word in command]


def _segment_line(text, start, end):
    """Where a refusal names the segment from start to end: the line its first word stands on
    (where_at), computed only for a refusal."""
    return where_at(_line_number(text, start + len(text[start:end]) - len(text[start:end].lstrip())), text)


def _walked_run(found):
    """Of a walked Command's words, each wrapper's then its own, the first run from some word on
    that decodes (_decoder), as ("decoder", run), else the run _fed finds, as ("fed", run), else
    None."""
    words = [word for wrapper in found.wrappers for word in wrapper] + list(found.words)
    run = next((words[i:] for i in range(len(words)) if _decoder(words[i:])), None)
    if run is not None:
        return "decoder", run
    run = _fed(words)
    return None if run is None else ("fed", run)


def _plain_refusal(text, reading, walked):
    """A plain call's refusal, (reason, where), or None. Each segment is read once, in text order,
    by _segment_words: one whose words decode (_decoder) is a head decoder, refused when a later
    segment of its pipeline has no words or a first word not in PLAIN_READERS as written; any other
    segment is refused when a run of its words from its second on decodes, else when xargs or
    parallel in it runs a decoder's program (_fed). Then the call is refused when its walk finds a
    decoder anywhere but at a segment's head, a command reached directly with no wrapper whose words
    decode from their first, or a decoder's program xargs or parallel runs (_walked_run). A
    segment's refusal names the line it starts on, the walk's the line of its command (where)."""
    for _, segments in reading.pipelines:
        words = [_segment_words(text, start, end) for start, end in segments]
        for s, (start, end) in enumerate(segments):
            if _decoder(words[s]):
                for later, (a, b) in zip(words[s + 1 :], segments[s + 1 :]):
                    if not later or later[0] not in PLAIN_READERS:
                        decoder, segment = _quoted(" ".join(words[s])), _quoted(text[a:b].strip())
                        return DECODE_INTO.format(decoder, segment), _segment_line(text, start, end)
            elif any(_decoder(words[s][i:]) for i in range(1, len(words[s]))):
                return DECODE_BEHIND.format(_quoted(text[start:end].strip())), _segment_line(text, start, end)
            elif (run := _fed(words[s])) is not None:
                return DECODE_FED.format(_quoted(" ".join(run))), _segment_line(text, start, end)
    for found in walked:
        if (walked_run := _walked_run(found)) is None:
            continue
        kind, run = walked_run
        if kind == "fed":
            return DECODE_FED.format(_quoted(" ".join(run))), where(found, text)
        if found.reached != DIRECT or found.wrappers or len(run) != len(found.words):
            words = [word for wrapper in found.wrappers for word in wrapper] + list(found.words)
            return DECODE_BEHIND.format(_quoted(" ".join(words))), where(found, text)
    return None


def _walked_decoder(found):
    """A walked Command's refusal in a call that is not plain: DECODE_UNPLAIN's for a run that
    decodes, DECODE_FED's for one _fed finds (_walked_run), else None."""
    walked_run = _walked_run(found)
    if walked_run is None:
        return None
    kind, run = walked_run
    return (DECODE_FED if kind == "fed" else DECODE_UNPLAIN).format(_quoted(" ".join(run)))


def _decode_unread(context):
    """For every session but the assistant, a call row: a plain call (_plain) is judged by its own
    segments and its walk (_plain_refusal); any other call is refused when the walk finds a decoder,
    or a decoder's program xargs or parallel runs, in it (_walked_decoder), in a command of the
    call's walk, naming that command's line, or, when the call holds a backslash-newline, in one of
    the walk of the text with each dropped, as Bash drops them, naming no line. (reason, where) or
    None."""
    if context is None or context.role == "assistant":
        return None
    text = context.text
    reading = _plain(text)
    if reading is not None:
        return _plain_refusal(text, reading, context.walked)
    for found in context.walked:
        if (reason := _walked_decoder(found)) is not None:
            return reason, where(found, text)
    if "\\\n" in text:
        for found in context.joined.walked:
            if (reason := _walked_decoder(found)) is not None:
                return reason, None
    return None


# The roles the git-credential and team-home-git rows hold, every worker's but an ops session's:
# their git is their project's.
HOME_GIT_ROLES = frozenset(("planner", "builder", "reviewer", "topic"))


def _git_credential(command, context):
    """A planner's, builder's, reviewer's or topic session's git credential, past git's options."""
    if context.role not in HOME_GIT_ROLES:
        return False
    return any((call := _git_call(words)) is not None and call[1][:1] == ["credential"] for words in heads(command))


def _git_paths(word, places, command, context):
    """The paths git reads the word as from each of places, resolved; none for a word the guard
    cannot read."""
    try:
        paths = delete_rules.expand(word, context, command)
    except delete_rules.Unread:
        return []
    return [
        os.path.realpath(os.path.join(at, path))
        for path in paths
        for at in ([""] if path.startswith("/") else places)
    ]


def _in_team_home(options, command, context):
    """Whether git, given these options before its subcommand, may run in the team home or a
    directory under it, or has its --git-dir there: from the command's own directories, through
    each -C in turn, an empty one moving nowhere."""
    moves, git_dirs, args = [], [], iter(options)
    for word in args:
        if word in GIT_VALUED:
            value = next(args, "")
            if word == "-C" and value:
                moves.append(value)
            elif word == "--git-dir":
                git_dirs.append(value)
        elif word.startswith("--git-dir="):
            git_dirs.append(word.partition("=")[2])
    places = delete_rules.directories(context, command)
    for move in moves:
        places = _git_paths(move, places, command, context)
    named = [path for word in git_dirs for path in _git_paths(word, places, command, context)]
    return any(os.path.commonpath((path, context.team_home)) == context.team_home for path in places + named)


def _team_home_git(command, context):
    """A planner's, builder's, reviewer's or topic session's git that runs in the team home, by
    the directory it is run from or its -C, or that names its --git-dir there."""
    if context.role not in HOME_GIT_ROLES:
        return False
    return any(
        (call := _git_call(words)) is not None
        and context.team_home is not None
        and _in_team_home(call[0], command, context)
        for words in heads(command)
    )


FORCE_REASON = (
    "a force push (git push with --force, --force-with-lease, --force-if-includes, -f or a +refspec),"
    " which rewrites what others pushed"
)
FORCE_WAY = (
    "push without forcing; when the remote branch moved under you, start a fresh local branch from it under a new"
    " name and carry your commits over"
)
GATE_DELETE_REASON = (
    "a worker's push passes only with each word up to its remote word plain, every word when no operand names the"
    " remote, and one whose remote holds no-mistakes, the gate's, only in its plain form: a :refspec there deletes a"
    " branch"
)
HOME_WRITE_REASON = (
    "the team home's records change only through the team's own scripts and the assistant (a git push, commit, fetch,"
    " merge, pull, update-ref or reset run in the team home, or a git push into it; a git push the guard cannot read"
    " plainly is refused as one)"
)
ENV_UNREAD_REASON = (
    "the guard reads env only in its plain form, env NAME=value ... <command>, git or not: no option, and no quoted,"
    " escaped or expanded word, which the shell or env's options may turn into another"
)
ENV_UNREAD_WAY = (
    "write env plainly, env NAME=value ... <command>, each word unquoted with no $, backtick, backslash or glob, or"
    " with no env: NAME=\"$value\" <command> for a variable, cd <dir> && <command> or git -C <dir> for a directory"
)
HOME_WRITE_WAY = (
    "write the git push plainly, as git -C <worktree> push <remote> <branch>: no option abbreviated or clustered with"
    " -o, and no variable that may hold an option or nothing"
)
GATE_DELETE_WAY = (
    "write the push plainly, git push [-u] <remote> <branch>, the remote and each word before it plain, unquoted with"
    " no $, backtick, backslash, glob or tilde; to the gate, git [-C <dir>] push [-u] no-mistakes <branch> (or"
    " HEAD:<branch>), each word after push plain, and no wrapper or assignment before git"
)
DOCKER_REASON = (
    "a container started by hand outlives the session with its volumes, and the reaper never removes it"
    " (docker run or docker create)"
)
DOCKER_WAY = (
    "start the worktree's stack with ~/agent-team/bin/team-stack up, or run the project's own script for a one-off"
    " server (Conventioner's scripts/real-mongo-test.sh)"
)
REDIRECTION_REASON = (
    "a redirection written in a shape the guard does not read (a <& or >& whose closing - has a word, a # or an"
    " operator joined after it, or a redirection or its fd number split by a backslash-newline), so it cannot tell"
    " what the call runs"
)
REDIRECTION_WAY = (
    "put a blank, or the end of the line, right after the - that closes an fd (cmd 3>&- ; next), and write each"
    " redirection with its fd number on one line, indenting a continuation line that starts with one (a line ending"
    " in a backslash, then an indented 2>/dev/null); to search for such a shape, write a pattern that does not spell"
    " it; to change a file whose text holds such a shape, use the Edit or Write tool"
)
HEREDOC_REASON = (
    "a heredoc that may end before its writer means it to, after which Bash runs the rest of its text as commands:"
    " the word that ends it stands alone on more than one line of the call, or is spelled in a way the guard does"
    " not read"
)
HEREDOC_WAY = (
    "give each heredoc of the call a word of its own, one that no line of its text holds, written as <<WORD,"
    " <<-WORD, <<'WORD', <<\"WORD\" or <<\\WORD with a blank, an operator or the end of the line right after it;"
    " or write a file's text with the Edit or Write tool; to search for a <<, write a pattern that does not spell it"
    " (<[<])"
)
DECODE_INTO = (
    "a base64 decoder piped into what is no plain reader ({} into {}): the guard does not read the decoded text, so"
    " it cannot judge what that runs"
)
DECODE_BEHIND = (
    "a base64 decoder run behind another command ({}): the guard passes a decoder only at the head of its own"
    " command, since it does not read the decoded text"
)
DECODE_FED = (
    "a base64 decoder's program run by xargs or parallel ({}), which may give it options the call does not write:"
    " the guard passes a decoder only with its options written in the call, since it does not read the decoded text"
)
DECODE_UNPLAIN = (
    "a base64 decoder ({}) in a call not written in plain words: the guard does not read the decoded text, so it"
    " passes a decoder only in a call it reads whole, with no quote, $, backslash, backtick, bracket, brace,"
    " parenthesis, glob, ~, !, ^, comment, character outside ASCII, heredoc, shell keyword, alias, hash, enable,"
    " trap or PATH"
)
DECODE_WAY = (
    "decode in a call of its own, in plain words, with the decoder at the head of its command, its options written in"
    " the call, not given by xargs or parallel, and its output into a file or a plain reader (base64 -d in.b64 >"
    " .scratch/out, then read that file; or base64 -d in.b64 | head), writing encoded text you hold in a variable or"
    " a quoted string to a file first; search for a decoder's name, or encode, without xargs or parallel (git grep -l"
    " base64; base64 a.bin > a.b64); a file of a GitHub repository needs no decoder: gh api -H"
    ' "Accept: application/vnd.github.raw" repos/<owner>/<repo>/contents/<path>'
)
CD_SECRETS = "a cd into ~/.config/agent-team or ~/.claude/channels, which hold the team's keys and the Discord bot's files"
CD_ASSISTANT = "a cd into ~/.config/agent-team or the Discord bot's directories, which hold the team's keys and the bot's files"
HOME_GIT_REASON = (
    "git run in the team home, whose git the team's scripts run (git -C, --git-dir, a cd naming it, or a call run"
    " from there)"
)
HOME_GIT_WAY = (
    "read the records' files, and leave the team home's git to the team's scripts; for another repository's git,"
    " name its directory with git -C"
)
ROLE_REASON = "a worker's role and task are its settings' ({})"
ROLE_WAY = (
    "run the command with no role or task assigned; a command that refuses your role is not yours to run, so"
    " leave it unrun and say so; a test that needs another role sets it in its own code (in agent-team, a bats"
    ' file in the task directory: tests/README.md, "The sandbox")'
)
LOGIN_REASON = "a session's GitHub login is its settings' ({})"
SEAM_REASON = "the ledger's test seams are the tests' and CI's, never a session's ({})"
SEAM_WAY = (
    "run the command with no seam assigned: a script then runs the teamd of its own checkout, which"
    " tests/fold-check builds first when missing or stale; a test that needs a seam sets it in its own code"
)

ROWS = (
    # First, for every call: every row below reads the walk, whose reader does not read these
    # shapes as Bash does.
    Row("redirection-unread", _redirection_unread, REDIRECTION_REASON, REDIRECTION_WAY, call=True),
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
        ROLE_REASON.format("an assignment of AGENT_TEAM_ROLE, AGENT_TEAM_TASK or AGENT_TEAM_SETUP"),
        ROLE_WAY,
    ),
    Row(
        "role-unset",
        _unset(ROLE_VARIABLES),
        ROLE_REASON.format("an unset of AGENT_TEAM_ROLE, AGENT_TEAM_TASK or AGENT_TEAM_SETUP"),
    ),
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
        "seam-assigned",
        _assigned(SEAM_VARIABLES),
        SEAM_REASON.format("an assignment of TEAM_TEAMD or TEAM_LIFECYCLE_FROM"),
        SEAM_WAY,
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
        _lease_steal,
        "a lease steal is Daniel's word, through the coordinator (team lease take --steal or --accept-ledger, or team-resume --steal)",
    ),
    Row(
        "coordinator-commands",
        _coordinator,
        COORDINATOR_REASON,
    ),
    Row("repo-create", _repo_create, None, REPO_CREATE_WAY, call=True),
    Row("assistant-acts", _assistant_act, None),
    Row("assistant-github-write", _github_write, None),
    Row("topic-github-write", _topic_github_write, None),
    Row("lead-services", _lead_services, None, LEAD_WAY),
    Row("assistant-browser-env", _browser_env, None, BROWSER_ENV_WAY, call=True),
    Row("assistant-browser", _browser, BROWSER_REASON, BROWSER_WAY),
    Row("upload", _upload, outbound.REASON),
    Row("force-push", _force_push, FORCE_REASON, FORCE_WAY),
    Row("cd-secrets", _cd_into, None),
) + tuple(Row(id, test, None, allowed) for id, test, allowed in broker_rules.ROWS) + (
    Row("docker-run", _docker_run, DOCKER_REASON, DOCKER_WAY),
    Row("git-credential", _git_credential, LOGIN_REASON.format("git credential")),
    Row("team-home-git", _team_home_git, HOME_GIT_REASON, HOME_GIT_WAY),
    Row("team-home-write", _team_home_write, HOME_WRITE_REASON),
    Row("gate-delete", _gate_delete, GATE_DELETE_REASON, GATE_DELETE_WAY),
) + tuple(Row(id, test, None, allowed) for id, test, allowed in kill_rules.ROWS + delete_rules.ROWS) + (
    Row("decode-unread", _decode_unread, None, DECODE_WAY, call=True),
    # After every more particular row, so a team script, an upload, a kill or a delete behind an
    # emptied environment speaks first.
    Row(
        "login-emptied",
        _behind_emptied(_command_word),
        LOGIN_REASON.format(
            "a command run with its environment emptied, by env -i, env --ignore-environment, env - or exec -c"
        ),
    ),
    # After the rows above, so each speaks first for what runs behind an env it refuses.
    Row("env-unread", _env_unread, ENV_UNREAD_REASON, ENV_UNREAD_WAY),
    # Last, so every row above speaks first.
    Row("heredoc-early-end", _heredoc_ends_early, HEREDOC_REASON, HEREDOC_WAY, call=True),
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
    """The second line of a refusal of a call of more than one line, for the line its command
    stands on (where_at); None for a call of one line, or when no line holds the command."""
    if "\n" not in text.rstrip("\n"):
        return None
    n = _line_of(found, text)
    return None if n is None else where_at(n, text)


def where_at(n, text):
    """The second line of a refusal of a call of more than one line: its line n, and the heredoc
    that ended last before it, with a later line that is its closing line again; None for a call
    of one line."""
    if "\n" not in text.rstrip("\n"):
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


def _asked(row, *args):
    """The row's test on args, an error it raises named by the row's id."""
    try:
        return row.test(*args)
    except Exception as error:  # noqa: BLE001 - named, then refused by the caller
        raise RowError(f"{row.id}: {error_text(error)}") from error


def refusal(command, context=None):
    """The first row, in table order, that refuses the call, with its reason, allowed way and
    second line, or None: a call row is asked once, given the call's context, even when the walk
    yields no command; any other row is asked for each command the text runs, given that and the
    call's context, then, for a text with a backslash-newline, for each command of the walk of the
    text with each dropped, as Bash drops them, given the context of that text, naming no line. The
    text is walked once each way: the context's walks when it is the context's text."""
    own = context is not None and context.text == command
    walked = context.walked if own else call_commands(command)
    joined = joined_walk = None
    for row in ROWS:
        if row.call:
            refused = _asked(row, context)
            if refused:
                return {"rule": row.id, "reason": refused[0], "allowed": row.allowed, "where": refused[1]}
            continue
        for found in walked:
            if refused := _command_refusal(row, found, context):
                return refused | {"where": where(found, command)}
        if "\\\n" not in command:
            continue
        if joined_walk is None:
            text = command.replace("\\\n", "")
            joined = context.joined if own else None if context is None else context.with_text(text)
            joined_walk = joined.walked if joined is not None else call_commands(text)
        for found in joined_walk:
            if refused := _command_refusal(row, found, joined):
                return refused | {"where": None}
    return None


def _command_refusal(row, found, context):
    """A command row's refusal of one walked command, without its where, or None."""
    refused = _asked(row, found, context)
    if not refused:
        return None
    reason, allowed = refused if isinstance(refused, tuple) else (refused, row.allowed)
    reason = reason if isinstance(reason, str) else row.reason
    return {"rule": row.id, "reason": reason, "allowed": allowed}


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
