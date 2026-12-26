"""command-guard's delete rows: a recursive delete that reaches what is not the worker's own.

bin/lib/command_rules.py appends ROWS to its table after the kill rows (bin/lib/kill_rules.py).
Each row is its id, its test over one command_text.Command and the call's context, returning its
reason when it refuses (with an allowed way of its own, (reason, allowed)) and None when it passes,
and its allowed way, as kill_rules.py's are.
bin/lib/session_records.py reads a Bash call's words as paths by this file's reading of an
operand, below: expand (a word as the paths the shell may make of it, read with no command it
stands at, so a variable it names, and one named in that one's value, is each value it is given
wherever its assignment stands), reachable (the directories a relative one is read against, as
Bases, those of _candidates or, past a cd it cannot follow, the rest) and Unread, which either
raises, and find_paths (find's start paths among its words).
bin/lib/command_rules.py's team-home-git and team-home-write rows read where a git command runs by
directories (bases_at: the directories a relative path of one command is read from, in a plain
sequence the cwd and each cd before it in order, else those of _candidates; or reachable's), and
what its paths name by expand and Unread too, team-home-write by within (whether a resolved path is
a root or under it).
A recursive delete passes only when every path it deletes resolves strictly inside a root (the
worktree or the job tmp), is no kept path (a root or the worktree's .scratch/task) nor a directory
holding one, and is no repository's .git; and when no operand holds a variable it leaves empty,
and a find names a start path.

Which commands, read past their wrappers as command_text.heads_behind reads them, so a path, a
quoted name, sudo, env, nohup, timeout and the rest are no way around a row:
  rm with a recursive option (r or R in a short option cluster, or a long option that is a prefix
    of --recursive from --r on), its operands every word that is no option and every word after
    --; a file a shell runs as its script, or source reads, is never rm.
  find with -delete outside its -exec lists, its operands its start paths (its words before the
    first that starts with -, ( or !, past the leading options -H, -L, -P, -E, -X, -d, -s, -x,
    -D <debug> and -O<level> and a -- after them; a {} never one), and the list -files0-from
    reads them from, which the guard cannot read: "-files0-from's list". A find that names no start
    path takes the directory it runs in, whichever that is, so it is refused (delete-empty).
  rm run by find's -exec, -execdir, -ok or -okdir, recursive or not, directly or in a string a
    shell there runs: find's start paths are its operands, and its own operands holding no {} are
    checked as well when it is recursive.
  rm or find behind xargs or parallel deletes what they read from input (and parallel's :::
    inputs), which the guard cannot read: its word is "xargs's input" or "parallel's input".
  Every rm or find above, in a call that names extglob (below) and whose text holds a pattern's
    opening (@(, !(, +(, ?( or *(), which the walk reads as a subshell, deletes "an extglob
    pattern", unread.
A call names a variable or a shell option when its text does, or that text unquoted (its line
continuations dropped, its $'...' strings decoded, its quotes and backslashes removed), or a word,
assignment or wrapper word of a command its walk reads that the text does not hold as it is; so
I""FS=, C\\DPATH=, CD{PATH,X}= and shopt -s cdable_v''ars name them. A shopt with a word, or a
shell with an -O or +O value, holding a $ or a backtick names every option.
Each operand is resolved without running anything, from the walk's word (its quotes removed, its
unquoted brace lists expanded):
  - a backslash left in it (a quoted backslash), or a word the walk decoded from a $'...' escape
    or made by a brace range ({1..3}), makes it unread, named as written, even where the call also
    deletes the path it decodes to, spelled plainly;
  - a $ or a backtick in a command of a text a shell reads as its script after the shell running
    the call expanded it, with its own values, makes it unread: a heredoc under an unquoted marker,
    and a here-string or text piped into the shell holding a $ or a backtick outside single quotes;
  - a brace comma list ({a,b}, nested too) left in it is expanded;
  - a leading ~ or ~/ is HOME; ~user, ~+ and ~- are unread;
  - $HOME and $CLAUDE_JOB_DIR (each also as ${...}) are the hook's environment, an unset one
    empty; $CLAUDE_PROJECT_DIR is both the hook's value and empty, every one of which must pass,
    since the Bash tool's shell does not set it, though hooks get it; $PWD is each directory
    the command may be in (below) where Bash expands it: in an operand where the delete runs, in a
    variable's value where the command assigning it runs; any of them is unread when the call
    names it (above) otherwise than as a use ($X, ${X}, ${X:-y}), as an assignment, read, unset or
    a word of prose does;
  - a variable the command assigns is each value it is given, every one of which must pass: its
    first mention in the command's text is an assignment (X=...) and every other one the call names
    (above) an assignment or a use, and each value comes from a bare assignment or one of export,
    local, declare, typeset or readonly (not declare -n); and one of them surely holds where the
    variable is read (an operand where the delete stands, a cd target where the cd does, another
    variable's value where that is assigned): one behind no wrapper at the top level of the text
    the reading stands in, before the pipeline holding it there, itself in no pipeline of more
    than one command, that begins its and-or list and that list ends with a ; (an & sends it all
    to the background), or is joined to that pipeline by && alone, not right after a ||; a bare one,
    or one of export, declare, typeset or readonly with no word before it but another assignment, a
    -- or, for declare and typeset, an option of -g, -r, -t and -x (any other may change the value
    or assign nothing), never local, which outside a function assigns nothing; for a command in
    trap's action, one so before the trap in the text around counts too. Any other counts for
    nothing: one in a subshell, a group, a compound command, a function or a string another process
    runs (a shell's -c), one after && or || in a list the reading does not stand in, one right after
    || in its own, and one after the reading; and a code part, eval's string among them, is read
    alone, so a command of it holds only its own. A command string the shell around expands before
    it runs (a -c, eval or trap string whose word as written holds a $ or a backtick outside single
    quotes, or one inside such a string) holds none of its own: the commands of an eval or trap
    string are read before the command that runs it, and those of a string another process runs, or
    of a code part that is one, hold none. Bash's dynamic variables (FUNCNAME, BASH_SOURCE,
    DIRSTACK, RANDOM and the rest of DYNAMIC), whose value it keeps whatever is assigned, and its
    read-only ones (UID, EUID, PPID and the rest of READ_ONLY), which a declarer fails to assign,
    are unread; a value that is $(mktemp ...) or `mktemp ...` alone is the new path mktemp makes:
    its template under -p <dir> or --tmpdir=<dir>; its template's name under $TMPDIR (/tmp when it
    is empty) with -t, --tmpdir alone or no template (tmp.XXXXXXXXXX); else its template as written,
    relative to the cwd when relative; a value with a blank, or that starts with (, an array, is
    unread, and so is a variable assigned before a command on its line (X=1 rm -rf "$X", env X=1
    ...), which the shell expands before the assignment;
  - any other $, a backtick, $( or <( or >( left in it makes it unread, and so does a variable
    while the call names IFS otherwise than as a use, since that may split its value;
  - a path under /proc or /dev is unread, since /proc/self and /dev/fd name the guard's own
    process there.
A relative operand is checked against every directory the command may be in when it runs. In a
plain sequence (command_text.plain_sequence: no group, substitution, compound command, function,
background job, ! or coproc, each pipeline's commands simple ones, and no string, find -exec,
script or sourced file run, so each command runs in its place) of which the walk reads every
command, those are the input's cwd and
each cd or pushd target before the delete, in order: one joined to the delete by && alone, and
to what stands before it in its list by && too (a || before it skips it when what precedes
succeeds), is where it runs; one that begins its and-or list, with one operand, whose target is a
directory it may enter now from each directory before it, with no rm, rmdir, unlink, mv or find
before it in the call and no || after it in the delete's own list (whose failure may run the
delete), is taken as run, so it alone is where the call is; either is the builtin by its bare
name, behind no wrapper but a bare command or builtin (behind env, nice, sudo, time and the other
external wrappers, or by a path, a cd program may run in a child), and takes only options by which
it goes to its target (cd's -L, -P and -e, none of pushd's, whose -n moves nothing), and stands
in no pipeline of more than one command, where it runs in a subshell (the last one, under
lastpipe, maybe in the shell); any other adds its target to the directories before it. In any
other call they are the cwd and each cd or pushd target anywhere in it. cd alone is HOME; each
target is resolved as an operand is, a relative one against every directory so far, both as the
shell's logical cd reads it, from each path its logical PWD may hold there (a link's own path,
before the link is followed), and as the file system does. A cd -, popd, pushd with no directory
or a +N or -N, a cd to an unread target (one that reads $PWD, or a variable set from it where the
directories that cd is among are still being read, a cycle), a relative cd target while CDPATH is
set or named, env's -C or --chdir and sudo's -D or --chdir (in a plain sequence, those before the
delete and on its own wrappers) make every relative operand unread, and so do a call with no cwd
and one that names cdable_vars, under which cd follows a variable of the name it is given.
A refusal outside or of a kept path, of a relative operand read from a cd's directory, says so
after its reason: "<operand> is relative, read from <directory>, where <the cd> leaves the call"
("may leave" when the call may be elsewhere then), and names the way through first: write the
delete's path absolute, or run the delete in a call of its own with no cd before it.
Each path is made absolute, and its symlinks are followed (os.path.realpath), so a link never
launders a delete. A glob (*, ? or [ in a component) passes when the literal directory before its
first glob component passes, which holds no kept path then, and that component does not start
with a dot (which may match ..); when a component follows its first glob component, the path
normalized as written must pass too, and so must each directory that glob matches now joined to
the rest, resolved, or when the rest holds a glob judged so in turn (to 256 matches in all), so a
.. or a link after a glob climbs nowhere unseen. Such a path is unread in a call that names
dotglob, GLOBIGNORE (which turns it on), nocaseglob or globstar, under which Bash's glob matches
hidden entries, another case or across directories, which the guard's match skips. An operand
written empty ("") deletes nothing; one that holds a variable and expands to nothing, a variable
the command leaves empty, deletes another path ("$T"/x) or none, and as find's start path the
directory find runs in (find $T -delete), so it is refused (delete-empty).
A path with a .git component below its root (after its links are followed, or a glob's as
written) is a repository's .git or a path inside one, the worktree's own or a scratch checkout's,
and is refused (delete-git).
With no root at all (no worktree and no job tmp found), every recursive delete is refused as
outside, naming its first operand (an empty one too), or a find's missing start path.
The rows, in order, each naming the first operand of its kind:
  delete-outside: a path outside the worktree and the job tmp.
  delete-kept: the worktree, its .scratch/task or the job tmp, or a directory holding one.
  delete-git: a repository's .git.
  delete-empty: a variable the command leaves empty, or a find with no start path.
  delete-unread: a path the guard cannot read before it runs.
Not this rule's: git clean (which the worker settings deny), rsync --delete, a single file's rm,
rmdir, an editor tool's write and an interpreter's own delete.
Not seen: a link or a move the same command makes before its delete (ln -s /tmp l && rm -rf l/x),
nor a directory a command other than rm, rmdir, unlink, mv or find takes away before a cd into it
in a plain sequence, since the guard reads the file system as it is before the command runs.
"""

import functools
import glob
import os
import re
import sys
from dataclasses import dataclass, replace

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from command_text import (  # noqa: E402
    FIND_EXEC, SAME, SCRIPT, SHELLS, SOURCE, blank_heredocs, code_parts, command_name, commands, expanded_scripts,
    expanded_strings, expanding_words, heads_behind, long_options, places, plain_sequence, short_cluster,
    simple_commands, top_pipelines, unquoted,
)

ALLOWED_DELETE = (
    "delete only inside your worktree (never it or its .scratch/task, which team-close archives) or inside"
    ' $CLAUDE_JOB_DIR/tmp, by a path spelled out in the command; make scratch with mktemp -d'
    ' "$CLAUDE_JOB_DIR/tmp/<name>.XXXXXX"'
)
# A relative path the guard read from a directory a cd leaves the call in.
ALLOWED_CD = "write the delete's path absolute, or run the delete in a call of its own with no cd before it; " + ALLOWED_DELETE
ALLOWED_UNREAD = (
    'spell the path out, or set the variable in the same command (T=$(mktemp -d "$CLAUDE_JOB_DIR/tmp/<name>.XXXXXX")),'
    " inside your worktree or your job's tmp"
)
ALLOWED_GIT = (
    "leave a repository's .git in place; to drop a scratch repository, delete its whole directory inside your"
    " worktree or $CLAUDE_JOB_DIR/tmp"
)
ALLOWED_EMPTY = (
    "name each path to delete, spelled out or in a variable the same command sets to it, and give find its start"
    " path (find build -delete)"
)
RM = "a recursive delete of {}"
FIND = "a recursive delete (find -delete or find -exec rm) under {}"
NO_START = "a recursive delete (find -delete or find -exec rm) with no start path, which find takes as the directory it runs in"
OUTSIDE, KEPT, GIT, EMPTY, UNREAD = "outside", "kept", "git", "empty", "unread"
WHY = {
    OUTSIDE: ", which is outside your worktree and your job's tmp",
    KEPT: ", which is your worktree, its .scratch/task or your job's tmp, or holds one",
    GIT: ", which is a repository's .git",
    EMPTY: ", which the command leaves empty, so the delete reaches another path or none",
    UNREAD: (
        ", a path the guard cannot read before it runs (a variable or substitution this command does not set,"
        " a ~user, a brace range, or a relative path after a cd it cannot follow)"
    ),
}

# How a relative path read from a directory a cd leaves the call in is named, after WHY: the
# operand as written, the directory, the cd, and whether the call surely is there then.
FROM_CD = ": {} is relative, read from {}, where {} {} the call"
# What may take a directory away before a cd into it, so the cd is never taken as run.
MOVERS = frozenset(("rm", "rmdir", "unlink", "mv", "find"))
# What runs a command on words read from its input.
FEEDERS = ("xargs", "parallel")
# The variables an operand may name that the hook reads from its own environment.
KNOWN = ("HOME", "CLAUDE_JOB_DIR", "CLAUDE_PROJECT_DIR")
# Those of them the Bash tool's shell does not set, though hooks get them: read as unset too.
HOOK_ONLY = ("CLAUDE_PROJECT_DIR",)
DECLARERS = frozenset(("export", "local", "declare", "typeset", "readonly"))
# The declarers whose assignment the shell surely makes, each with the option letters by which it
# keeps the value as given (declare -g, -r, -t and -x), so an option it does not take (export -q)
# or one that changes the value (-i, -l, -u, an array's -a) makes it hold nothing the guard reads.
GIVING = {"export": "", "readonly": "", "declare": "grtx", "typeset": "grtx"}
ASSIGNS = re.compile(r"[A-Za-z_]\w*=")
# The variables Bash keeps its own value of, whatever the command assigns them.
DYNAMIC = frozenset((
    "FUNCNAME", "BASH_SOURCE", "BASH_LINENO", "DIRSTACK", "BASH_COMMAND", "BASHPID", "BASH_SUBSHELL", "GROUPS",
    "PIPESTATUS", "RANDOM", "SRANDOM", "SECONDS", "LINENO", "HISTCMD", "EPOCHSECONDS", "EPOCHREALTIME",
    "BASH_REMATCH",
))
# The variables Bash makes read-only, whose value a declarer's assignment leaves as it was: the
# declarer fails and the shell goes on (a bare assignment to one ends the shell).
READ_ONLY = frozenset(("BASHOPTS", "BASH_VERSINFO", "EUID", "PPID", "SHELLOPTS", "UID"))
# A variable as $NAME or ${NAME}.
REFERENCE = re.compile(r"\$(?:([A-Za-z_]\w*)|\{([A-Za-z_]\w*)\})")
GLOB = re.compile(r"[*?\[]")
# An extglob pattern's opening, which the walk reads as a subshell's (, as Bash does while extglob
# is off.
EXTGLOB = re.compile(r"[?*+@!]\(")
# The shell options and the variable under which Bash's glob matches what glob.iglob skips: hidden
# entries (dotglob, and GLOBIGNORE, which turns it on), another case, and ** across directories.
GLOB_OPTIONS = ("dotglob", "nocaseglob", "globstar", "GLOBIGNORE")
# The trees whose links name the process that reads them.
LIVE = ("/proc/", "/dev/")
# What a word may still hold that the shell expands at run time.
UNREAD_TEXT = re.compile(r"[$`]|[<>]\(")
# find's options before its start paths: those with no value, and -D with one.
FIND_LEADING = re.compile(r"-[HLPEXdsx]+|-O[0-9]*")
MKTEMP_LONG = frozenset(("directory", "quiet", "dry-run", "suffix", "tmpdir", "help", "version"))
# How many paths one operand may expand to, how many candidate directories a call may have, and
# how deep a variable's value may name another, before the guard reads it as unread.
MAX_PATHS = 64
MAX_CANDIDATES = 64
# The most directories one glob a component follows may match before the delete is unread.
MAX_MATCHES = 256
MAX_DEPTH = 8


class Unread(Exception):
    """An operand, a value or a directory the guard cannot read before the command runs."""


# The readings of a call's directories in progress (_candidates and _ordered), innermost last.
_READING = []


def _reading(function):
    """function, a reading of the directories a call may be in, guarded: asked again for the same
    call (and command) while that one is read, as a cd to a path set from $PWD asks for the
    directories that cd is among, it is a cycle the guard cannot follow (Unread). Each reading's
    own readings are those of the cds before its command, which the one around it has read
    already, so they nest no deeper as the call grows."""

    @functools.wraps(function)
    def read(*key):
        key = (function.__name__,) + key
        if key in _READING:
            raise Unread
        _READING.append(key)
        try:
            return function(*key[1:])
        finally:
            _READING.pop()

    return read


def _mentions(name, text):
    """Each mention of the variable name in the text, as (is it a use, is it an assignment)."""
    for mention in re.finditer(r"(?<![A-Za-z0-9_])" + re.escape(name) + r"(?![A-Za-z0-9_])", text):
        start, end = mention.span()
        braced = text.endswith("${", 0, start)
        used = (text.endswith("$", 0, start) and not braced) or (braced and not re.match(r":?=", text[end:]))
        yield used, not used and not braced and text[end : end + 1] == "=" and text[end + 1 : end + 2] != "="


def _rebound(name, context):
    """Whether the command names the variable otherwise than as a use, as _spelled reads it."""
    return any(not used for used, _ in _mentions(name, _spelled(context)))


@functools.lru_cache(maxsize=None)
def _spelled(context):
    """The command's text as Bash reads the names in it: the text, then a line of it unquoted
    (command_text.unquoted), then a line for each word, assignment and wrapper word of every
    command the walk reads (its quotes removed, its escapes decoded, its brace lists expanded) that
    the text does not hold as it is, since only such a word may spell a name otherwise (a word the
    text holds is read in it, as ${T}'s T is a use); so a name spelled with quotes, an escape, a
    line continuation or a brace list is named in it."""
    lines = [context.text, unquoted(context.text)]
    for command in _walked(context):
        words = list(command.assignments + command.words)
        words += [word for wrapper in command.wrappers for word in wrapper]
        lines += [word for word in words if word not in context.text]
    return "\n".join(lines)


@functools.lru_cache(maxsize=None)
def _named(name, context):
    """Whether the command names a shell option or variable, as _spelled reads it, or runs a
    shopt with a word, or a shell with an -O or +O option, the guard cannot read (a $ or a
    backtick left in it), which may set any option."""
    if re.search(r"(?<![A-Za-z0-9_])" + re.escape(name) + r"(?![A-Za-z0-9_])", _spelled(context)):
        return True
    for command in _walked(context):
        words = list(command.words)
        ran = command_name(words[0]) if words else ""
        if ran == "shopt":
            options = words[1:]
        elif ran in SHELLS:
            options = [value for option, value in zip(words[1:], words[2:]) if option in ("-O", "+O")]
        else:
            continue
        if any(UNREAD_TEXT.search(word) for word in options):
            return True
    return False


@functools.lru_cache(maxsize=None)
def _walked(context):
    """Each command the call runs, as command_rules walks it: its code text's parts, then its own
    text."""
    found = [command for part in code_parts(context.text) for command in commands(blank_heredocs(part))]
    return tuple(found + list(commands(context.text)))


@functools.lru_cache(maxsize=None)
def _assigned(name, context):
    """The values the command gives the variable, each with the command that assigns it, or None
    when it may hold another: its first mention not an assignment, a mention that is neither a use
    nor an assignment, an assignment before a command on its line, a nameref, or no value found."""
    mentions = list(_mentions(name, _spelled(context)))
    if not mentions or not mentions[0][1] or any(not used and not assigns for used, assigns in mentions):
        return None
    prefix, values = name + "=", []
    for command in _walked(context):
        if command.reached in (SCRIPT, SOURCE):
            continue
        given = [word[len(prefix) :] for word in command.assignments if word.startswith(prefix)]
        if given and command.words:
            return None
        values += [(value, command) for value in given]
        if command.words and command_name(command.words[0]) in DECLARERS:
            args = command.words[1:]
            named = [word[len(prefix) :] for word in args if word.startswith(prefix)]
            if named and any(re.fullmatch(r"[-+][A-Za-z]*n[A-Za-z]*", word) for word in args):
                return None
            values += [(value, command) for value in named]
    return tuple(dict.fromkeys(values)) or None


@functools.lru_cache(maxsize=None)
def _places(context):
    """Each command _walked reads but a script file or a sourced file, mapped to every Place it
    stands at in the texts it walks."""
    found = {}
    for text in [blank_heredocs(part) for part in code_parts(context.text)] + [context.text]:
        for command, at in places(text).items():
            found[command] = found.get(command, ()) + at
    return found


@functools.lru_cache(maxsize=None)
def _expanded(context):
    """The commands of each text a shell reads as its script after the shell around expanded it
    (expanded_scripts: a heredoc under an unquoted marker, a here-string or piped text holding a $
    or a backtick outside single quotes), in every text _places walks."""
    texts = [blank_heredocs(part) for part in code_parts(context.text)] + [context.text]
    scripts = [script for text in texts for script in expanded_scripts(text)]
    return frozenset(command for script in scripts for command in commands(blank_heredocs(script)))


@functools.lru_cache(maxsize=None)
def _tops(text):
    return top_pipelines(text)


def _gives(command, name):
    """Whether the command, which the shell runs in its place, assigns the variable: a bare
    assignment, or one of export, declare, typeset or readonly, behind no wrapper, every word before
    the assignment another assignment, a -- or an option the guard knows to keep the value as given
    (GIVING); never local, which outside a function assigns nothing."""
    prefix = name + "="
    if command.wrappers:
        return False
    if not command.words:
        return any(word.startswith(prefix) for word in command.assignments)
    options = GIVING.get(command_name(command.words[0]))
    if options is None:
        return False
    for word in command.words[1:]:
        if word.startswith(prefix):
            return True
        if not (word == "--" or ASSIGNS.match(word) or (options and re.fullmatch(f"[-+][{options}]+", word))):
            return False
    return False


def _before(name, place):
    """Whether an assignment of the variable surely runs before the pipeline at place.root of its
    text, in that shell: one top_pipelines gives a Command before it, that begins its and-or list
    and that list ends with a ; (an & sends it all to the background), or stands in the place's own
    list joined to it by && alone, not right after a ||."""
    tops = _tops(place.text)
    at = next((k for k, (root, _, _) in enumerate(tops) if root == place.root), 0)
    for k in range(at):
        _, command, separator = tops[k]
        if command is None or not _gives(command, name):
            continue
        between = [separator for _, _, separator in tops[k:at]]
        begins = k == 0 or tops[k - 1][2] in (";", "&")
        # The list it begins ends at its first ; or &, which sends the whole list to the background.
        ends = next((separator for separator in between if separator in (";", "&")), None)
        if begins and ends == ";":
            return True
        if all(separator == "&&" for separator in between) and (k == 0 or tops[k - 1][2] != "||"):
            return True
    return False


@functools.lru_cache(maxsize=None)
def _held(name, at, context):
    """Whether the shell holds an assignment of the variable the command makes wherever the
    command at stands (_places): one that surely runs before it in its text (_before), or, in a
    string the shell itself runs (eval's, trap's action), before the command that runs it, in the
    text around, and so out to the call's text. A string another process runs (a shell's -c and
    the rest) holds only its own, and so does a code part, which is read alone. A string the shell
    around expanded first (_outer_expanded) holds none of its own, since that shell expanded its
    variables before any of them ran: one the shell itself runs is read before the command that
    runs it, and one another process runs, or a code part that is one, holds none."""
    found = _places(context).get(at)
    if not found:
        return False
    for place in found:
        while True:
            if _outer_expanded(place, context):
                if place.around is None or place.shell != SAME:
                    return False
                place = place.around
                continue
            if _before(name, place):
                break
            if place.shell != SAME:
                return False
            place = place.around
    return True


def _outer_expanded(place, context):
    """Whether the place's text is a command string the shell around expanded first: in a string
    the walk runs, one holding a word of the text around whose spelling there it expands
    (expanding_words), or standing in a string that is one; else a code part expanded_strings gives."""
    if place.around is None:
        return place.text in _expanded_parts(context)
    if any(word in place.text for word in _expanding(place.around.text)):
        return True
    return _outer_expanded(place.around, context)


@functools.lru_cache(maxsize=None)
def _expanding(text):
    return tuple(word for word in expanding_words(text) if re.search("[$`]", word))


@functools.lru_cache(maxsize=None)
def _expanded_parts(context):
    """The code parts of the call that are command strings the shell around expanded first, as
    _places walks them."""
    texts = [blank_heredocs(part) for part in code_parts(context.text)] + [context.text]
    return frozenset(blank_heredocs(string) for text in texts for string in expanded_strings(text))


def _braces(word):
    """The word's brace comma lists expanded, as Bash's brace expansion does; a sequence is
    unread."""
    i = 0
    while True:
        start = word.find("{", i)
        if start < 0:
            return [word]
        if word.endswith("$", 0, start):
            i = start + 1
            continue
        depth, commas = 0, []
        for j in range(start, len(word)):
            if word[j] == "{":
                depth += 1
            elif word[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            elif word[j] == "," and depth == 1:
                commas.append(j)
        else:
            return [word]
        if commas:
            bounds = [start] + commas + [j]
            out = []
            for a, b in zip(bounds, bounds[1:]):
                out += _braces(word[:start] + word[a + 1 : b] + word[j + 1 :])
            if len(out) > MAX_PATHS:
                raise Unread
            return out
        if ".." in word[start + 1 : j]:
            raise Unread
        i = start + 1


def _environment(name, context):
    """A variable's value from the hook's environment, unread when the command rebinds it."""
    if _rebound(name, context):
        raise Unread
    return context.environ.get(name, "")


def _tilde(text, context):
    """The text's leading ~ or ~/ as HOME; ~user, ~+ and ~- are unread."""
    if text == "~" or text.startswith("~/"):
        return _environment("HOME", context) + text[1:]
    if text.startswith("~"):
        raise Unread
    return text


def _values(name, context, depth, at=None, placed=True):
    """Each value $name may hold where the command runs; at, the command whose directories $PWD
    is (None: every directory the call may be in), and in an assigned value, the command that
    assigns it, since Bash expands it there; with placed, an assigned variable is read only where
    an assignment of it holds at at (_held), else wherever it is assigned."""
    if name in DYNAMIC or name in READ_ONLY:
        raise Unread
    if name in KNOWN:
        value = _environment(name, context)
        return [value, ""] if name in HOOK_ONLY and value else [value]
    if name == "PWD":
        if _rebound(name, context):
            raise Unread
        return [base.path for base in bases_at(context, at)]
    values = _assigned(name, context)
    # A variable no assignment of which surely holds where the command at runs may hold another
    # value.
    if values is None or depth >= MAX_DEPTH or (placed and at is not None and not _held(name, at, context)):
        raise Unread
    out = []
    for value, assigning in values:
        out += _value(value, context, depth + 1, assigning, placed)
    return out


def _value(value, context, depth, at=None, placed=True):
    """The paths an assignment's value stands for: mktemp's new path, else the value with its
    leading ~ and its variables expanded."""
    substitution = re.fullmatch(r"\$\((.*)\)|`(.*)`", value, re.DOTALL)
    if substitution:
        return _mktemp(substitution.group(1) if substitution.group(1) is not None else substitution.group(2),
                       context, depth, at, placed)
    if value.startswith("("):
        raise Unread
    return _substitute(_tilde(value, context), context, depth, at, placed)


def _mktemp(text, context, depth, at=None, placed=True):
    """The paths mktemp's command text makes: each template under its directory."""
    if re.search(r"[;&|()`\n]|\$\(", text):
        raise Unread
    found = list(simple_commands(text))
    if len(found) != 1 or not found[0] or command_name(found[0][0]) != "mktemp":
        raise Unread
    args, directory, under_tmpdir, templates, k = found[0][1:], None, False, [], 0
    while k < len(args):
        word = args[k]
        k += 1
        if word == "--":
            templates += args[k:]
            break
        if word.startswith("--"):
            name, eq, given = word[2:].partition("=")
            options = long_options(name, MKTEMP_LONG)
            if len(options) != 1:
                raise Unread
            if options == {"tmpdir"}:
                under_tmpdir, directory = True, given if eq else None
            elif options == {"suffix"} and not eq:
                k += 1
        elif word.startswith("-") and word != "-":
            flags, flag, joined = short_cluster(word, "p")
            under_tmpdir = under_tmpdir or "t" in flags
            if flag:
                if not joined and k < len(args):
                    joined, k = args[k], k + 1
                under_tmpdir, directory = True, joined
        else:
            templates.append(word)
    if directory is not None and directory != "":
        bases = _substitute(_tilde(directory, context), context, depth, at, placed)
    elif under_tmpdir or not templates:
        if _rebound("TMPDIR", context):
            raise Unread
        bases = [context.environ.get("TMPDIR") or "/tmp"]
    else:
        bases = [None]
    out = []
    for template in templates or ["tmp.XXXXXXXXXX"]:
        for path in _substitute(_tilde(template, context), context, depth, at, placed):
            for base in bases:
                if base is None or path.startswith("/"):
                    out.append(path)
                else:
                    out.append(os.path.join(base, path if directory else os.path.basename(path)))
    return out


def _substitute(text, context, depth, at=None, placed=True):
    """The text with each $NAME and ${NAME} it holds replaced by each value it may hold, $PWD by
    the directories of the command at, read as _values reads them."""
    results, end = [""], 0
    for reference in REFERENCE.finditer(text):
        # An IFS the command sets may split a value where a blank would not.
        if _rebound("IFS", context):
            raise Unread
        values = _values(reference.group(1) or reference.group(2), context, depth, at, placed)
        if any(re.search(r"\s", value) for value in values):
            raise Unread
        literal = text[end : reference.start()]
        results = [result + literal + value for result in results for value in values]
        if len(results) > MAX_PATHS:
            raise Unread
        end = reference.end()
    results = [result + text[end:] for result in results]
    if any(UNREAD_TEXT.search(result) for result in results):
        raise Unread
    return results


def expand(word, context, at=None):
    """The word as the paths the shell may make of it, relative ones as they stand, read where the
    command at stands, or, with none, its variables and theirs wherever they are assigned."""
    # The walk decoded a $'...' escape or expanded a brace range in a word it marks written.
    if "\\" in word or getattr(word, "written", None) is not None:
        raise Unread
    # In a script the shell around expanded first (an unquoted heredoc, a here-string, piped text).
    if at is not None and re.search("[$`]", word) and at in _expanded(context):
        raise Unread
    out = []
    for braced in _braces(word):
        out += _substitute(_tilde(braced, context), context, 0, at, at is not None)
    return out


def _cd_targets(command):
    """The directories a cd, pushd, popd or a wrapper's chdir option may move the command to, as
    words, with None for one it cannot follow."""
    for wrapper in command.wrappers:
        name = command_name(wrapper[0]) if wrapper else ""
        short = {"env": "C", "sudo": "D"}.get(name)
        for word in wrapper[1:] if short else ():
            if word.startswith("--ch") or re.fullmatch(rf"-[^-]*{short}.*", word):
                yield None
    if not command.words or command.reached in (SCRIPT, SOURCE):
        return
    name, args = command_name(command.words[0]), list(command.words[1:])
    if name not in ("cd", "pushd", "popd"):
        return
    if name == "popd":
        yield None
        return
    while args and args[0].startswith("-") and args[0] != "-":
        if args.pop(0) == "--":
            break
    if not args:
        yield "~" if name == "cd" else None
    elif args[0] == "-" or (name == "pushd" and re.fullmatch(r"[+-][0-9]+", args[0])):
        yield None
    else:
        yield args[0]


def within(path, root):
    return path == root or path.startswith(root.rstrip("/") + "/")


@dataclass(frozen=True)
class Base:
    """A directory a relative path may be read from, resolved: the cd whose target it is, as its
    words (None for the cwd), whether the call surely is there when it is read, and each path
    Bash's logical PWD may hold there, normalized as cd -L leaves it (the path alone when none)."""

    path: str
    cd: str | None = None
    sure: bool = False
    logical: tuple = ()

    def logicals(self):
        return tuple(dict.fromkeys((self.path,) + self.logical))


def _cd_text(command):
    return " ".join(command.words)


def _reached(target, command, bases, context, placed=True):
    """The Bases of one cd target from each of bases: an absolute one alone, a relative one from
    each, both as the shell's logical cd reads it, from each path the base's PWD may hold, and as
    the file system does; Unread when the guard cannot follow it. Its variables are read where
    the cd stands, but, with placed False, wherever they are assigned, and so are those named in
    their values, as reachable reads a cd past one _candidates cannot follow. Read
    once per call for each set of bases, since each command's reading rereads the cds before it,
    keyed by the target as written too, since a word decoded from $'...' or made by a brace range
    equals its text."""
    return _reached_from(target, getattr(target, "written", None), command, bases, context, placed)


@functools.lru_cache(maxsize=None)
def _reached_from(target, written, command, bases, context, placed):
    """_reached, by its target and how that target was written (None when as it is)."""
    # $PWD in a cd target would read the directories being found.
    if any("PWD" in reference.groups() for reference in REFERENCE.finditer(target)):
        raise Unread
    readings = {}
    for path in expand(target, context, command if placed else None):
        if not path.startswith("/") and (context.environ.get("CDPATH") or _named("CDPATH", context)):
            raise Unread
        for base in bases if not path.startswith("/") else bases[:1]:
            # The file system's reading (cd -P, or -L falling back), whose PWD is where it led.
            physical = os.path.realpath(os.path.join(base.path, path))
            readings.setdefault(physical, []).append(physical)
            # The logical one, from each path PWD may hold, .. taken off it before any link is
            # followed.
            for logical in base.logicals():
                joined = os.path.normpath(os.path.join(logical, path))
                readings.setdefault(os.path.realpath(joined), []).append(joined)
    return tuple(Base(resolved, _cd_text(command), False, tuple(dict.fromkeys(paths))) for resolved, paths in readings.items())


def _merged(bases, more, sure):
    """bases with more added (or more alone, when sure), each named once, with every logical path
    either gave it."""
    out = {}
    for base in ([] if sure else [replace(b, sure=False) for b in bases]) + [replace(b, sure=sure) for b in more]:
        seen = out.get(base.path)
        out[base.path] = replace(seen, logical=tuple(dict.fromkeys(seen.logical + base.logical))) if seen else base
    if len(out) > MAX_CANDIDATES:
        raise Unread
    return list(out.values())


@functools.lru_cache(maxsize=None)
@_reading
def _candidates(context):
    """Each directory the call may be in when it runs a relative delete, as Bases: its cwd and
    each cd target anywhere in it, each relative one from every directory found so far; Unread
    when one cannot be followed."""
    # cdable_vars makes cd follow a variable of the name it is given.
    if context.cwd is None or _named("cdable_vars", context):
        raise Unread
    targets = [(target, command) for command in _walked(context) for target in _cd_targets(command)]
    if any(target is None for target, _ in targets):
        raise Unread
    found = [Base(context.cwd)]
    absolute = [(t, c) for t, c in targets if all(p.startswith("/") for p in expand(t, context, c))]
    relative = [(t, c) for t, c in targets if (t, c) not in absolute]
    for target, command in absolute:
        found = _merged(found, _reached(target, command, tuple(found), context), False)
    for _ in relative:
        for base in list(found):
            for target, command in relative:
                found = _merged(found, _reached(target, command, (base,), context), False)
    return tuple(found)


@functools.lru_cache(maxsize=None)
def reachable(context):
    """_candidates, or, when a cd cannot be followed, the cwd and each cd target that can be, each
    relative one from every directory found so far, for a reader that judges a relative path from
    every directory the call may be in (session_records.py), so a cd it cannot follow leaves the
    others judged; Unread with no cwd or past MAX_CANDIDATES directories."""
    try:
        return _candidates(context)
    except Unread:
        pass
    if context.cwd is None:
        raise Unread

    def reached(target, command, bases):
        try:
            return _reached(target, command, bases, context, False)
        except Unread:
            return []

    def absolute(target):
        try:
            return all(p.startswith("/") for p in expand(target, context))
        except Unread:
            return None

    targets = [(t, command) for command in _walked(context) for t in _cd_targets(command) if t is not None]
    kinds = {target: absolute(target) for target, _ in targets}
    found = [Base(context.cwd)]
    for target, command in targets:
        if kinds[target]:
            found = _merged(found, reached(target, command, tuple(found)), False)
    relative = [(t, c) for t, c in targets if kinds[t] is False]
    for _ in relative:
        for base in list(found):
            for target, command in relative:
                found = _merged(found, reached(target, command, (base,)), False)
    return tuple(found)


def _goes(command, operands):
    """Whether the cd or pushd, on success, has gone to its target, given only options by which it
    does (cd's -L, -P and -e, alone or in a cluster; none of pushd's, whose -n moves nothing) and,
    with operands, exactly that many operands: a second one, or an option it does not take (-@
    where Bash lacks it), makes it fail on a directory that is there. It is the builtin only by its
    bare name, behind no wrapper but a bare command or builtin: behind env, nice, timeout, sudo and
    the other external wrappers, or by a path (/usr/bin/cd), a cd program runs in a child and never
    moves the shell, and command -v only prints; time is Bash's keyword only unquoted at a
    pipeline's start, which the walk does not say, else the time program, so a timed cd is none."""
    if command.words[0] not in ("cd", "pushd") or any(
        tuple(wrapper) not in (("command",), ("builtin",)) for wrapper in command.wrappers
    ):
        return False
    args, options = list(command.words[1:]), "LPe" if command_name(command.words[0]) == "cd" else ""
    while args and args[0].startswith("-") and args[0] != "-":
        word = args.pop(0)
        if word == "--":
            break
        if not options or word.startswith("--") or any(flag not in options for flag in word[1:]):
            return False
    return operands is None or len(args) == operands


def _is_cd(command):
    return bool(command.words) and command.reached not in (SCRIPT, SOURCE) and command_name(command.words[0]) in (
        "cd", "pushd", "popd")


def _moves(command):
    """Whether the command may take a directory away: rm, rmdir, unlink, mv or find, by any of its
    readings."""
    return any(words and command_name(words[0]) in MOVERS for words, _ in heads_behind(command))


@functools.lru_cache(maxsize=None)
@_reading
def _ordered(context, index):
    """The Bases of the plain sequence's command at index, from the cwd and each cd before it in
    order: a cd joined to it by && alone, and to what stands before it in its list by && too, or one
    that begins its and-or list, with one operand, and whose target is a directory it may enter
    from every Base now, with no command that may take a directory away before it and no || after
    it in the command's own list, each taking only options by which it goes there (_goes), is
    where the call is (sure); a cd in a pipeline of more than one command, which runs in a subshell
    (the last one, under lastpipe, maybe in the shell), and any other add its target to the
    Bases."""
    if context.cwd is None or _named("cdable_vars", context):
        raise Unread
    sequence = _sequence(context)
    bases = [Base(context.cwd, None, True)]
    for q in range(index + 1):
        command, _ = sequence[q]
        # A cd it cannot follow, or a wrapper's chdir option (env -C, sudo -D) on the delete itself.
        targets = list(_cd_targets(command))
        if None in targets:
            raise Unread
        if q == index or not _is_cd(command):
            continue
        reached = []
        for target in targets:
            reached += _reached(target, command, tuple(bases), context)
        between = [separator for _, separator in sequence[q:index]]
        # In the delete's own list, a || after the cd may run the delete because the cd failed.
        failed = ";" not in between and "||" in between
        before = sequence[q - 1][1] if q else ";"
        piped = "|" in (before, sequence[q][1])
        # (a || cd X) && rm skips the cd when a succeeds, so only a cd after ; or && is sure by &&.
        anded = before != "||" and all(separator == "&&" for separator in between) and _goes(command, None)
        run = (
            before == ";"
            and _goes(command, 1)
            and all(os.path.isdir(b.path) and os.access(b.path, os.X_OK) for b in reached)
        )
        sure = not piped and (anded or (run and not failed and not any(_moves(c) for c, _ in sequence[:q])))
        bases = _merged(bases, reached, sure)
    return tuple(bases)


@functools.lru_cache(maxsize=None)
def _sequence(context):
    """The call's plain sequence (command_text.plain_sequence), when every command the walk reads
    is one of it, else None."""
    sequence = plain_sequence(context.text)
    if sequence is None:
        return None
    ran = {command for command, _ in sequence}
    return sequence if all(command in ran for command in _walked(context)) else None


def bases_at(context, at):
    """The Bases a relative path of the command at is read from: in a plain sequence, those of
    each place it stands in it (_ordered); else, or with no command, every directory the call may
    be in (_candidates)."""
    sequence = _sequence(context) if at is not None else None
    places = [k for k, (command, _) in enumerate(sequence or ()) if command == at]
    if not places:
        return _candidates(context)
    if len(places) == 1:
        return _ordered(context, places[0])
    out = []
    for k in places:
        out = _merged(out, _ordered(context, k), False)
    return tuple(out)


def directories(context, at):
    """The directories the command at may run in, resolved, for command_rules' team-home-git and
    team-home-write rows: those a relative delete there is read from (bases_at), or, when a cd
    cannot be followed, reachable's, and none when neither can be read."""
    try:
        return [base.path for base in bases_at(context, at)]
    except Unread:
        pass
    try:
        return [base.path for base in reachable(context)]
    except Unread:
        return []


def _verdicts(path, context, matched=None):
    """An absolute path's verdicts, each OUTSIDE, KEPT or None (it passes) and how it is named: the
    path's own, and for a glob a component follows, where its .. or a link may climb from each
    directory the glob matches, the path normalized as written and each such match's, joined to
    the rest, whose own globs are followed so in turn; Unread past MAX_MATCHES matches in all, or
    under an option by which Bash matches what glob.iglob skips (GLOB_OPTIONS)."""
    matched = [0] if matched is None else matched
    yield _verdict(path, context)
    parts = path.split("/")
    first = next((k for k, part in enumerate(parts) if GLOB.search(part)), None)
    if first is None or first == len(parts) - 1:
        return
    if any(_named(option, context) for option in GLOB_OPTIONS):
        raise Unread
    yield _verdict(os.path.normpath(path), context)
    rest = "/".join(parts[first + 1 :])
    for match in glob.iglob("/".join(parts[: first + 1])):
        matched[0] += 1
        if matched[0] > MAX_MATCHES:
            raise Unread
        joined = os.path.join(match, rest)
        if GLOB.search(rest):
            yield from _verdicts(joined, context, matched)
        else:
            yield _verdict(os.path.realpath(joined), context)


def _verdict(path, context):
    """An absolute path's verdict, OUTSIDE, KEPT or None (it passes), and how it is named."""
    parts = path.split("/")
    first = next((k for k, part in enumerate(parts) if GLOB.search(part)), None)
    if first is None:
        directory = shown = os.path.realpath(path)
        dotted = False
    else:
        directory = os.path.realpath("/".join(parts[:first]) or "/")
        shown = directory.rstrip("/") + "/" + "/".join(parts[first:])
        dotted = parts[first].startswith(".")
    root = next((root for root in context.roots if within(directory, root)), None)
    if root is None:
        return OUTSIDE, shown
    if dotted or any(within(kept, directory) for kept in context.kept):
        return KEPT, shown
    # A .git or a path inside one, below the root, so a root's own path is never read for it.
    if ".git" in shown[len(root.rstrip("/")) :].split("/"):
        return GIT, shown
    return None, shown


def _judge(word, opening, context, at=None):
    """The verdicts of one operand of the command at: (kind, reason, allowed way or None for the
    row's) for each path it may delete that does not pass, or with no root one OUTSIDE for its
    first path, or its word when that is unread; a relative path read from a cd's directory names
    the cd, and its way through."""
    try:
        paths, empty = [], False
        for path in expand(word, context, at):
            if path and not path.startswith("/"):
                paths += [(os.path.join(base.path, path), base) for base in bases_at(context, at)]
            elif path:
                paths.append((path, None))
            else:
                # A word that expands to nothing (a variable left empty) deletes another path or,
                # as find's start path, the directory find runs in; "" as written deletes nothing.
                empty = empty or word != ""
        # /proc/self, /dev/fd and the rest name the guard's own process, not the command's.
        if any(path.startswith(LIVE) for path, _ in paths):
            raise Unread
        found = []
        for path, base in paths:
            for kind, shown in _verdicts(path, context):
                if not kind:
                    continue
                reason, allowed = opening.format(shown) + WHY[kind], None
                if base is not None and base.cd is not None and kind in (OUTSIDE, KEPT):
                    written = getattr(word, "written", None) or word
                    reason += FROM_CD.format(written, base.path, base.cd, "leaves" if base.sure else "may leave")
                    allowed = ALLOWED_CD
                found.append((kind, reason, allowed))
        if empty:
            kind = EMPTY if context.roots else OUTSIDE
            found.append((kind, opening.format(getattr(word, "written", None) or word) + WHY[kind], None))
    except Unread:
        written = getattr(word, "written", None) or word
        if not context.roots:
            return [(OUTSIDE, opening.format(written) + WHY[OUTSIDE], None)]
        return [(UNREAD, opening.format(written) + WHY[UNREAD], None)]
    return found


def inside_roots(word, context, at=None):
    """Whether every path the word may name, read as an operand of the command at is (a relative
    one from each directory it may be in), resolves strictly inside a root; False when the guard
    cannot read it. The kill rows read tmux's -S socket by it."""
    try:
        paths = []
        for path in expand(word, context, at):
            if not path:
                return False
            paths += [path] if path.startswith("/") else [os.path.join(b.path, path) for b in bases_at(context, at)]
    except Unread:
        return False
    resolved = [os.path.realpath(path) for path in paths if not path.startswith(LIVE)]
    return bool(paths) and len(resolved) == len(paths) and all(
        any(within(path, root) and path != root for root in context.roots) for path in resolved
    )


def _rm(args):
    """Whether rm's words after its name make it recursive, and its operands."""
    recursive, operands = False, []
    for k, word in enumerate(args):
        if word == "--":
            operands += args[k + 1 :]
            break
        if word.startswith("--"):
            recursive = recursive or (len(word) > 2 and "--recursive".startswith(word))
        elif word.startswith("-") and word != "-":
            recursive = recursive or "r" in word or "R" in word
        else:
            operands.append(word)
    return recursive, operands


def find_paths(args):
    """find's start paths among its words after its name: past its leading options and a -- that
    ends them, its words before the first that starts with -, ( or !, a {} among them."""
    k = 0
    while k < len(args) and (FIND_LEADING.fullmatch(args[k]) or args[k] == "-D"):
        k += 2 if args[k] == "-D" else 1
    if args[k : k + 1] == ["--"]:
        k += 1
    paths = []
    while k < len(args) and not args[k].startswith(("-", "(", "!")):
        paths.append(args[k])
        k += 1
    return paths


def _holds(args, option):
    """Whether find's words hold option outside its -exec lists."""
    k = 0
    while k < len(args):
        if args[k] in FIND_EXEC:
            while k < len(args) and args[k] not in (";", "+"):
                k += 1
        elif args[k] == option:
            return True
        k += 1
    return False


def _find_starts(args, context, at=None):
    """The verdicts on find's start paths: each of find_paths', and its -files0-from list's, which
    the guard cannot read before it runs (with no root, outside)."""
    starts = find_paths(args)
    # With none, not even a {} that xargs or -exec fills or a -files0-from list, find takes the
    # directory it runs in.
    found = [] if starts or _holds(args, "-files0-from") else [(EMPTY if context.roots else OUTSIDE, NO_START, None)]
    for start in starts:
        if start != "{}":
            found += _judge(start, FIND, context, at)
    if _holds(args, "-files0-from"):
        kind = OUTSIDE if not context.roots else UNREAD
        found.append((kind, FIND.format("-files0-from's list") + WHY[kind], None))
    return found


def _judgments(command, context):
    """Every verdict on what the command deletes that does not pass, in its operands' order. Read
    once per call for each command and its words as written, since a word decoded from $'...' or
    made by a brace range equals its text, and is unread where its text may pass."""
    words = command.assignments + command.words + tuple(word for wrapper in command.wrappers for word in wrapper)
    return _judged(command, tuple(getattr(word, "written", None) for word in words), context)


@functools.lru_cache(maxsize=None)
def _judged(command, written, context):
    """_judgments, by the command and how each of its words was written (None when as it is)."""
    if command.reached in (SCRIPT, SOURCE):
        return ()
    found, seen = [], set()
    for words, behind in heads_behind(command):
        if not words or (tuple(words), behind) in seen:
            continue
        seen.add((tuple(words), behind))
        name, args = command_name(words[0]), list(words[1:])
        if name == "rm":
            recursive, operands = _rm(args)
            finder = next((w for w in reversed(command.wrappers) if w and command_name(w[0]) == "find"), None)
            if finder is not None:
                found += _find_starts(list(finder[1:]), context, command)
                operands = [operand for operand in operands if "{}" not in operand]
            elif not recursive:
                continue
            opening = RM
            if recursive:
                for operand in operands:
                    found += _judge(operand, RM, context, command)
        elif name == "find" and _holds(args, "-delete"):
            opening = FIND
            found += _find_starts(args, context, command)
        else:
            continue
        kind = OUTSIDE if not context.roots else UNREAD
        feeder = next((ran for ran in reversed(behind) if ran in FEEDERS), None)
        if feeder:
            found.append((kind, opening.format(f"{feeder}'s input") + WHY[kind], None))
        if _named("extglob", context) and EXTGLOB.search(context.text):
            found.append((kind, opening.format("an extglob pattern") + WHY[kind], None))
    return tuple(found)


def _row(kind):
    """The row's test: the reason of the command's first verdict of kind, with its own allowed way
    when it names one (reason, allowed), else None."""

    def test(command, context):
        for found, reason, allowed in _judgments(command, context):
            if found == kind:
                return (reason, allowed) if allowed else reason
        return None

    return test


# The rows, in order: each its id, its test and its allowed way.
ROWS = (
    ("delete-outside", _row(OUTSIDE), ALLOWED_DELETE),
    ("delete-kept", _row(KEPT), ALLOWED_DELETE),
    ("delete-git", _row(GIT), ALLOWED_GIT),
    ("delete-empty", _row(EMPTY), ALLOWED_EMPTY),
    ("delete-unread", _row(UNREAD), ALLOWED_UNREAD),
)
