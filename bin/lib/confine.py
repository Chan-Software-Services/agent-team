#!/usr/bin/env python3
"""Runs a command where the kernel refuses a delete or a rename outside its roots, or a write
outside its write set.

Usage: python3 -I confine.py [--root <dir>]... [--session <file>] [--shell] [--entry shell|prefix]
         -- <command or the shell's arguments>
       python3 -I confine.py --abi

  --root <dir>      a directory under which removing and renaming stay allowed; one that is no
                    directory is refused (exit 3)
  --session <file>  add the roots of a worker's or gate agent's session, read from its session
                    file (below), which bin/lib/confine-session wrote at the launch
  --shell           run the session file's shell, with the words after -- as its arguments,
                    on macOS after --noprofile (below); a usage error without --session
  --entry <form>    set AGENT_TEAM_CONFINE_SHELL=1 (shell) or AGENT_TEAM_CONFINE_PREFIX=1 (prefix)
                    for the command, which shows the load check which form ran; never read here
  --abi             print the kernel's Landlock ABI version, 0 when it has none, and exit

On Linux (macOS is below, under "Seatbelt") it enters a Landlock domain and then runs the command
in its place, so the command, and every process it starts, removes or renames a directory entry
only under a root: the kernel refuses the unlink, rmdir or rename itself, with EACCES or EXDEV,
whatever program asks and however the command was spelled. On Linux nothing here reads the command,
but for the mark that names a call's own write set ("Calls", below), whose command a keeper starts.
This is the remove-only domain, which every session file but one naming a write set (the write
domain, below) and every --root alone gets.
The handled rights are REMOVE_DIR, REMOVE_FILE and REFER only, so reads, writes, creates and
truncations are as before everywhere. REFER is allowed beneath / and all three beneath each root,
so a rename out of a directory outside the roots is refused, into a root too, since it removes
the outside entry, and so is a rename onto an existing entry outside them.
The claim: a confined session's roots are the ones its launcher wrote, and no program of the
session's choosing runs before the domain is entered.
Not held: a broker outside the domain (systemd-run --user, the Docker daemon, ssh); overwriting
or truncating a file's contents, the session file, the session's program bash, this file and a
settings file among them, since this domain handles no write right; a session whose settings no
longer name that program; whatever the command does inside its roots; and signals.
The domain sets no_new_privs, so a setuid program (sudo) gains nothing inside it, and it can
never be left: a confined command that runs this wrapper again only narrows its own roots.

--session's roots come from the file and the file confine-roots beside this one alone: no
variable of the environment names a root, a home directory or the team home, and nothing is
asked of the worktree's own files. The file is one
JSON object, version 1, with the keys task, home, kept, worktree, git_dir, session_tmp, shell
and, once the session has an id, job_tmp; a write domain's file adds writes and env, and role,
which this wrapper never reads, and a lead's calls ("Calls", below). Each root is resolved through
its links:
  - worktree, the session's worktree, never the working directory, so a cd into another
    repository roots nothing there;
  - git_dir, that worktree's common git directory, without which git could not remove its own
    index.lock in a linked worktree. One that is not an absolute path, is a link, no directory
    or another user's, or is, holds or is under a directory of kept is refused (exit 3);
  - job_tmp, when the file names one and it is there; one that is a link, no directory or
    another user's is refused (exit 3);
  - session_tmp, an absolute path, made, mode 700, when missing, which the command gets as
    TMPDIR; one that is a link, no directory or another user's is refused (exit 3);
  - each line of the file confine-roots beside this one, a path that may start with ~/, which
    stands for the file's home. A line naming nothing is skipped. A line that is not an absolute
    path, that names a link or anything but a directory, or that is, holds or is under a
    directory of kept (the team home, ~/.config/agent-team and ~/.claude, as the launcher
    resolved them) is refused (exit 3) naming it, and so is a roots file that cannot be read.
The session file is refused, exit 3, and nothing runs:
  "the session file <file> is a link, no regular file, another user's, or writable by group or
  others"; "cannot read the session file <file>: <error>" (no JSON among them); "the session
  file <file> is not version 1"; "the session file <file> names no <key>" for home, kept,
  worktree, git_dir, session_tmp and shell; "the session file <file> names the shell <path>,
  which is no program"; "the session file <file> names the worktree <path>, which is no
  directory".

The write domain. A session file that names a writes list (bin/lib/confine-session writes one
for a topic, planner, reviewer or lead session, from bin/lib/confine-writes) gets another domain:
the handled rights are the whole write family of ABI 3 (WRITE_FILE, TRUNCATE, REMOVE_DIR,
REMOVE_FILE, MAKE_CHAR, MAKE_DIR, MAKE_REG, MAKE_SOCK, MAKE_FIFO, MAKE_BLOCK, MAKE_SYM and
REFER), never EXECUTE, READ_FILE, READ_DIR or IOCTL_DEV, so reads, runs and devices behave as
before, and the command, and every process it starts, writes, creates, truncates, links, removes or
renames only inside the entries of its write set: the kernel refuses every other with EACCES
("Permission denied") or EXDEV, whatever program asks. Each entry is one object, {kind, path}:
  - dir, a directory of this user's and never a link, which gets every handled right beneath it;
  - file, a regular file or character device and never a link, which gets WRITE_FILE and
    TRUNCATE on itself alone, so it can be written but its directory gains nothing;
  - tree, /proc alone, which gets WRITE_FILE and TRUNCATE beneath it and no create, remove or
    rename (a namespace's uid_map, /proc/self/comm); Landlock resolves /proc/<pid>/cwd and
    /proc/self/fd/<n> to the real path, so it grants nothing beyond procfs itself.
REFER stays allowed beneath /, so a rename between two entries works, and one out of or into the
set is refused by its remove or make right. No --root, no confine-roots line and none of the
session file's worktree, git_dir and job_tmp is added: the write set is all that may change,
removes and renames included, and a --root beside such a session file is refused (exit 3).
Each entry is checked from the session file alone, each path resolved through its links, and
refused (exit 3) naming it, and nothing runs: "the session file <file> names the write path
<path>, which is not an absolute path", "which is a link or no directory of this user's" (a
dir), "which is a link or no regular file or device" (a file), "which is no /proc tree" (a tree),
and "which is, holds or is under <kept dir>"; but two entries may be under a directory of kept,
never be or hold one: the job tmp, exactly <home>/.claude/jobs/<8 hexadecimal characters>/tmp,
and the task's images, exactly <kept[0]>/tasks/<task>/ui, each as resolved. A writes that is no
list of such objects, or an env that is no object of names to strings, is "the session file
<file> names no writes" or "names no env".
Each command of a session file with writes, once a domain is entered, gets
AGENT_TEAM_CONFINE_WRITES=1, AGENT_TEAM_LEDGER_RELAY=<session tmp>/ledger-relay.jsonl, which the
library's ledger_append spools to, and each name and value of the file's env object, an empty
value the empty string, beside TMPDIR; the wrapper's own variables win over an env name of theirs.
Each is set before the domain and is only informational to the command, never a root.
The write domain's claim: a topic, planner, reviewer or lead session changes nothing outside the
write set its launcher wrote, or for a lead's call the one in its call file, though a later program
that runs outside the domain may act on what it changed inside it (below); its session file and its
program bash, under ~/.config/agent-team, are in no set, since no entry may be under a directory of
kept.
Not held: a broker outside the domain, which writes the host for the session wherever it is asked
(systemd-run, the Docker daemon's bind mounts and docker cp, ssh), since connecting to a Unix
socket by path is no Landlock right, and which the command-guard rows refuse instead; signals;
whatever the command does inside its set, which includes the worktree's .git file: the team's
scripts never read it to find the git directory, but take it from the repository's
worktrees/<id>/gitdir record, and a launch, a hand-off, a slot's reuse and a close refuse a
worktree whose .git file names another; a .git file rewritten after such a check and before a
session's git, as by a planner or reviewer still busy in the same worktree when a builder starts
(team-worker stops idle sessions whose work is handed on and waits up to 60 s for a busy one whose
work is handed on, and the next check refuses); and treehouse's pool-wide reads (treehouse status)
of a leased slot whose .git file changed.
The write domain needs ABI 3 (TRUNCATE): on ABI 2 a session file with writes enters the
remove-only domain from the roots above, and stderr says "confine: this kernel's Landlock (ABI
2) cannot hold writes, so this command's writes are held by the text guard alone", once per
session tmp (the marker file .confine-no-writes in it).

Calls. A session file whose calls is true (bin/lib/confine-session writes one for a lead, on Linux
alone) lets one call have a write set of its own, in <the session file's
directory>/calls/<id>.json. The call is named by its mark, "# team-agent <id>", which the guard
that wrote the file adds to the command: it is looked for in every word after --, as that very
text, which Claude Code's quoting leaves as it is, and the last one counts. A call reaches this
wrapper twice, as the prefix's line and inside it as the shell's, and each finds the same mark, so
both enter the same write set and the second does not narrow the first. The mark is trusted: that
no command holds the text "# team-agent" of its own is for the guard to see to. With no mark, a
mark that names no file, or an <id> that is not letters, digits, _ and - alone (a slash or a dot,
say), the command gets the session file's own write set. With calls false or missing, no mark is
looked for.
A call file is a whole session file, with writes and without calls: everything this command gets,
its env too, comes from it and nothing from the session's own, and a refusal names it as the
session file.
A call runs under a keeper, so that whoever wrote the call file can see when all of its processes
have ended. This process takes a shared flock on calls/<id>.lock, which must be there, before it
enters the domain, and starts the keeper, which starts the command. The keeper holds the lock and
adopts every process the command leaves behind (Linux's child subreaper: &, nohup, setsid, a double
fork and a session of its own included), and it ends, letting the lock go, once the last has ended.
So the lock is free for an exclusive flock, asked for without waiting, only when nothing of the call
runs. The keeper holds none of the call's descriptors, so the call's output ends without it. This
process ends as the command ends, by its exit code or its signal, whatever is left running. It
passes TERM, INT, HUP and QUIT on to the command until that has ended. One sent to the call's whole
process group reaches the shell itself too, so a trap of its own that does not end it may run more
than once. When this process is killed, the keeper kills the command. The keeper is in a process
group of its own, so a KILL of the call's group leaves it, and it holds the lock until what outlived
that has ended.
Refused, exit 3, and nothing runs: "the session file <file> names a calls that is neither true nor
false"; "the session file <file> gives a call a write set of its own, which needs Linux"; a call
file that a session file's own refusals, above, would refuse; "the call file <file> names no
writes"; "the call's lock <file> is a link, no regular file, another user's, or writable by group
or others", "cannot read the call's lock <file>: <error>", also for one removed while the call
waited for it, and "cannot take the call's lock <file>: <error>"; "cannot start the call's keeper:
<error>" and "cannot keep what the call leaves behind: <error>". "the call's keeper ended before its
shell" is exit 3 too, but there the command may have run.
Not held: a keeper killed by its pid, which frees the lock while its call's processes run on,
though still in their domain; and what a broker outside the domain runs for the call, which no
keeper adopts.

Seatbelt. macOS has no Landlock, and there a --session command runs unconfined until the switch is
on: the file <home>/.config/agent-team/confine/seatbelt-on, home being the session file's, whose
content is never read. Read on macOS alone and at each command, missing it is off; one that cannot
be looked up is refused (exit 3). It is made once the drill has passed on that Mac, since no CI job
shows what a Mac's kernel refuses. The drill passed on macOS 14.8.9 (arm64): that kernel refused
what each domain says it refuses, a write through a hard link made inside to a file outside and a
remove-only session's move of a file outside among it. With the switch on, the command and every
process it starts run in a Seatbelt profile built from the roots or the write set a domain has on
Linux, by /usr/bin/sandbox-exec -p <profile>, which Apple deprecates and whose profile language it
does not document. Seatbelt reads the last rule that matches, so each profile allows everything,
denies, and then allows again what the set names, each path resolved through its links and quoted:
  - the write domain denies file-write* and allows it beneath each dir, and file-write-data on each
    file and on the devices a Mac's tools write: /dev/fd/<n>, /dev/tty, /dev/zero and
    /dev/dtracehelper. It also denies opening an app (lsopen), Apple Events, and, where that macOS
    knows the rule, a job given to launchd (job-creation) and a write of a user's defaults
    (user-preference-write), each a way to write outside by asking another process;
  - the remove-only domain denies file-write-unlink, which a rename asks for too, and allows it
    beneath each root.
In both a dir or root that no other one holds cannot itself be removed or renamed, as with
Landlock, /bin/ps runs outside the profile, since it is setuid root and a sandboxed process may run
no setuid program (so sudo does not run), and no Mach service is denied, since a denied lookup can
hang its caller. A refused write says "Operation not permitted" (EPERM).
A sandbox cannot be entered twice, so the wrapper asks the kernel, by sandbox_check, whether this
process is in one, and then only runs the command, in the profile it is already in. It reads no
variable for that. A --root or another session file narrows nothing there, and a command some other
sandbox already holds gets no profile of the team's and no notice, though the variables of its
domain, AGENT_TEAM_CONFINE_WRITES and AGENT_TEAM_LEDGER_RELAY among them, are set for it as in the
team's own profile, so they do not say there that its writes are held.
On macOS, with the switch on or off, --shell gives the shell --noprofile before the words, so a
login shell, as Claude Code's shell snapshot is, reads no profile file: macOS's /etc/profile runs
path_helper, which puts /usr/bin, with its bash 3.2 and Apple's git, ahead of the PATH the session
was launched with. The user's own bash login files (~/.bash_profile, ~/.bash_login, ~/.profile,
which an installer may write) are skipped on purpose too: a Mac user's login files are zsh's, and
the team's tool directories reach a command through that PATH (team_tool_path), not through a login
file. So a command there finds first what that PATH finds first. On Linux a login shell reads
them, as the user's bash does.
The command gets the variables of its domain, as on Linux, with the session tmp as
MAC_CHROMIUM_TMPDIR too, which Chrome reads there in place of TMPDIR, and
~/Library/Caches/ms-playwright in place of a PLAYWRIGHT_BROWSERS_PATH the env object names.
Chrome starts each of its processes in a sandbox of its own, which is refused inside this one, and
it exits 1. So the command that enters a write domain's profile also gets --no-sandbox as a word of
CHROME_DEVTOOLS_AXI_CHROME_ARGS, after what that holds, which chrome-devtools-axi's bridge hands
Chrome. What then holds a page that breaks out of Chrome is the profile, as for any command of the
session: the write set and the write domain's denials above, and nothing on reads or the network.
It is added nowhere else: not on Linux, with the switch off, in a remove-only domain, whose profile
lets every file be written, or where some other sandbox holds the command. A command that sets the
variable itself has to name the flag too.
A path holding a control character ("cannot build the Seatbelt profile: the path <path> holds a
control character"), a command word sandbox-exec would read as its option, a system without
sandbox_check or with no /usr/bin/sandbox-exec is refused (exit 3); a profile sandbox-exec cannot
enter ends with its own message and status. In each the command does not run.
Not held, beside what each domain leaves: Docker's daemon, whose socket no profile denies, and a
command some other sandbox already holds.

Where the kernel has no Landlock, or only ABI 1 (no REFER), and on macOS with the switch off or
no --session, the command runs unconfined, and stderr says so: "confine: this machine has no
Landlock (ABI <n>), so this command runs unconfined; the text guard alone holds it", once per
session tmp (the marker file .confine-unconfined in it), and every time when there is no session
tmp.
Any other failure to set up the domain (a rule that cannot be added, no_new_privs, entering the
domain) exits 3 with "confine: <what failed>: <the error>" and never runs the command.

Exit status: the command's own, or for a call with a file of its own the signal that ended it; 2
for a malformed command line; 3 when the domain or a root could not be set up, or a call's keeper
failed; 127 when the command is not found and 126 when it cannot be run; and, where the command
runs through sandbox-exec, sandbox-exec's own when it cannot enter the profile or run the command.

It has no test seam: nothing in its environment changes the system or the ABI it reads or how it
enters the domain. The tests run it through tests/helpers/confine-seams.py, which loads this file
and replaces those reads.
"""
import ctypes
import errno
import fcntl
import json
import os
import re
import resource
import select
import signal
import stat
import sys

# landlock_create_ruleset, landlock_add_rule and landlock_restrict_self, the same numbers on
# x86_64 and arm64.
SYS_CREATE, SYS_ADD_RULE, SYS_RESTRICT = 444, 445, 446
CREATE_VERSION = 1
RULE_PATH_BENEATH = 1
WRITE_FILE, REMOVE_DIR, REMOVE_FILE = 1 << 1, 1 << 4, 1 << 5
MAKE_CHAR, MAKE_DIR, MAKE_REG, MAKE_SOCK, MAKE_FIFO, MAKE_BLOCK, MAKE_SYM = (1 << bit for bit in range(6, 13))
REFER, TRUNCATE = 1 << 13, 1 << 14
REMOVE = REMOVE_DIR | REMOVE_FILE | REFER
# The write family of ABI 3; EXECUTE (1 << 0), READ_FILE (1 << 2), READ_DIR (1 << 3) and
# IOCTL_DEV (1 << 15, ABI 5) are never handled.
WRITES = (WRITE_FILE | TRUNCATE | REMOVE_DIR | REMOVE_FILE | MAKE_CHAR | MAKE_DIR | MAKE_REG | MAKE_SOCK
          | MAKE_FIFO | MAKE_BLOCK | MAKE_SYM | REFER)
FILE_WRITES = WRITE_FILE | TRUNCATE
PR_SET_CHILD_SUBREAPER = 36
PR_SET_NO_NEW_PRIVS = 38
NEEDED_ABI = 2  # REFER's
WRITES_ABI = 3  # TRUNCATE's
MARKER = ".confine-unconfined"
NO_WRITES_MARKER = ".confine-no-writes"
WRITE_KINDS = ("dir", "file", "tree")
JOB_TMP = re.compile(r"/\.claude/jobs/[0-9a-f]{8}/tmp")
SESSION_KEYS = ("home", "kept", "worktree", "git_dir", "session_tmp", "shell")
SANDBOX_EXEC = "/usr/bin/sandbox-exec"
SEATBELT_SWITCH = ".config/agent-team/confine/seatbelt-on"
# The env object's names whose path differs on macOS, each under the session file's home.
MACOS_ENV = {"PLAYWRIGHT_BROWSERS_PATH": "Library/Caches/ms-playwright"}
CHROME_ARGS = "CHROME_DEVTOOLS_AXI_CHROME_ARGS"  # split on whitespace by axi's bridge
CHROME_NO_SANDBOX = "--no-sandbox"
# The guard's mark, its id up to a blank or the quote Claude Code closes the command with.
CALL_MARK = re.compile(r"""# team-agent ([^\s'"]*)""")
CALL_ID = re.compile(r"[A-Za-z0-9_-]+")
PASSED_ON = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP, signal.SIGQUIT)
ENTRIES = {"shell": "AGENT_TEAM_CONFINE_SHELL", "prefix": "AGENT_TEAM_CONFINE_PREFIX"}


class RulesetAttr(ctypes.Structure):
    _fields_ = [("handled_access_fs", ctypes.c_uint64)]


class PathBeneath(ctypes.Structure):
    # The kernel's struct is packed, 12 bytes; unpacked it has the same two offsets and four
    # bytes of padding the kernel never reads, and no packing warning from Python 3.14.
    _fields_ = [("allowed_access", ctypes.c_uint64), ("parent_fd", ctypes.c_int32)]


class Refused(Exception):
    """The domain or a root could not be set up: the command must not run."""


def _libc():
    libc = ctypes.CDLL(None, use_errno=True)
    libc.syscall.restype = ctypes.c_long
    return libc


def _error():
    return os.strerror(ctypes.get_errno())


def abi():
    """The kernel's Landlock ABI version, 0 with none or off Linux."""
    if not sys.platform.startswith("linux"):
        return 0
    version = _libc().syscall(SYS_CREATE, None, ctypes.c_size_t(0), ctypes.c_uint32(CREATE_VERSION))
    return max(version, 0)


def _within(path, directory):
    return path == directory or path.startswith(directory.rstrip("/") + "/")


def _own_directory(path):
    """Whether path is there; Refused when it is a link, no directory or another user's."""
    try:
        found = os.lstat(path)
    except FileNotFoundError:
        return False
    except OSError as error:
        raise Refused(f"cannot read {path}: {error.strerror}") from error
    if not stat.S_ISDIR(found.st_mode) or found.st_uid != os.geteuid():
        raise Refused(f"{path} is a link, no directory or another user's, so it is no root")
    return True


def _outside_kept(root, kept, named):
    """Refused when root is, holds or is under a directory no root may be in."""
    for directory in kept:
        if _within(root, directory) or _within(directory, root):
            raise Refused(f"{named}, which is, holds or is under {directory}; "
                          "no git directory or confine-roots line may be a path of the team home, "
                          "~/.config/agent-team or ~/.claude")


def _listed_roots(home, kept):
    """The directories confine-roots lists, resolved; Refused on a line that may never be one."""
    path = os.path.join(os.path.dirname(os.path.realpath(__file__)), "confine-roots")
    try:
        with open(path, encoding="utf-8") as file:
            lines = file.read().splitlines()
    except (OSError, UnicodeDecodeError) as error:
        raise Refused(f"cannot read {path}: {error}") from error
    roots = []
    for line in lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        named = os.path.join(home, line[2:]) if line.startswith("~/") else line
        if not os.path.isabs(named):
            raise Refused(f"{path} lists {line}, which is not an absolute path")
        root = os.path.realpath(named)
        _outside_kept(root, kept, f"{path} lists {line}")
        if _own_directory(named.rstrip("/") or "/"):
            roots.append(root)
    return roots


def _open_own(path, named):
    """A descriptor of the regular file at path, which only this user can write; Refused on any other."""
    untrusted = f"the {named} {path} is a link, no regular file, another user's, or writable by group or others"
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except OSError as error:
        if error.errno == errno.ELOOP:
            raise Refused(untrusted) from error
        raise Refused(f"cannot read the {named} {path}: {error.strerror}") from error
    found = os.fstat(fd)
    if not stat.S_ISREG(found.st_mode) or found.st_uid != os.geteuid() or found.st_mode & 0o022:
        os.close(fd)
        raise Refused(untrusted)
    return fd


def read_session(path):
    """The session file's object, as bin/lib/confine-session wrote it; Refused on any other."""
    fd = _open_own(path, "session file")
    try:
        try:
            session = json.loads(os.read(fd, os.fstat(fd).st_size + 1).decode("utf-8"))
        except (OSError, ValueError) as error:
            raise Refused(f"cannot read the session file {path}: {error}") from error
    finally:
        os.close(fd)
    if not isinstance(session, dict):
        raise Refused(f"cannot read the session file {path}: it holds no JSON object")
    if session.get("version") != 1 or session.get("version") is True:
        raise Refused(f"the session file {path} is not version 1")
    for key in SESSION_KEYS:
        value = session.get(key)
        if key == "kept":
            named = (isinstance(value, list) and value
                     and all(isinstance(one, str) and os.path.isabs(one) for one in value))
        else:
            named = isinstance(value, str) and value
        if not named:
            raise Refused(f"the session file {path} names no {key}")
    if not isinstance(session.get("job_tmp", ""), str):
        raise Refused(f"the session file {path} names no job_tmp")
    shell = session["shell"]
    if not (os.path.isabs(shell) and os.path.isfile(shell) and os.access(shell, os.X_OK)):
        raise Refused(f"the session file {path} names the shell {shell}, which is no program")
    return session


def call_file(path, command):
    """The file of the call the last mark in the command's words names, beside the session file;
    None with no mark, or one that names no file."""
    marks = [mark for word in command for mark in CALL_MARK.findall(word)]
    if not marks or not CALL_ID.fullmatch(marks[-1]):
        return None
    found = os.path.join(os.path.dirname(path), "calls", f"{marks[-1]}.json")
    return found if os.path.lexists(found) else None


def call_lock(call):
    """The lock beside the call file, taken shared: held until the last copy of the descriptor closes."""
    path = call[:-len("json")] + "lock"
    fd = _open_own(path, "call's lock")
    try:
        fcntl.flock(fd, fcntl.LOCK_SH)
    except OSError as error:
        raise Refused(f"cannot take the call's lock {path}: {error.strerror}") from error
    # The guard removes a call that has ended under the lock this waited for, and what the call held
    # may be another's by now.
    if os.fstat(fd).st_nlink == 0:
        raise Refused(f"cannot read the call's lock {path}: {os.strerror(errno.ENOENT)}")
    return fd


def _git_common(path, named, kept):
    """The common git directory the launcher fixed, resolved."""
    told = f"the session file {path} names the git directory {named}"
    if not os.path.isabs(named):
        raise Refused(f"{told}, which is not an absolute path")
    if not _own_directory(named.rstrip("/") or "/"):
        raise Refused(f"{told}, which is no directory")
    root = os.path.realpath(named)
    _outside_kept(root, kept, told)
    return root


def _session_tmp(path, named):
    """The session tmp, made when missing."""
    if not os.path.isabs(named):
        raise Refused(f"the session file {path} names the session tmp {named}, which is not an absolute path")
    try:
        os.mkdir(named, 0o700)
    except FileExistsError:
        pass
    except OSError as error:
        raise Refused(f"cannot make the session tmp {named}: {error.strerror}") from error
    try:
        found = os.lstat(named)
    except OSError as error:
        raise Refused(f"cannot read the session tmp {named}: {error.strerror}") from error
    if not stat.S_ISDIR(found.st_mode) or found.st_uid != os.geteuid():
        raise Refused(f"the session tmp {named} is a link, no directory or another user's")
    return named


def session_roots(path, session):
    """A session's roots and its session tmp, from its session file alone."""
    kept = [os.path.realpath(directory) for directory in session["kept"]]
    worktree = session["worktree"]
    if not (os.path.isabs(worktree) and os.path.isdir(worktree)):
        raise Refused(f"the session file {path} names the worktree {worktree}, which is no directory")
    tmp = _session_tmp(path, session["session_tmp"])
    git = _git_common(path, session["git_dir"], kept)
    job = session.get("job_tmp", "")
    if job and not (os.path.isabs(job) and _own_directory(job.rstrip("/") or "/")):
        job = None
    roots = [os.path.realpath(root) for root in (worktree, git, job, tmp) if root]
    return roots + _listed_roots(session["home"], kept), tmp


def _session_env(path, session):
    """The session file's env object, {} when it names none; Refused on any other."""
    env = session.get("env", {})
    if not (isinstance(env, dict) and all(
            isinstance(name, str) and name and "=" not in name and "\0" not in name
            and isinstance(value, str) and "\0" not in value for name, value in env.items())):
        raise Refused(f"the session file {path} names no env")
    return env


def _write_entries(path, session):
    """The session file's writes as (kind, path) pairs, None when it names none; Refused on any
    other shape."""
    writes = session.get("writes")
    if writes is None:
        return None
    if not (isinstance(writes, list) and all(
            isinstance(entry, dict) and entry.get("kind") in WRITE_KINDS
            and isinstance(entry.get("path"), str) and entry["path"] for entry in writes)):
        raise Refused(f"the session file {path} names no writes")
    return [(entry["kind"], entry["path"]) for entry in writes]


def _excepted(resolved, session, kept):
    """Whether resolved is the job tmp or the task's images, the two write paths that may be
    under a directory of kept."""
    home = os.path.realpath(session["home"])
    if resolved.startswith(home) and JOB_TMP.fullmatch(resolved[len(home):]):
        return True
    task = session.get("task")
    return (isinstance(task, str) and task not in ("", ".", "..") and "/" not in task
            and resolved == os.path.join(kept[0], "tasks", task, "ui"))


def write_set(path, session, entries):
    """The write set's rules, (resolved path, rights), from the session file alone; Refused on an
    entry that may never be one."""
    kept = [os.path.realpath(directory) for directory in session["kept"]]
    rules = []
    for kind, named in entries:
        told = f"the session file {path} names the write path {named}, which"
        if not os.path.isabs(named):
            raise Refused(f"{told} is not an absolute path")
        try:
            found = os.lstat(named.rstrip("/") or "/")
        except OSError:
            found = None
        if kind == "dir" and not (found and stat.S_ISDIR(found.st_mode) and found.st_uid == os.geteuid()):
            raise Refused(f"{told} is a link or no directory of this user's")
        if kind == "file" and not (found and (stat.S_ISREG(found.st_mode) or stat.S_ISCHR(found.st_mode))):
            raise Refused(f"{told} is a link or no regular file or device")
        resolved = os.path.realpath(named)
        if kind == "tree" and not (resolved == "/proc" and found and stat.S_ISDIR(found.st_mode)):
            raise Refused(f"{told} is no /proc tree")
        excepted = _excepted(resolved, session, kept)
        for directory in kept:
            if _within(directory, resolved) or (_within(resolved, directory) and not excepted):
                raise Refused(f"{told} is, holds or is under {directory}")
        rules.append((resolved, WRITES if kind == "dir" else FILE_WRITES))
    return rules


def _notice(tmp, marker, text):
    """Prints text once per session tmp, by its marker file there, and every time with none."""
    if tmp:
        try:
            os.close(os.open(os.path.join(tmp, marker), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
        except FileExistsError:
            return
        except OSError:
            pass
    print(f"confine: {text}", file=sys.stderr)


def _unconfined_notice(version, tmp):
    _notice(tmp, MARKER, f"this machine has no Landlock (ABI {version}), so this command runs unconfined; "
            "the text guard alone holds it")


def _allow(libc, ruleset, path, access):
    try:
        fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
    except OSError as error:
        raise Refused(f"cannot add a rule for {path}: {error.strerror}") from error
    rule = PathBeneath(access, fd)
    if libc.syscall(SYS_ADD_RULE, ctypes.c_int(ruleset), ctypes.c_int(RULE_PATH_BENEATH),
                    ctypes.byref(rule), ctypes.c_uint32(0)) != 0:
        raise Refused(f"cannot add a rule for {path}: {_error()}")
    os.close(fd)


def enter(roots, rules=None):
    """Enters the domain: from here this process removes and renames only under the roots, or,
    given the write set's rules, writes only inside them."""
    libc = _libc()
    attr = RulesetAttr(REMOVE if rules is None else WRITES)
    ruleset = libc.syscall(SYS_CREATE, ctypes.byref(attr), ctypes.c_size_t(ctypes.sizeof(attr)),
                           ctypes.c_uint32(0))
    if ruleset < 0:
        raise Refused(f"cannot create the ruleset: {_error()}")
    _allow(libc, ruleset, "/", REFER)
    for path, access in rules if rules is not None else [(root, REMOVE) for root in roots]:
        _allow(libc, ruleset, path, access)
    if libc.prctl(ctypes.c_int(PR_SET_NO_NEW_PRIVS), ctypes.c_ulong(1), ctypes.c_ulong(0),
                  ctypes.c_ulong(0), ctypes.c_ulong(0)) != 0:
        raise Refused(f"cannot set no_new_privs: {_error()}")
    if libc.syscall(SYS_RESTRICT, ctypes.c_int(ruleset), ctypes.c_uint32(0)) != 0:
        raise Refused(f"cannot enter the domain: {_error()}")
    os.close(ruleset)


def _seatbelt_on(session):
    """Whether this is a Mac whose switch is on; Refused when the switch cannot be looked up."""
    if sys.platform != "darwin":
        return False
    switch = os.path.join(session["home"], SEATBELT_SWITCH)
    try:
        os.lstat(switch)
    except FileNotFoundError:
        return False
    except OSError as error:
        raise Refused(f"cannot read the switch {switch}: {error.strerror}") from error
    return True


def _sandboxed():
    """Whether the kernel already holds this process in a sandbox, which cannot be entered twice."""
    try:
        check = _libc().sandbox_check
    except AttributeError as error:
        raise Refused("cannot ask the kernel whether this process is sandboxed: "
                      "this system has no sandbox_check") from error
    check.argtypes, check.restype = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int], ctypes.c_int
    answer = check(os.getpid(), None, 0)
    if answer not in (0, 1):
        raise Refused("cannot ask the kernel whether this process is sandboxed: "
                      f"sandbox_check answered {answer}")
    return answer == 1


def _quoted(path):
    """The path as a string of the profile's language."""
    if any(ord(character) < 32 or ord(character) == 127 for character in path):
        raise Refused(f"cannot build the Seatbelt profile: the path {path!r} holds a control character")
    escaped = path.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def seatbelt_profile(roots, rules=None):
    """The profile of the domain enter() enters on Linux, from the same resolved roots or rules.
    Its last matching rule wins, so each general rule comes before its exceptions."""
    lines = ["(version 1)", "(allow default)",
             '(allow process-exec (with no-sandbox) (literal "/bin/ps"))']
    if rules is None:
        operation, trees, files = "file-write-unlink", roots, []
    else:
        operation = "file-write*"
        trees = [path for path, access in rules if access == WRITES]
        files = [path for path, access in rules if access != WRITES]
    lines.append(f"(deny {operation})")
    lines += [f"(allow {operation} (subpath {_quoted(path)}))" for path in trees]
    # subpath names the directory itself too, whose entry is its parent's to remove or rename.
    lines += [f"(deny file-write-unlink (literal {_quoted(path)}))" for path in trees
              if not any(other != path and _within(path, other) for other in trees)]
    if rules is not None:
        lines += [f"(allow file-write-data (literal {_quoted(path)}))" for path in files]
        lines += [
            '(allow file-write-data (literal "/dev/zero") (literal "/dev/dtracehelper") '
            '(literal "/dev/tty"))',
            '(allow file-write-data (regex #"^/dev/fd/[0-9]+$"))',
            "(deny lsopen)",
            "(deny appleevent-send)",
            "(if (defined? 'job-creation) (deny job-creation))",
            "(if (defined? 'user-preference-write) (deny user-preference-write))",
        ]
    return "\n".join(lines) + "\n"


def _chrome_without_sandbox():
    """Tell axi's bridge to start Chrome with no sandbox of its own, keeping the arguments set."""
    words = os.environ.get(CHROME_ARGS, "").split()
    if CHROME_NO_SANDBOX not in words:
        os.environ[CHROME_ARGS] = " ".join(words + [CHROME_NO_SANDBOX])


def _seatbelt_command(command, roots, rules):
    """The command as it runs in its profile: by sandbox-exec, or as it is where this process is
    already in one; Refused when the kernel does not say whether it is, the profile cannot be
    built, or sandbox-exec cannot run or would misread the command."""
    if _sandboxed():
        return command
    if command[0].startswith("-"):
        raise Refused(f"cannot run {command[0]}: sandbox-exec would read it as an option")
    if not os.access(SANDBOX_EXEC, os.X_OK):
        raise Refused(f"cannot enter the Seatbelt profile: {SANDBOX_EXEC} is no program")
    return [SANDBOX_EXEC, "-p", seatbelt_profile(roots, rules)] + command


def _run(command, wrapped=False):
    """Runs the command in this process's place; returns an exit status only when it cannot."""
    try:
        os.execvp(command[0], command)
    except OSError as error:
        if wrapped:
            print(f"confine: cannot enter the Seatbelt profile: cannot run {SANDBOX_EXEC}: {error.strerror}",
                  file=sys.stderr)
            return 3
        print(f"confine: cannot run {command[0]}: {error.strerror}", file=sys.stderr)
        return 127 if error.errno == errno.ENOENT else 126


def _above_stdio(fd):
    """The descriptor, or a copy of it above 0, 1 and 2, any of which the caller may have closed."""
    if fd > 2:
        return fd
    copy = fcntl.fcntl(fd, fcntl.F_DUPFD_CLOEXEC, 3)
    os.close(fd)
    return copy


def _pipe():
    return [_above_stdio(end) for end in os.pipe()]


def _run_kept(command, lock):
    """Runs the command as a grandchild under a keeper, which holds the lock until every process the
    command left has ended; returns, or dies by, what the command ended with."""
    lock, group = _above_stdio(lock), os.getpgrp()
    signals, status = _pipe(), _pipe()
    # Blocked until each process has its own answer to them, so none is lost on the way.
    mask = signal.pthread_sigmask(signal.SIG_BLOCK, PASSED_ON)
    if os.fork() == 0:
        try:
            os.close(signals[1])
            os.close(status[0])
            _keep(command, lock, signals[0], status[1], group, mask)
        finally:
            os._exit(3)
    for fd in (lock, signals[0], status[1]):
        os.close(fd)
    os.set_blocking(signals[1], False)
    # The interpreter itself writes each signal's number to the keeper, whatever this process does.
    signal.set_wakeup_fd(signals[1], warn_on_full_buffer=False)
    for number in PASSED_ON:
        if signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, lambda *_: None)
    signal.pthread_sigmask(signal.SIG_SETMASK, mask)
    ended = os.read(status[0], 16)
    # The command has ended: a signal that comes while the interpreter ends must not replace its
    # code.
    signal.pthread_sigmask(signal.SIG_BLOCK, PASSED_ON)
    if not ended:
        print("confine: the call's keeper ended before its shell", file=sys.stderr)
        return 3
    ended = int(ended)
    if not os.WIFSIGNALED(ended):
        return os.WEXITSTATUS(ended)
    _die_by(os.WTERMSIG(ended))
    return 128 + os.WTERMSIG(ended)


def _die_by(number):
    """Ends this process as the signal ended the command, with no core of its own."""
    signal.set_wakeup_fd(-1)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if number != signal.SIGKILL:
        signal.signal(number, signal.SIG_DFL)
    signal.pthread_sigmask(signal.SIG_UNBLOCK, [number])
    os.kill(os.getpid(), number)


def _keep(command, lock, signals, status, group, mask):
    """The keeper: out of the call's group, the parent of all the command leaves behind."""
    os.setpgid(0, 0)
    if _libc().prctl(ctypes.c_int(PR_SET_CHILD_SUBREAPER), ctypes.c_ulong(1), ctypes.c_ulong(0),
                     ctypes.c_ulong(0), ctypes.c_ulong(0)) != 0:
        print(f"confine: cannot keep what the call leaves behind: {_error()}", file=sys.stderr)
        os.write(status, b"%d" % (3 << 8))
        return
    child_ended = _pipe()
    os.set_blocking(child_ended[1], False)
    signal.set_wakeup_fd(child_ended[1], warn_on_full_buffer=False)
    on_child = signal.signal(signal.SIGCHLD, lambda *_: None)
    shell = os.fork()
    if shell == 0:
        try:
            os.setpgid(0, group)
            signal.signal(signal.SIGCHLD, on_child)
            if signal.getsignal(signal.SIGINT) != signal.SIG_IGN:
                signal.signal(signal.SIGINT, signal.SIG_DFL)
            signal.pthread_sigmask(signal.SIG_SETMASK, mask)
            os._exit(_run(command))
        finally:
            os._exit(3)
    _drop_all_but(lock, signals, status, *child_ended)
    os.chdir("/")
    waited = select.poll()
    waited.register(signals, select.POLLIN)
    waited.register(child_ended[0], select.POLLIN)
    while (left := _reap(shell)) is None:
        for fd, _ in waited.poll():
            numbers = os.read(fd, 512)
            if fd == signals:
                for number in numbers or [signal.SIGKILL]:
                    os.kill(shell, number)
                if not numbers:  # the call's first process is gone, so nobody waits for the shell
                    waited.unregister(signals)
    try:
        os.write(status, b"%d" % left)
    except BrokenPipeError:
        pass
    os.close(status)
    try:
        while True:
            os.wait()
    except ChildProcessError:
        os._exit(0)


def _reap(shell):
    """Reaps every child that has ended; the shell's wait status when it is among them, else None."""
    left = None
    while True:
        try:
            pid, status = os.waitpid(-1, os.WNOHANG)
        except ChildProcessError:
            return left
        if pid == 0:
            return left
        if pid == shell:
            left = status


def _drop_all_but(*kept):
    """Closes every other descriptor, so no reader of the call's output waits for the keeper."""
    null = os.open(os.devnull, os.O_RDONLY)
    for fd in range(3):
        os.dup2(null, fd)
    low = 3
    for fd in sorted(kept):
        os.closerange(low, fd)
        low = fd + 1
    os.closerange(low, os.sysconf("SC_OPEN_MAX"))


def _usage():
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


def main(argv):
    roots, session_file, shell, entry = [], None, False, None
    while argv and argv[0] != "--":
        word = argv.pop(0)
        if word == "--help":
            print(__doc__, end="")
            return 0
        if word == "--abi":
            print(abi())
            return 0
        if word == "--shell":
            shell = True
        elif word == "--session" and argv and argv[0] != "--":
            session_file = argv.pop(0)
        elif word == "--entry" and argv and argv[0] in ENTRIES:
            entry = argv.pop(0)
        elif word == "--root" and argv:
            roots.append(argv.pop(0))
        else:
            return _usage()
    command = argv[1:]
    if not command or (shell and session_file is None):
        return _usage()
    try:
        for root in roots:
            if not os.path.isdir(root):
                raise Refused(f"--root names no directory: {root}")
        roots = [os.path.realpath(root) for root in roots]
        tmp, rules, env, seatbelt, wrapped, lock = None, None, {}, False, False, None
        if session_file is not None:
            session = read_session(session_file)
            calls = session.get("calls", False)
            if calls is not True and calls is not False:
                raise Refused(f"the session file {session_file} names a calls that is neither true nor false")
            if calls and sys.platform != "linux":
                raise Refused(f"the session file {session_file} gives a call a write set of its own, which needs Linux")
            call = call_file(session_file, command) if calls else None
            if call is not None:
                session_file, session = call, read_session(call)
                if session.get("writes") is None:
                    raise Refused(f"the call file {call} names no writes")
                lock = call_lock(call)
            seatbelt = _seatbelt_on(session)
            entries = _write_entries(session_file, session)
            if entries is not None and roots:
                raise Refused(f"--root names {roots[0]}, but the session file {session_file} names a write set, "
                              "which is all that may change")
            found, tmp = session_roots(session_file, session)
            roots += found
            if entries is not None:
                env = _session_env(session_file, session)
                rules = write_set(session_file, session, entries)
            if shell:
                # macOS's /etc/profile runs path_helper, which puts /usr/bin and its bash 3.2 ahead
                # of the PATH the session was launched with; the user's own bash login files are
                # skipped on purpose too, since the team's tool directories come from that PATH
                # (team_tool_path).
                command = [session["shell"]] + (["--noprofile"] if sys.platform == "darwin" else []) + command
        version = abi()
        if seatbelt:
            env.update({name: os.path.join(session["home"], path)
                        for name, path in MACOS_ENV.items() if name in env})
        if rules is not None and (seatbelt or version >= NEEDED_ABI):
            os.environ.update(env)
            os.environ["AGENT_TEAM_CONFINE_WRITES"] = "1"
            os.environ["AGENT_TEAM_LEDGER_RELAY"] = os.path.join(tmp, "ledger-relay.jsonl")
        if tmp:
            os.environ["TMPDIR"] = tmp
        if seatbelt:
            os.environ["MAC_CHROMIUM_TMPDIR"] = tmp
        if entry:
            os.environ[ENTRIES[entry]] = "1"
        if seatbelt:
            inner, command = command, _seatbelt_command(command, roots, rules)
            wrapped = command is not inner
            # Here, not at the session's launch: the switch is read at each command, so only the
            # command that starts the bridge knows whether its Chrome will be in the profile.
            if wrapped and rules is not None:
                _chrome_without_sandbox()
        elif version < NEEDED_ABI:
            _unconfined_notice(version, tmp)
        elif rules is not None and version >= WRITES_ABI:
            enter(roots, rules)
        else:
            if rules is not None:
                _notice(tmp, NO_WRITES_MARKER, f"this kernel's Landlock (ABI {version}) cannot hold writes, "
                        "so this command's writes are held by the text guard alone")
            enter(roots)
    except Refused as refused:
        print(f"confine: {refused}", file=sys.stderr)
        return 3
    if lock is None:
        return _run(command, wrapped)
    try:
        return _run_kept(command, lock)
    except OSError as error:
        print(f"confine: cannot start the call's keeper: {error.strerror}", file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
