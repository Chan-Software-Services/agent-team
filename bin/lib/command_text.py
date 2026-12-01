#!/usr/bin/env python3
"""The text of a Bash command that runs as code, and the walk of each simple command it runs.

Usage: python3 -I command_text.py                  (the command on stdin; prints the text on stdout)
       python3 -I command_text.py --commands       (the command on stdin; prints its walk, below)
       python3 -I command_text.py --redirections   (the command on stdin; prints its redirections' targets)

bin/lib/command_rules.py, the rule table bin/hooks/command-guard runs, imports call_commands,
each simple command a call runs (code_parts, blank_heredocs and commands, the walk, together),
from it, with heads and the other readings of where a command's name may stand, as
bin/lib/fence_rules.py, bin/hooks/lease-fence's reader, does; its kill rows, kill_rules.py,
import command_name, heads_behind and short_cluster, and its delete rows, delete_rules.py, those
with the walk, simple_commands, plain_sequence (a call's commands in the order they run, below),
places and top_pipelines (where each command stands, below) with SAME, expanded_scripts (the
heredoc bodies, here-strings and piped text a shell reads as its script after the shell running
the command expanded them), expanded_strings (the command strings code_parts adds that it
expanded first) and expanding_words (the words it expands), find's FIND_EXEC, SHELLS, the option
readers and unquoted; outbound.py imports commands and the option readers long_options and
short_cluster, and team-tokens without_heredocs.
bin/lib/session_records.py, bin/hooks/session-records-guard's table, imports call_commands,
command_name, the option readers long_options and short_cluster, and redirection_targets, each
file the call redirects from or to over the same parts, which --redirections prints as one JSON
string a line.
It reads the command far enough to know its quotes ('...', "..." and $'...'), backslashes, comments,
arithmetic ($[, and $(( or (( whose two closing parentheses are adjacent, matched as Bash's
parse_matched_pair does, past quotes, backticks and a $(...) read by this scan: ((cmd) ) is two
subshells), groups ((, $(, a backtick, ${ in which quotes nest up to its first }, [[ ... ]], in
which a comment and a newline's heredoc bodies are read as outside it, a { ... }, if ... fi, a
while, until, for or select loop to its done (for's and select's to a { ... } body before any
do), and after = an array assignment's list, a word's part in which no word is reserved), case's
patterns, pipelines, here-strings and heredocs, whose marker is its word up to a blank or an
operator with its quotes removed, as Bash takes it; a << inside quotes, a comment, arithmetic, ${
or [[ opens none. In arithmetic ($((, $[, (( and for's ((, in a double quote too) only its quotes,
a $(, a backtick and a nested $(( are read, to its close: each substitution in it is a group,
whose commands Bash runs.
A reserved word ({, }, case, esac, [[ and the rest) is one where Bash takes it as one, as its
reserved_word_acceptable does: after a separator, a pipe, (, ), {, }, an opening reserved word,
a compound command's end (fi, done, esac, }, ), (( ... )) or ]]), time, its -p or the -- after
either, coproc, or coproc's or function's name; after any other word it is a word.
An element's subscript (X[...]) is read as one bracket pair, as _pair_end reads it, where Bash's
lexer reads one, in an assignment's place (its assignment_acceptable): where a reserved word may
come, or after only assignments and redirections with their targets; so a separator, a
parenthesis, a comment or a newline in it is part of its word, and its substitutions are read as
arithmetic's are.
The text it prints is the command with:
  - each heredoc's body left out, through its closing line, its marker's line kept. A body is kept
    whole, as code, when a shell may read it as its script: the heredoc is a shell's own, or its
    command, or a group it is in, is piped into a shell. Else a body under an unquoted marker
    keeps, each on a line of its own, the text of each of its lines from its first command
    substitution ($( or a backtick, an escaped one, \\$( or \\`, no substitution) on, since Bash
    runs those. A heredoc with no closing line is left as it is, all of it read as code;
  - the string after a shell's -c (bash, sh, zsh, dash or ksh, by any path), su's, script's and
    flock's -c, eval, env's -S or --split-string and find's -exec, -execdir, -ok and -okdir, to
    the end of its line, added on a line of its own with a leading -- and its opening quotes
    dropped, and so for each such string inside another (its later lines already start lines);
  - a shell's here-string, or one in a command piped into a shell, its quotes removed; and for
    each command piped into a shell, the text of each of its quoted strings and of each of its
    simple commands' words after the first, quotes dropped, and, unless each shell it is piped into
    is given its -c string (sh -c 'x {}' behind xargs, which reads no script from stdin), what each
    of its echo and printf commands prints, as written and decoded as for a file written (below);
    each added on a line of its own.
A shell here is a pipeline segment one of whose simple commands, as the walk below reads it (its
assignments, redirections and the wrappers' options passed, its words' quotes removed, its
$'...' escapes decoded and its braces expanded), or a command that one runs (its string, its find -exec),
is bash, sh, zsh, dash, ksh or source by any path, or . with a file; a compound command's body
(if, a loop, case, { ... }) is part of the segment it stands in; or a segment a group or
substitution in which starts one, as (bash) or tee >(bash) does; so a shell or . named as an
argument feeds it nothing.
The words it adds of a command piped into a shell split at a separator inside quotes too: a walk
of the text sees more commands there, never fewer.
code_parts(command) gives the same text as a list, the command first, then each added line: a
line may leave a quote open (find -exec's string to its line's end, its closing quote with it, or
a fed string's apostrophe), which in the joined text would hide every line after it, so a reader
walks each part alone; blank_heredocs(part) blanks the operator and marker of each heredoc a part
still opens, so a walk of it reads the lines after it, and a body a shell reads, as code.
A script the command writes to a file and runs is code too, its parts after the command's, read by
code_parts in its turn, a script it writes and runs among them, to 20 scripts deep, past which it
raises. Written are a heredoc's body, a here-string, what echo and printf print (echo's text as
written and again with its escapes decoded, as sh's echo writes it, or only decoded under -e;
printf's format used again while its arguments last, %b decoded, a string's precision cutting
it; printf -v writes no file) and what a base64 decoder decodes from a literal (below), when
the output of their pipeline segment, of a later segment it is piped into, or of the segment
holding a group or compound command they stand in, goes to a file: > f, >> f, >| f, &> f, >& f or
1> f, or tee's files (tee f, tee -a f). The pieces one file is written are read joined, in the
order found. It is run when, anywhere in the command, its text, an added part or a script read so,
a Command of the walk (below) has the file as its first word, its path normalized: a shell's script
file or a sourced one (bash x.sh, sh ./x.sh, source x.sh, . x.sh) or a command word naming it
(./x.sh, or x.sh itself); a run before the write counts too, since a loop may run it later. A file
never run so keeps its text out, as do a file a shell reads on stdin (bash < x.sh), a variable's
value (x=...; echo "$x" > f), a script written by an earlier call or by the Write tool, and a file
run under another name (a copy, a link, a path through a cd).
A base64 text decoded into a shell is code too, its parts after the command's, read by code_parts
in its turn, to the same depth. A decoder is base64, gbase64 or basenc --base64 with -d, --decode
or -D, or openssl base64, or openssl enc with -base64 or -a, with -d; an openssl one with any
option but -d, -a, -A and -base64 (-in, a cipher, a key) is one whose input it cannot read, as is
one xargs or parallel runs, which passes its input on as arguments.
Its output is read as code when it is piped into a shell, as the text above reads one, or when it
ends the pipeline of a substitution that is the whole of a command's name word (eval "$(...)",
source <(...), bash <(...), $(...)) or of a word of a command a string runs (bash -c "$(...)"),
with no other word in that command, which Bash would join to it; a shell's or source's process
substitution may have arguments after it. An unquoted word's text is read again with each run of
blanks and newlines as one space, as Bash splits it and eval joins it.
Its input is read when its output goes straight there, with no other command between and, in a
word, no other command printing beside it, and the input is a literal: its one here-string or
heredoc with no expansion, or what an echo or printf with no expansion piped into it prints
(printf's precision cutting a string), through cat, cat - or cat -u.
undecoded(command) gives the words of each such decoder whose input is any other (a file, macOS's
-i with one, a < redirection, a variable, a substitution, another command's output), or that has a
command between it and the shell, or whose word has other words or output beside it, or whose
text is no whole padded base64 text or decodes to no UTF-8 text or to one holding a NUL, which
Bash drops and another shell may not; command_rules.py's decode-unread row reads them.
A decoder that writes a literal's decoded text to a file is one more writer of a script it runs.
A text that names neither base64 nor openssl, its quotes and backslashes dropped, and holds no
$'...' escape and no brace list or range, is not scanned.

A word of the walk is the one Bash makes of it: its quotes removed (a $"..." locale string one,
its text as written), a backslash-newline dropped, a $'...' string's escapes decoded (\\x70,
\\160, \\u, \\cX), and, but for an assignment before a command's name, its unquoted brace lists
and ranges expanded into words ({pkill,-f,x} is pkill -f x; an empty one dropped; past 4096 words
it raises); one a $'...' escape or a range made is a Word, whose written keeps its
escapes and its range as they are written.
commands(text), which --commands prints as one JSON line each, yields a Command for each simple
command the text runs (simple_commands: those in a group, a substitution, a pipeline or a list
too): the assignments before its name, env's and an array element's (X[0]=1, its subscript one
bracket pair as Bash's lexer reads it there, blanks, quotes, nested brackets and operators in it,
kept as written: X[ 0 ]=1, X[;]=1) among them, since Bash runs the command after one it refuses;
its words from the name of what runs on, past the wrappers env, command, builtin, exec, nohup,
time, nice, ionice, stdbuf, timeout, setsid, sudo, doas, xargs, parallel, watch and flock with
their options (env's lone - among them; command's, and time's -p and --, take no value, so
command -p source runs source), numbers and flock's file, parallel's inputs after its ::: or
:::: left out but for those with a scheme (https://host/u), read as URLs; the wrappers it ran
behind, each its own words, the outermost first, with the command that ran its string, its find,
or the shell or source that ran its file; and how it was reached: directly, in a string a tool
runs, by find -exec, in a string watch or parallel join, as a shell's script file or by source.
A command string is walked in turn, its commands yielded after the command that runs it, where
the tool itself takes one: what watch and parallel join of their command's words (from the first
word that is no option, and the next too when an option may take that one), env's -S or
--split-string value with the words after it, and flock's -c or --command value, each after the
assignments before it, quoted; a shell's -c string (bash, sh, zsh, dash or ksh), su's -c, -C,
--command or --session-command, script's -c or --command, eval's words and trap's action (its
first operand past a --, when a signal follows it and it is no -); and each command find's -exec,
-execdir, -ok or -okdir runs is walked as a simple command of its own.
env's, flock's, su's and script's long options are taken by any prefix getopt_long takes as one
alone (su --comm), and their short ones in a cluster as getopt reads it (env -uSPATH is -u SPATH).
A shell with no -c or -s whose first operand, past its options (-o and -O, --rcfile and
--init-file with their value) and a -- or -, is a file, and source or . with one, run that file
with the words after it: the Command is that file and its words, never read.
plain_sequence(text) gives the text's Commands in the order Bash runs them, each with the
separator after it (&&, ||, ; for a semicolon or a newline, | for a pipe or |& to the next command
of its pipeline, or nothing at the end), when every pipeline of it is at its top level and each of
its segments one simple command, none holds a group, substitution, compound command or function,
none is sent to the background or run after ! or coproc, and no command of it runs a string, a
find -exec, a script file or a sourced file; else None.
places(text) maps each Command of the walk but a script file's or a sourced file's to each
Place it stands at: the text it is a simple
command of (the text walked, or a command string), the pipeline at that text's top level holding
it, and for a string whether the shell itself runs it (SAME: eval's, trap's action, with no
wrapper of its own but a bare command or builtin and not run by find -exec) or another process does
(CHILD), with the Place of the command that runs it; what find -exec runs stands where find does.
top_pipelines(text) gives each pipeline at the text's top level, in order, with its separator
after it and its Command when the shell runs that command itself, in its place: its one segment
one simple command, starting with none of the reserved words LEADING holds and defining no
function, and not sent to the background, so neither piped nor a group, an if, while or until
command, a function's definition, ! or coproc, nor a background job; a [[ ... ]] test does get one.
A command string is never walked again when it is the text being walked, and one nested deeper
than 20 strings raises, so a guard that walks it refuses.
Not walked: a command word built by a substitution ($(command -v curl)), a command given as one
string where its tool takes words (sudo -s escapes each word it passes its shell), a watch or
parallel command string after an option's value followed by another option (watch -n 5 -d '...'),
ssh's remote command (it runs on the other host), and a command another tool runs from its
arguments (nsenter, chroot, unshare, systemd-run, tmux send-keys, git rebase's --exec).
"""

import base64
import functools
import json
import os
import re
import shlex
import sys
from dataclasses import dataclass

# The characters that end a word outside quotes.
METACHARACTERS = frozenset(" \t\n;&|()<>")
# A word, from where it starts to a metacharacter.
WORD = re.compile(r"[^\s;&|()<>]+")
# A redirection operator where a word would start, with the fd or {name} before it.
REDIRECT = re.compile(r"(?:[0-9]+|\{[A-Za-z_]\w*\})?(?:&>>?|<<<|<<-?|<>|[<>]&|>\||>>|[<>])")
# A name and the [ that opens its subscript, where a word starts.
SUBSCRIPTED = re.compile(r"[A-Za-z_]\w*\[")
# A variable's assignment, where a word starts.
ASSIGNED = re.compile(r"[A-Za-z_]\w*\+?=")
# The reserved words after which another may come, each with the state it leaves: function's and
# coproc's name lets one follow, as do time's -p and the -- after either (Bash's
# reserved_word_acceptable).
OPENS = {word: True for word in ("!", "if", "then", "else", "elif", "do", "while", "until", "fi", "done")}
OPENS.update(function="name", coproc="coproc", time="time")
# The compound commands that open a frame to the reserved word that ends them, each its frame's kind
# and the state it starts with: for's and select's name comes first, and their frame is a "for"
# until its do makes it a loop, or a { ... } body, which Bash takes in place of do ... done, ends it.
COMPOUNDS = {"if": ("if", True), "while": ("loop", True), "until": ("loop", True), "for": ("for", "name")}
COMPOUNDS["select"] = COMPOUNDS["for"]
# The reserved words that end a compound command's frame, each with its frame's kind.
ENDS = {"fi": "if", "done": "loop"}
# A string the shell runs as a command: what follows a shell's -c, eval, env's -S or find's -exec.
RUNS_STRING = re.compile(
    r"(?<![\w.-])(?:(?:(?:ba|z|da|k)?sh|su|script|flock)(?:[ \t]+[^\s;&|]+)*?[ \t]+-[A-Za-z]*c[A-Za-z]*[ \t]+"
    r"|eval[ \t]+|env(?:[ \t]+[^\s;&|]+)*?[ \t]+(?:-[A-Za-z]*S[ \t]*|--split-string(?:=|[ \t]+))"
    r"|-(?:exec|execdir|ok|okdir)[ \t]+)"
)
OPENING = re.compile(r"^(?:--[ \t]+)?(?:\$?['\"])*")
QUOTED = re.compile(r"'([^']*)'|\"((?:[^\"\\]|\\.)*)\"")
# Where a piped command's text splits into simple commands, for each one's words after its first.
SIMPLE = re.compile(r"[;&|(){}`\n]")


@dataclass
class Heredoc:
    """A heredoc in its pipeline's segment: its marker, its body and closing line, whether quoted."""

    pipeline: int
    segment: int
    marker: tuple
    body: tuple
    end: int
    quoted: bool


@dataclass
class Reading:
    """A command's pipelines (each its parent's pipeline and segment, or None, and its segments'
    spans), its closed heredocs, its here-strings (each its pipeline, its segment, its word and that word as written),
    where its reading ended: past the ) that closes a group's reading, else the text's end, and
    each subscript read as one bracket pair in an assignment's place, where its word starts mapped
    to just past its ]."""

    pipelines: list
    heredocs: list
    strings: list
    end: int
    subscripts: dict


def _word(text, i):
    """The word at i as Bash reads it, its quotes removed: (word, quoted, end); word is None when a
    quote in it never closes."""
    out, quoted, n = [], False, len(text)
    while i < n and text[i] not in METACHARACTERS:
        c = text[i]
        if c == "\\":
            out.append(text[i + 1 : i + 2].replace("\n", ""))
            quoted, i = True, i + 2
        elif c in "'\"" or text.startswith("$'", i):
            ansi, close = c == "$", '"' if c == '"' else "'"
            j = i + 1 + ansi
            while j < n and text[j] != close:
                escaped = text[j + 1 : j + 2]
                if text[j] == "\\" and escaped and (ansi or (close == '"' and escaped in '\\"$`\n')):
                    out.append(escaped.replace("\n", ""))
                    j += 2
                else:
                    out.append(text[j])
                    j += 1
            if j >= n:
                return None, True, n
            quoted, i = True, j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out), quoted, i


def _past_blanks(text, i):
    """The first index at or after i that is no blank."""
    while text[i : i + 1] in (" ", "\t"):
        i += 1
    return i


def _pair_end(text, j, open_, close, flags=""):
    """Past the close that matches open_, read from j, just after open_, as Bash's
    parse_matched_pair reads it, or len(text) when none does. flags "esc" lets a backslash quote
    in '...' ($'...'), "first" ends at the first close (${...}), and "arith" reads only a $( whole
    (the span after (( or $((, P_ARITH). In a group ((...), ${...} or $[...]) a quote or backtick
    nests and a $(, ${ or $[ is read whole, a $( by the scan, as Bash's parse_comsub; in "..." a
    backtick, $(, ${ and $[ do; elsewhere only a backslash."""
    n, count, dollar = len(text), 1, False
    while j < n:
        ch = text[j]
        if open_ == "'":
            if ch == "'":
                return j + 1
            j += 2 if ch == "\\" and flags == "esc" else 1
            continue
        if ch == "\\":
            j, dollar = j + 2, False
            continue
        if ch == close:
            count -= 1
            if count == 0:
                return j + 1
        elif ch == open_ and flags != "first" and open_ != close:
            count += 1
        if open_ != close and ch in "'\"`":
            j = _pair_end(text, j + 1, ch, ch, "esc" if dollar and ch == "'" else "")
        elif open_ == '"' and ch == "`":
            j = _pair_end(text, j + 1, "`", "`")
        elif open_ != "`" and dollar and (ch == "(" or ch in "{[" and flags != "arith"):
            # Bash undoes the count its open added, which a ${...} never does.
            count -= open_ == ch and flags != "first"
            if ch == "(":
                j = _group_end(text, j + 1)
            else:
                j = _pair_end(text, j + 1, ch, "}" if ch == "{" else "]", "first" if ch == "{" else "")
        else:
            dollar, j = ch == "$" and not dollar, j + 1
            continue
        dollar = False
    return n


# _arith_end and _group_end keep their answers for the text being read, which read_command clears
# for each new one: deciding a (( reads each $( in it, whose reading decides each (( in that, so
# with no memo nested ((cmd) ) groups would take time doubling with each level.
@functools.lru_cache(maxsize=None)
def _arith_end(text, i):
    """The end of the arithmetic whose (( starts at i, or None when the ) closing its second ( is
    not right before another, as in ((cmd) ), which Bash reads as two subshells (parse_arith_cmd)."""
    end = _pair_end(text, i + 2, "(", ")", "arith")
    return end + 1 if text[end : end + 1] == ")" else None


@functools.lru_cache(maxsize=None)
def _group_end(text, j):
    """Past the ) that closes the group whose ( is just before j, as the scan reads it."""
    return read_command(text, j, group=True).end


def _closing(text, pos, word, tabs):
    """The start and end of the line at or after pos that closes a heredoc on word, or None."""
    while True:
        end = text.find("\n", pos)
        end = len(text) if end < 0 else end
        if (text[pos:end].lstrip("\t") if tabs else text[pos:end]) == word:
            return pos, end
        if end == len(text):
            return None
        pos = end + 1


def read_command(text, start=0, group=False):
    """The command's reading, as Reading says, from one pass over its text from start; with group,
    the reading of a group whose ( is just before start, ended by its )."""
    if not group:
        _arith_end.cache_clear()
        _group_end.cache_clear()
    pipelines, heredocs, strings, pending = [], [], [], []
    # Each group open at i: its kind (root, (, `, {, ${, [[, an array assignment's list, a case's
    # case-word, case-pattern or case-body, or a COMPOUNDS kind: if, for or loop), its pipeline,
    # where its segment starts, whether a pipe began that segment, the quote it sits in, whether a
    # reserved word may come next (True, False, or "name", "coproc", "time" or "time -p" after
    # function, coproc, time or time's -p; or "assign" where only assignments and redirections came
    # before in the command, so no reserved word may come but an element's assignment may, and
    # "target" where a redirection's target comes next in such a place), and that state for its
    # parent once it ends: a compound command's end lets one come, a word's part does not, but for
    # keeping its assignment's place.
    frames = []
    # Each arithmetic open at i, $((, $[ or ((, or an element's subscript in an assignment's place,
    # read only for the substitutions in it, which Bash runs: the depth of the frames it sits in,
    # where its closing )) or ] starts, where it ends, the quote to go back to after it, and the
    # state it leaves, or None for its word's: an arithmetic command lets a reserved word come, a
    # subscript keeps its assignment's place when its = follows.
    ariths = []
    subscripts = {}
    quote, i, n = None, start, len(text)

    def here():
        return frames[-1][1], len(pipelines[frames[-1][1]][1])

    def end_segment(at):
        pipelines[frames[-1][1]][1].append((frames[-1][2], at))

    def push(kind, at, resume=None, ends=False):
        pipelines.append((here() if frames else None, []))
        frames.append([kind, len(pipelines) - 1, at, False, resume, True, ends])

    def pop(at):
        end_segment(at)
        frame = frames.pop()
        if frames:
            frames[-1][5] = True if frame[6] else "assign" if frames[-1][5] == "assign" else False
        return frame[4]

    def next_pipeline(at, after):
        end_segment(at)
        pipelines.append((pipelines[frames[-1][1]][0], []))
        frames[-1][1:4] = [len(pipelines) - 1, after, False]
        frames[-1][5] = True

    def reserved():
        """Whether a reserved word may come here: never in an array assignment's list."""
        return frames[-1][0] != "array" and frames[-1][5] in (True, "coproc", "time", "time -p")

    def bodies(pos):
        """Read the pending heredocs' bodies from pos on, each up to its closing line, and return
        where the last closing line ends, or None when the first has none."""
        last = None
        for pipeline, segment, start, marker_end, word, quoted, tabs in pending:
            found = _closing(text, pos, word, tabs) if pos <= n else None
            if found is None:
                break
            heredocs.append(Heredoc(pipeline, segment, (start, marker_end), (pos, found[0]), found[1], quoted))
            pos, last = found[1] + 1, found[1]
        pending.clear()
        return last

    def word_at(at):
        """A word that is no reserved word starts at at, or goes on there: one may follow it only
        as function's or coproc's name, and a redirection's target keeps its assignment's place."""
        if at == 0 or text[at - 1] in METACHARACTERS:
            state = frames[-1][5]
            frames[-1][5] = "assign" if state == "target" else state in ("name", "coproc")

    push("(" if group else "root", start)
    while i < n and frames:
        c, kind = text[i], frames[-1][0]
        if quote in ("'", "$'"):
            if c == "\\" and quote == "$'":
                i += 2
                continue
            quote, i = None if c == "'" else quote, i + 1
            continue
        if c == "\\":
            word_at(i)
            i += 2
            continue
        if quote == '"':
            if text.startswith("$((", i) and (arith := _arith_end(text, i + 1)):
                ariths.append((len(frames), arith - 2, arith, '"', None))
                quote, i = None, i + 3
            elif text.startswith("$(", i) or text.startswith("${", i) or c == "`":
                push("`" if c == "`" else "(" if text[i + 1] == "(" else "${", i + 1 + (c == "$"), '"')
                quote, i = None, i + 1 + (c == "$")
            else:
                quote, i = None if c == '"' else quote, i + 1
            continue
        if ariths and ariths[-1][0] == len(frames):
            # In arithmetic only a quote, a $(, a backtick and a nested $(( are read, to its close.
            _, close, end, resume, after = ariths[-1]
            if i >= close:
                ariths.pop()
                quote, i = resume, max(i, end)
                if after is not None:
                    frames[-1][5] = after
            elif c in "'\"" or text.startswith("$'", i):
                quote, i = "$'" if c == "$" else c, i + 1 + (c == "$")
            elif text.startswith("$((", i) and (arith := _arith_end(text, i + 1)):
                ariths.append((len(frames), arith - 2, arith, None, None))
                i += 3
            elif text.startswith("$(", i) or c == "`":
                push("`" if c == "`" else "(", i + 1 + (c == "$"))
                i += 1 + (c == "$")
            else:
                i += 1
            continue
        if c in "'\"" or text.startswith("$'", i):
            word_at(i)
            quote, i = "$'" if c == "$" else c, i + 1 + (c == "$")
        elif text.startswith("$((", i) and (arith := _arith_end(text, i + 1)):
            word_at(i)
            ariths.append((len(frames), arith - 2, arith, None, None))
            i += 3
        elif text.startswith("$[", i):
            word_at(i)
            end = _pair_end(text, i + 2, "[", "]")
            ariths.append((len(frames), end - (text[end - 1 : end] == "]"), end, None, None))
            i += 2
        elif kind not in ("${", "[[") and text.startswith("((", i) and (arith := _arith_end(text, i)):
            # An arithmetic command, a compound one.
            ariths.append((len(frames), arith - 2, arith, None, True))
            i += 2
        elif text.startswith("$(", i) or text.startswith("${", i):
            word_at(i)
            push("(" if text[i + 1] == "(" else "${", i + 2)
            i += 2
        elif c == "`":
            if kind == "`":
                quote = pop(i)
            else:
                word_at(i)
                push("`", i + 1)
            i += 1
        elif kind == "${":
            # In ${...} quotes nest, and its first } ends it; nothing else is an operator.
            if c == "}":
                quote = pop(i)
            i += 1
        elif c == "#" and (i == 0 or text[i - 1] in " \t\n;&|()"):
            end = text.find("\n", i)
            i = n if end < 0 else end
        elif kind == "[[":
            # In [[ ... ]] nothing is an operator but its ]]; a newline reads the pending bodies.
            if text.startswith("]]", i) and text[i - 1] in METACHARACTERS and text[i + 2 : i + 3] in METACHARACTERS | {""}:
                pop(i)
                i += 1
            elif c == "\n" and pending:
                last = bodies(i + 1)
                if last is not None:
                    i = last
                    continue
            i += 1
        elif kind == "case-pattern" and c in "(|":
            # A pattern's opening parenthesis or its alternatives' bar.
            i += 1
        elif c == "(":
            # A subshell, a function's () or body, or a word's part: a process substitution, which
            # as a redirection's target keeps its assignment's place, or an array assignment's list.
            array = text[i - 1 : i] == "="
            substitution = array or text[i - 1 : i] in ("<", ">")
            if substitution and not array:
                frames[-1][5] = "assign" if frames[-1][5] == "target" else False
            push("array" if array else "(", i + 1, ends=not substitution)
            i += 1
        elif c == ")":
            if kind in ("(", "array"):
                quote = pop(i)
            else:
                # A case pattern's end, after which its command starts; else one Bash would refuse.
                next_pipeline(i, i + 1)
                if kind == "case-pattern":
                    frames[-1][0] = "case-body"
            i += 1
        elif c == "{" and reserved() and text[i + 1 : i + 2] in (" ", "\t", "\n") and (i == 0 or text[i - 1] in METACHARACTERS):
            push("{", i + 1, ends=True)
            i += 1
        elif c == "}" and kind == "{" and reserved() and text[i - 1] in METACHARACTERS and text[i + 1 : i + 2] in METACHARACTERS | {""}:
            pop(i)
            if frames and frames[-1][0] == "for":
                pop(i + 1)
            i += 1
        elif text.startswith("<<<", i):
            begin = _past_blanks(text, i + 3)
            word, _, end = _word(text, begin)
            if word is not None:
                strings.append((*here(), word, text[begin:end]))
            i = max(end, i + 3)
        elif text.startswith("<<", i):
            tabs = text.startswith("<<-", i)
            word, quoted, end = _word(text, _past_blanks(text, i + 2 + tabs))
            if word is not None and (word or quoted):
                pending.append((*here(), i, end, word, quoted, tabs))
                i = end
            else:
                i += 2
        elif c == "|" and text[i - 1 : i] != ">":
            if text.startswith("||", i):
                next_pipeline(i, i + 2)
                i += 2
            else:
                step = 2 if text.startswith("|&", i) else 1
                end_segment(i)
                frames[-1][2:4] = [i + step, True]
                frames[-1][5] = True
                i += step
        elif kind == "case-body" and text[i : i + 2] in (";;", ";&"):
            # A case item's end, after which the next pattern comes.
            step = 3 if text.startswith(";;&", i) else 2
            next_pipeline(i, i + step)
            frames[-1][0] = "case-pattern"
            i += step
        elif c in ";&\n" and not (c == "&" and (text[i - 1 : i] in (">", "<") or text[i + 1 : i + 2] == ">")):
            step = 2 if text[i : i + 2] in ("&&", ";;", ";&") else 1
            # A pipe at a line's end carries its pipeline on to the next line.
            if not (c == "\n" and frames[-1][3] and not text[frames[-1][2] : i].strip()):
                next_pipeline(i, i + step)
            if c == "\n" and pending:
                last = bodies(i + 1)
                if last is not None:
                    # The next segment starts after the bodies.
                    frames[-1][2], frames[-1][5], i = last, True, last
                    continue
            i += step
        else:
            # A word, read as a reserved word where one may come: case's, in after its word and
            # esac in place of a pattern, [[, and those after which another may come (OPENS).
            found = WORD.match(text, i) if i == 0 or text[i - 1] in METACHARACTERS else None
            word = found and found.group()
            if word == "in" and kind == "case-word":
                frames[-1][0] = "case-pattern"
            elif word == "esac" and (kind == "case-pattern" or (kind == "case-body" and reserved())):
                pop(i)
            elif word == "case" and reserved() and kind not in ("case-word", "case-pattern"):
                push("case-word", i + 4, ends=True)
            elif word == "[[" and reserved():
                push("[[", i + 2, ends=True)
            elif word in COMPOUNDS and reserved() and kind not in ("case-word", "case-pattern"):
                push(COMPOUNDS[word][0], i + len(word), ends=True)
                frames[-1][5] = COMPOUNDS[word][1]
            elif word == "do" and reserved() and kind == "for":
                frames[-1][0], frames[-1][5] = "loop", True
            elif word in ENDS and reserved() and kind == ENDS[word]:
                pop(i)
            elif word in OPENS and reserved():
                frames[-1][5] = OPENS[word]
            elif word == "-p" and frames[-1][5] == "time":
                frames[-1][5] = "time -p"
            elif word == "--" and frames[-1][5] in ("time", "time -p"):
                frames[-1][5] = True
            else:
                # In an assignment's place (Bash's assignment_acceptable), a redirection keeps it,
                # its target read as the next word, and Bash's lexer reads an element's subscript
                # as one bracket pair before it looks for an operator, so a separator, a comment or
                # a newline in it is part of the word.
                begins = i == 0 or text[i - 1] in METACHARACTERS
                place = (
                    begins
                    and kind not in ("case-word", "case-pattern", "array")
                    and (reserved() or frames[-1][5] == "assign")
                )
                redirect = place and REDIRECT.match(text, i)
                subscript = place and SUBSCRIPTED.match(text, i)
                pair = subscript and _pair_end(text, subscript.end(), "[", "]")
                if redirect and "<<" in redirect.group():
                    # A heredoc's or here-string's fd, whose operator its own branch reads.
                    i += redirect.group().index("<<")
                    continue
                if redirect and text[redirect.end() : redirect.end() + 1] != "(":
                    frames[-1][5] = "target"
                    i = redirect.end()
                    continue
                if pair and text[pair - 1] == "]":
                    frames[-1][5] = "assign" if text.startswith(("=", "+="), pair) else False
                    subscripts[i] = pair
                    ariths.append((len(frames), pair - 1, pair, None, frames[-1][5]))
                    i = subscript.end()
                    continue
                if word:
                    word_at(i)
                    if place and ASSIGNED.match(text, i):
                        frames[-1][5] = "assign"
                word = None
            i += len(word) if word else 1
    end = n if frames else i
    while frames:
        pop(n)
    return Reading(pipelines, heredocs, strings, end, subscripts)


def without_heredocs(command):
    """The command with each closed heredoc's marker and body left out, the rest of its marker's
    line kept."""
    reading = read_command(command)
    out, start = [], 0
    for begin, end in sorted([h.marker for h in reading.heredocs] + [(h.body[0] - 1, h.end) for h in reading.heredocs]):
        out.append(command[start:begin])
        start = end
    return "".join(out) + command[start:]


def _substitution(line):
    """Where the first command substitution ($( or a backtick) of an unquoted heredoc body's line
    starts, past each backslash and the character it escapes, as Bash reads the body, or None."""
    i = 0
    while i < len(line):
        if line[i] == "\\":
            i += 2
            continue
        if line.startswith("$(", i) or line[i] == "`":
            return i
        i += 1
    return None


def _fed(reading, shells, pipeline, segment):
    """Whether a shell may read what the segment's command writes or reads as its script."""
    while not any(shells[pipeline][segment:]):
        if reading.pipelines[pipeline][0] is None:
            return False
        pipeline, segment = reading.pipelines[pipeline][0]
    return True


def _runs_shell(command, start, end, bodies, subscripts, script=False):
    """Whether a simple command of the segment from start to end, or one it runs (in a string, by
    find -exec), is a shell that may read its script from stdin, as the header says; with script,
    not one given its -c string, which reads none (xargs -0 bash -c, given none, still may)."""
    for words in _segment_commands(command, start, end, bodies, subscripts):
        for found in _walk(words, command, 0, (), DIRECT):
            name = os.path.basename(found.words[0]) if found.words else ""
            if script and name in SHELLS and _given_string(found.words[1:]):
                continue
            if name in SHELLS or name == "source" or (name == "." and len(found.words) > 1):
                return True
    return False


def _given_string(args):
    """Whether a shell's arguments hold a -c option among its leading options, a word after it."""
    for k, arg in enumerate(args):
        if not re.fullmatch(r"-[A-Za-z]+", arg):
            return False
        if "c" in arg:
            return k + 1 < len(args)
    return False


def code_text(command):
    """The command's text as code: heredoc bodies out, run strings and fed text added, as the
    header says, its parts (code_parts) one per line."""
    return "\n".join(code_parts(command))


def code_parts(command):
    """The command's code text in parts: the command with its heredoc bodies out, then each string
    and fed text added, each a part of its own, so a walk of each alone leaves no quote, group or
    heredoc one opens to hide another, then the parts of each script it writes and runs."""
    return _code_parts(command, 0)


def _shell_segments(command, reading, bodies):
    """Of each segment of each pipeline of the command's reading, whether it runs a shell, and
    whether that shell may read its script from stdin, as two lists of lists."""
    shells = [
        [_runs_shell(command, s, e, bodies, reading.subscripts) for s, e in segments]
        for _, segments in reading.pipelines
    ]
    # A segment is a shell too when a group or substitution in it starts one, (bash) or >(bash),
    # since it reads the segment's stdin; a group's pipelines come after its parent's.
    # Of those, the ones that may read their script from stdin, which what echo or printf prints
    # into them is decoded for.
    scripts = [
        [_runs_shell(command, s, e, bodies, reading.subscripts, script=True) for s, e in segments]
        for _, segments in reading.pipelines
    ]
    for (parent, _), shell, script in reversed(list(zip(reading.pipelines, shells, scripts))):
        if parent is not None and any(shell):
            shells[parent[0]][parent[1]] = True
        if parent is not None and any(script):
            scripts[parent[0]][parent[1]] = True
    return shells, scripts


def _piped(reading, shells, scripts):
    """Each segment piped into a shell, as (its pipeline, its start, its end, whether that shell
    may read its script from stdin), once for each shell it is piped into."""
    for pipeline, ((_, segments), shell, script) in enumerate(zip(reading.pipelines, shells, scripts)):
        for k in range(1, len(segments)):
            if shell[k]:
                for s, e in segments[:k]:
                    yield pipeline, s, e, script[k]


def _piped_texts(command, s, e, script, bodies, subscripts):
    """What code_parts adds of the segment from s to e, piped into a shell: the text of each of its
    quoted strings and of each of its simple commands' words after the first, quotes dropped, and,
    when the shell may read its script from stdin, what its echo and printf commands print."""
    piped = command[s:e]
    added = [single or double for single, double in QUOTED.findall(piped)]
    for simple in SIMPLE.split(piped.replace("'", "").replace('"', "")):
        added += simple.split(None, 1)[1:]
    # What echo or printf prints into the pipe, decoded, as _writes reads it for a file.
    if script:
        for words in _segment_commands(command, s, e, bodies, subscripts):
            added += list(_printed(words))
    return added


def _expands(written, start=0, end=None):
    """Whether text as written holds a $ or a backtick the shell expands: one outside single
    quotes and not escaped; with start and end, one from start to end, the text before read for
    its quotes."""
    quote, i, end = None, 0, len(written) if end is None else end
    while i < end:
        c = written[i]
        if c == "\\":
            i += 2
            continue
        if quote is None and c == "'":
            close = written.find("'", i + 1)
            i = len(written) if close < 0 else close + 1
            continue
        if c == '"':
            quote = None if quote else '"'
        elif c in "$`" and i >= start:
            return True
        i += 1
    return False


def expanded_scripts(command):
    """The texts a shell the command runs reads as its script after the shell running the command
    expanded them, as code_parts adds them: the body of a heredoc under an unquoted marker; the
    word of a here-string that holds, as written, a $ or a backtick outside single quotes; and what
    code_parts adds of a segment piped into a shell whose text holds one so."""
    reading = read_command(command)
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    shells, scripts = _shell_segments(command, reading, bodies)
    out = [
        command[heredoc.body[0] : heredoc.body[1]]
        for heredoc in reading.heredocs
        if not heredoc.quoted and _fed(reading, shells, heredoc.pipeline, heredoc.segment)
    ]
    out += [
        word
        for pipeline, segment, word, written in reading.strings
        if _fed(reading, shells, pipeline, segment) and _expands(written)
    ]
    for _, s, e, script in _piped(reading, shells, scripts):
        if _expands(command[s:e]):
            out += _piped_texts(command, s, e, script, bodies, reading.subscripts)
    return [text for text in out if text]


def expanded_strings(command):
    """The command strings code_parts adds of the command (a shell's -c, eval's and the rest
    RUNS_STRING finds) that the shell running the command expands first: those whose word as
    written holds a $ or a backtick outside single quotes, read with the quotes of its line before
    it, so a string inside a double-quoted one is expanded too."""
    out = []
    for match in RUNS_STRING.finditer(command):
        start = match.end()
        start += len(dashes.group()) if (dashes := re.match(r"--[ \t]+", command[start:])) else 0
        line = command.rfind("\n", 0, match.start()) + 1
        stop = command.find("\n", start)
        stop = len(command) if stop < 0 else stop
        end = min(_command_word(command, start, stop)[1], stop)
        if _expands(command[line:end], start - line):
            out.append(OPENING.sub("", command[match.end() : stop]))
    return [text for text in out if text]


def expanding_words(command):
    """The words of the command's simple commands, in every pipeline, as simple_commands reads them,
    whose text as written holds a $ or a backtick the shell expands (_expands)."""
    reading = read_command(command)
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    found = []
    for _, segments in reading.pipelines:
        for start, end in segments:
            _segment_commands(command, start, end, bodies, reading.subscripts, expanding=found)
    return found


def _code_parts(command, depth, unread=None):
    """code_parts of a command, or of a script written or a text decoded depth deep in one; with
    an unread list, the words of each decoder whose output a shell reads and whose input it cannot
    decode are appended to it (undecoded)."""
    if depth > DEPTH:
        raise ValueError(f"a written script nested deeper than {DEPTH}")
    reading = read_command(command)
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    shells, scripts = _shell_segments(command, reading, bodies)
    out, start, fed_bodies = [], 0, []
    for heredoc in reading.heredocs:
        lines = command[heredoc.body[0] : heredoc.body[1]].split("\n")[:-1]
        if _fed(reading, shells, heredoc.pipeline, heredoc.segment):
            code = lines
            fed_bodies.append(command[heredoc.body[0] : heredoc.body[1]])
        elif heredoc.quoted:
            code = []
        else:
            code = [line[found:] for line in lines if (found := _substitution(line)) is not None]
        out += [command[start : heredoc.body[0] - 1]] + ["\n" + line for line in code]
        start = heredoc.end
    text = "".join(out) + command[start:]
    # One pass finds a string inside another too, since a quote before a shell or eval is no
    # word character: bash -c "bash -c 'x'" adds both strings. Each is added to its line's end
    # only: its later lines already start lines of the text.
    added = [OPENING.sub("", text[match.end() :].split("\n", 1)[0]) for match in RUNS_STRING.finditer(text)]
    fed = [word for pipeline, segment, word, _ in reading.strings if _fed(reading, shells, pipeline, segment)]
    for _, s, e, script in _piped(reading, shells, scripts):
        fed += _piped_texts(command, s, e, script, bodies, reading.subscripts)
    parts = [text] + [inner for inner in added + fed if inner]
    # The texts a shell reads that hold commands of their own: the command, whose walk reads each
    # string it runs, each heredoc body a shell reads, and each fed here-string and piped text.
    parts += _decoded_parts([command] + fed_bodies + fed, depth, unread)
    return parts + _scripts(command, reading, parts, depth, unread)


def blank_heredocs(part):
    """A part of the command's code text, with the operator and marker of each heredoc it still
    opens blanked, so a walk reads every line of it as code: a body a shell reads, kept whole, and
    the lines after a heredoc whose body is left out."""
    out, start = [], 0
    for heredoc in sorted(read_command(part).heredocs, key=lambda heredoc: heredoc.marker[0]):
        begin, end = heredoc.marker
        out += [part[start:begin], " " * (end - begin)]
        start = end
    return "".join(out) + part[start:]


def _scripts(command, reading, parts, depth, unread=None):
    """The code parts of each script the command writes to a file (_writes) and runs, as the header
    says: each file's pieces joined in the order they were found, as written and with echo's
    escapes decoded, each a script read by code_parts in its turn, whose runs count too."""
    pieces = {}
    writes = _writes(command, reading) + [found for part in parts[1:] for found in _writes(part)]
    for file, piece in writes:
        found = pieces.setdefault(os.path.normpath(file), []) if file else [piece]
        if piece not in found:
            found.append(piece)
    if not pieces:
        return []
    runs = _runs([command], blank=False) | _runs(parts)
    out, kept = [], set()
    while new := [file for file in pieces if file in runs and file not in kept]:
        for file in new:
            kept.add(file)
            written = ["".join(piece[variant] for piece in pieces[file]) for variant in (0, -1)]
            for script in dict.fromkeys(written):
                found = _code_parts(script, depth + 1, unread)
                out += found
                runs |= _runs(found)
    return out


def _runs(texts, blank=True):
    """Each file the texts may run as a script, normalized: the first word of each Command their
    walk yields, a shell's script file and a sourced file among them; with blank, each text is a
    code part, whose open heredocs are blanked first."""
    return {
        os.path.normpath(found.words[0])
        for text in texts
        for found in commands(blank_heredocs(text) if blank else text)
        if found.words and found.words[0]
    }


# The commands that decode base64, by their basename: GNU's and macOS's base64, Homebrew's gbase64,
# basenc with --base64, and openssl's base64 and enc with -base64 or -a.
DECODERS = frozenset(("base64", "gbase64", "basenc", "openssl"))
# A base64 text as GNU base64 -d reads it whole, its newlines dropped: four characters a group, the
# last padded; any other text it stops at, having printed what it read so far.
BASE64 = re.compile(r"(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?")
# openssl's options that decode base64 and read it from stdin, and nothing else.
OPENSSL_BASE64 = frozenset(("-d", "-a", "-A", "-base64"))
# A word that holds a command or process substitution, whose output may be the word's text.
SUBSTITUTION = re.compile(r"\$\(|`|[<>]\(")
# What may spell a decoder's name otherwise in a text that does not hold it plainly: a $'...'
# escape, or a brace list or range; as bin/hooks/command-guard's trigger words read it.
SPELLED = re.compile(r"\$'|\{.*(?:,|\.\.).*\}", re.S)


def _decoder(words):
    """Whether the command's words, past its wrappers, decode base64: None when they do not, True
    when they decode what they read on stdin, False when they read a file (an operand but -, macOS's
    -i or --input with one, openssl's -in) or openssl does more than decode (a cipher, a key)."""
    if not words or os.path.basename(words[0]) not in DECODERS:
        return None
    name, args = os.path.basename(words[0]), list(words[1:])
    if name == "openssl":
        armored = args[:1] == ["base64"] or (args[:1] == ["enc"] and bool({"-a", "-base64"} & set(args)))
        if not armored or "-d" not in args:
            return None
        return all(word in OPENSSL_BASE64 for word in args[1:])
    if name == "basenc":
        if "--base64" not in args:
            return None
        args.remove("--base64")
    decode, files, k = False, [], 0
    while k < len(args):
        word, k = args[k], k + 1
        if word == "--":
            files += args[k:]
            break
        if word.startswith("--"):
            option, joined, _ = word[2:].partition("=")
            if option and "decode".startswith(option):
                decode = True
            elif option == "i" or (len(option) > 1 and "input".startswith(option)):
                # macOS's --input, or --i, which GNU reads as --ignore-garbage: a file either way.
                files.append(option)
            elif option and any(long.startswith(option) for long in ("wrap", "break", "output")) and not joined:
                k += 1
        elif word.startswith("-") and word != "-":
            for j, letter in enumerate(word[1:], 2):
                decode = decode or letter in "dD"
                if letter == "i" and j < len(word):
                    # macOS's -i takes a file, joined; alone, GNU reads it as --ignore-garbage.
                    files.append(word[j:])
                    break
                if letter in "wbo":
                    # GNU's -w, macOS's -b and -o take a value, the rest of the word or the next.
                    k += j == len(word)
                    break
        elif word != "-":
            files.append(word)
    if not decode:
        return None
    return not files


def _single(text, reading, bodies, start, end):
    """The segment's one simple command's words past its wrappers, with its redirections and the
    words of each wrapper, or None when it holds a compound command, a group or more than one
    simple command."""
    first = text[start:end].split(None, 1)[:1]
    if not first or first[0] in COMPOUND or first[0].startswith("("):
        return None
    redirects = []
    simple = _segment_commands(text, start, end, bodies, reading.subscripts, redirects)
    if len(simple) != 1:
        return None
    _, words, _, wrappers = _command(simple[0])
    return words, redirects, wrappers


# The wrappers that pass their stdin on to the command they run as its arguments, not its stdin.
ARGUMENT_WRAPPERS = frozenset(("xargs", "parallel"))


def _argued(wrappers):
    """Whether a wrapper passes its stdin on as the command's arguments (ARGUMENT_WRAPPERS)."""
    return any(os.path.basename(wrapper[0]) in ARGUMENT_WRAPPERS for wrapper in wrappers)


def _stdin(text, reading, bodies, pipeline, segment, redirects):
    """What the segment's command reads on stdin, as variants, when the text says it plainly: its
    one here-string or heredoc, or the output of the command piped into it; None for a file, a
    variable or a substitution the shell expands into it, another fd's text or any other command,
    cat with an option but -u, or a command xargs or parallel runs, which reads its input as
    arguments."""
    inputs = []
    for operator, _ in redirects:
        fd, kind = re.fullmatch(r"([0-9]*|\{\w+\})(.*)", operator).groups()
        if kind.startswith("<"):
            if fd not in ("", "0") or kind not in TEXT_REDIRECTIONS:
                return None
            inputs.append(kind)
    if len(inputs) > 1:
        return None
    here = (pipeline, segment)
    for heredoc in reading.heredocs:
        if (heredoc.pipeline, heredoc.segment) == here:
            body = text[heredoc.body[0] : heredoc.body[1]]
            if not heredoc.quoted and _expands(body):
                return None
            if text.startswith("<<-", heredoc.marker[0]):
                body = re.sub(r"(?m)^\t+", "", body)
            return (body,)
    for p, s, word, written in reading.strings:
        if (p, s) == here:
            return None if _expands(written) else (word + "\n",)
    if inputs or segment == 0:
        return None
    start, end = reading.pipelines[pipeline][1][segment - 1]
    single = _single(text, reading, bodies, start, end)
    if single is None or _expands(text[start:end]):
        return None
    words, before, wrappers = single
    if any(">" in operator for operator, _ in before) or _argued(wrappers):
        return None
    name = os.path.basename(words[0]) if words else ""
    if name in ("echo", "printf"):
        return _printed(words) or None
    # cat -E, -A, -n and the rest change the text; -u and - leave it as it is.
    if name == "cat" and all(word in ("-", "-u") for word in words[1:]):
        return _stdin(text, reading, bodies, pipeline, segment - 1, before)
    return None


def _reaches(reading, shells, pipeline, segment):
    """Where the segment's output goes straight: "shell" when the next segment of its pipeline, or
    of the one around the group or substitution it ends, is a shell; "top" when it ends each
    pipeline out to the text's top level; None when it goes to another command first."""
    while True:
        parent, segments = reading.pipelines[pipeline]
        if segment + 1 < len(segments):
            return "shell" if shells[pipeline][segment + 1] else None
        if parent is None:
            return "top"
        pipeline, segment = parent


def _base64_texts(variants):
    """What each variant decodes to as base64 text, as UTF-8; None when one is no whole base64 text
    or decodes to no UTF-8 text or to one holding a NUL, which the guard cannot read."""
    out = []
    for variant in variants:
        compact = variant.replace("\n", "")
        if not BASE64.fullmatch(compact):
            return None
        try:
            decoded = base64.b64decode(compact).decode("utf-8")
        except ValueError:
            return None
        # Bash drops a NUL from a script it reads and from a substitution, and another shell may
        # not, so a text holding one is read as no shell reads it.
        if "\0" in decoded:
            return None
        out.append(decoded)
    return tuple(dict.fromkeys(out))


def _decodes(text, word=False, alone=True):
    """Each decoder of the text whose output a shell may read as code, as (its words, what its input
    decodes to as variants, or None when the guard cannot read it): one piped into a shell (_fed);
    with word, the text being a command's word, one whose output the word holds too, read again
    with each run of blanks and newlines as one space. Its input is read only when its output goes
    straight to that shell or word (_reaches), and for a word, when it stands alone (_alone, given
    as alone) and no other command's output is printed into it beside the decoder's (_shares); a
    decoder xargs or parallel runs is unread."""
    reading = read_command(text)
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    shells, _ = _shell_segments(text, reading, bodies)
    found = []
    for k, (_, segments) in enumerate(reading.pipelines):
        for i, (start, end) in enumerate(segments):
            single = _single(text, reading, bodies, start, end)
            if not single:
                continue
            words, reads = single[0], _decoder(single[0])
            if _argued(single[2]):
                # Under xargs or parallel a decoder reads its input as arguments, and the wrapper's
                # options may hide its name: any decoder among their words is unread.
                every = [held for wrapper in single[2] for held in wrapper] + list(words)
                at = [j for j, held in enumerate(every) if _decoder(every[j:]) is not None]
                words, reads = (every[at[0] :], False) if at else (words, None)
            if reads is None or not (word or _fed(reading, shells, k, i + 1)):
                continue
            reach = _reaches(reading, shells, k, i)
            if not word and reach == "top":
                # Its output is a word of the shell's command, which the word scan reads.
                continue
            straight = reach in ("shell", "top")
            if word and (not alone or _shares(reading, k)):
                straight = False
            source = _stdin(text, reading, bodies, k, i, single[1]) if reads and straight else None
            decoded = None if source is None else _base64_texts(source)
            if word and decoded is not None:
                # An unquoted word is split at blanks and newlines, which eval joins with spaces.
                decoded = tuple(dict.fromkeys(v for d in decoded for v in (d, re.sub(r"[ \t\n]+", " ", d))))
            found.append((tuple(words), decoded))
    return found


def _shares(reading, pipeline):
    """Whether another pipeline stands beside the pipeline, or beside a group or substitution it is
    in, so that the word around prints their output with its own."""
    while pipeline is not None:
        parent = reading.pipelines[pipeline][0]
        if sum(1 for other, _ in reading.pipelines if other == parent) > 1:
            return True
        pipeline = parent[0] if parent else None
    return False


def _may_decode(text):
    """Whether the text may run a decoder: it names base64 or openssl with its line continuations,
    quotes and backslashes removed, or may spell a name otherwise (SPELLED)."""
    plain = re.sub(r"[\'\"\\]", "", text.replace("\\\n", "").replace('$"', '"'))
    return "base64" in plain or "openssl" in plain or SPELLED.search(text) is not None


def _alone(word, found):
    """Whether the word, a Command's, is one substitution and nothing else, and the Command has no
    other word, or the word is a process substitution a shell runs or sources (SCRIPT, SOURCE)."""
    opener = next((held for held in ("$(", "<(", ">(", "`") if word.startswith(held)), None)
    if opener is None:
        return False
    inner = [segment for parent, segments in read_command(word).pipelines if parent == (0, 0) for segment in segments]
    if not inner:
        return False
    start, end = min(s for s, _ in inner), max(e for _, e in inner)
    if word[len(opener) : start].strip() or word[end:].strip() != ("`" if opener == "`" else ")"):
        return False
    script = found.reached in (SCRIPT, SOURCE) and opener in ("<(", ">(") and found.words[0] == word
    return len(found.words) == 1 or script


def _decoded_parts(sources, depth, unread):
    """The code parts of what each decoder in the sources decodes to (_decodes), read by code_parts
    in its turn: in each text their walk walks, and in each word of a command that holds a
    substitution and runs as code, its name (a shell's script and a sourced file among them) and, in
    a string a tool runs, any word, which the shell around may have expanded before the string is
    read. A word's decoder is read only when the word is that one substitution and the command has
    no other word, which Bash would join to its output, but for a process substitution a shell runs
    as its script or sources, whose other words are its arguments (_alone). The words of each
    decoder the guard cannot read are appended to unread."""
    texts, words = [], []
    for source in filter(_may_decode, sources):
        for found in _commands(source, 0, (), DIRECT, texts):
            code = found.words if found.reached in (STRING, JOINED) else found.words[:1]
            words += [(held, _alone(held, found)) for held in code if SUBSTITUTION.search(held)]
    found = [decoded for text in dict.fromkeys(texts) for decoded in _decodes(text)]
    found += [
        decoded for held, alone in dict.fromkeys(words) for decoded in _decodes(held, word=True, alone=alone)
    ]
    out, scripts = [], {}
    for decoder, decoded in found:
        if decoded is None:
            if unread is not None and decoder not in unread:
                unread.append(decoder)
            continue
        scripts.update(dict.fromkeys(decoded))
    for script in scripts:
        out += _code_parts(script, depth + 1, unread)
    return out


def undecoded(command):
    """The words of each base64 decoder whose output a shell may read as code and whose input the
    guard cannot decode, over every code part of the command (code_parts), as the header says."""
    unread = []
    _code_parts(command, 0, unread)
    return unread


def _writes(text, reading=None):
    """Each file the text writes a piece of text to, with that piece as variants (as written, and
    decoded as another echo would), in the order found: a heredoc's body, a here-string, what echo
    and printf print and what a base64 decoder decodes from a literal (_written_decode), when the output of their pipeline segment, of a later segment it is
    piped into, or of a segment holding the group or compound command it stands in, goes to a file
    (> f, >> f, >| f, &> f, >& f, 1> f, or tee's files)."""
    reading = reading or read_command(text)
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    own, simple = [], []
    for _, segments in reading.pipelines:
        own.append([])
        simple.append([])
        for start, end in segments:
            redirects = []
            found = _segment_commands(text, start, end, bodies, reading.subscripts, redirects)
            files = [target for operator, target in redirects if _to_file(operator, target)]
            for words in found:
                _, words, _, _ = _command(list(words))
                if words and os.path.basename(words[0]) == "tee":
                    files += _tee_files(words[1:])
            own[-1].append(files)
            simple[-1].append(found)

    def reached(pipeline, segment):
        files = []
        while True:
            files += [file for later in own[pipeline][segment:] for file in later]
            if reading.pipelines[pipeline][0] is None:
                return files
            pipeline, segment = reading.pipelines[pipeline][0]

    pieces = []
    for heredoc in reading.heredocs:
        lines = text[heredoc.body[0] : heredoc.body[1]].split("\n")[:-1]
        body = "".join(line + "\n" for line in lines)
        pieces += [(file, (body,)) for file in reached(heredoc.pipeline, heredoc.segment)]
    for pipeline, segment, word, _ in reading.strings:
        pieces += [(file, (word + "\n",)) for file in reached(pipeline, segment)]
    decodes = _may_decode(text)
    for pipeline, segments in enumerate(simple):
        for segment, found in enumerate(segments):
            files = reached(pipeline, segment)
            for words in found if files else ():
                printed = _printed(words)
                pieces += [(file, printed) for file in files if printed]
            if files and decodes:
                decoded = _written_decode(text, reading, bodies, pipeline, segment)
                pieces += [(file, decoded) for file in files if decoded]
    return pieces


def _written_decode(text, reading, bodies, pipeline, segment):
    """What the segment's base64 decoder writes, as variants, when it decodes a literal (_stdin and
    _base64_texts); None for any other segment."""
    single = _single(text, reading, bodies, *reading.pipelines[pipeline][1][segment])
    if not single or _argued(single[2]) or not _decoder(single[0]):
        return None
    source = _stdin(text, reading, bodies, pipeline, segment, single[1])
    return None if source is None else _base64_texts(source)


def _to_file(operator, target):
    """Whether a redirection sends standard output to the file target."""
    fd, operator = re.fullmatch(r"([0-9]*|\{\w+\})(.*)", operator).groups()
    if operator in ("&>", "&>>"):
        return not fd
    if operator in (">", ">>", ">|"):
        return fd in ("", "1")
    return operator == ">&" and fd in ("", "1") and not re.fullmatch(r"[0-9]*-?", target)


def _tee_files(args):
    """tee's files: its operands, past its options up to a --."""
    files, options = [], True
    for word in args:
        if options and word == "--":
            options = False
        elif not (options and word.startswith("-") and word != "-"):
            files.append(word)
    return files


# An escape echo -e, printf's format and its %b decode: \c ends the output, octal is \0 and up to
# three digits for echo and %b, one to three for the format, and \x, \u and \U take hex digits.
ESCAPE = re.compile(
    r"\\(?:([abeEfnrtv\\'\"?])|(0[0-7]{0,3}|[0-7]{1,3})|x([0-9A-Fa-f]{1,2})|u([0-9A-Fa-f]{1,4})"
    r"|U([0-9A-Fa-f]{1,8})|(c))"
)
ESCAPES = dict(zip("abeEfnrtv", "\a\b\x1b\x1b\f\n\r\t\v"))
# A conversion of printf's format: %% or one with its flags, width and precision.
CONVERSION = re.compile(r"%(?:%|[-+ #0']*(\*|[0-9]*)(?:\.(\*|[0-9]*))?([A-Za-z]))")


def _decoded(text, format_=False):
    """The text with its escapes decoded, as echo -e and %b do it, or as printf's format does with
    format_ (its octal needs no leading 0); and whether a \\c ended it."""
    out, i = [], 0
    for found in ESCAPE.finditer(text):
        out.append(text[i : found.start()])
        i = found.end()
        plain, octal, hex_, short, long_, stop = found.groups()
        if stop:
            return "".join(out), True
        if plain:
            out.append(ESCAPES.get(plain, plain))
        elif octal is not None:
            if not format_ and not octal.startswith("0"):
                out.append(found.group())
            else:
                digits = octal[1:] if not format_ and octal.startswith("0") else octal
                out.append(chr(int(digits or "0", 8) & 0xFF))
        else:
            code = int(hex_ or short or long_, 16)
            out.append(chr(code) if code < 0x110000 else found.group())
    return "".join(out) + text[i:], False


def _printed(words):
    """What echo or printf prints with words, past its wrappers, as variants: echo's text as written
    and decoded, as another shell's echo or echo -e decodes it; printf's output, its format used
    again while its arguments last, a string's precision cutting it; empty for any other command, or printf -v, which prints none."""
    _, words, _, _ = _command(list(words))
    if not words:
        return ()
    name, args = os.path.basename(words[0]), words[1:]
    if name == "echo":
        flags = ""
        while args and re.fullmatch(r"-[neE]+", args[0]):
            flags += args.pop(0)[1:]
        text = " ".join(args)
        decoded, stopped = _decoded(text)
        end = "" if "n" in flags or stopped else "\n"
        if flags.rfind("e") > flags.rfind("E"):
            return (decoded + end,)
        return tuple(dict.fromkeys((text + ("" if "n" in flags else "\n"), decoded + end)))
    if name != "printf":
        return ()
    if args[:1] == ["--"]:
        args = args[1:]
    if not args or args[0].startswith("-v"):
        return ()
    form, values, out = args[0], args[1:], []
    while True:
        used, i = 0, 0
        for found in CONVERSION.finditer(form):
            literal, stopped = _decoded(form[i : found.start()], format_=True)
            out.append(literal)
            if stopped:
                return ("".join(out),)
            i = found.end()
            width, precision, kind = found.groups()
            if found.group() == "%%":
                out.append("%")
                continue
            used += width == "*"
            limit = precision
            if precision == "*":
                limit = values[used] if used < len(values) else ""
                used += 1
            value = values[used] if used < len(values) else ""
            used += 1
            # A precision cuts a string's output: one that is no number is 0, a negative one none.
            cut = None
            if limit is not None and not limit.startswith("-"):
                cut = int(limit) if limit.isdigit() else 0
            if kind == "b":
                value, stopped = _decoded(value)
                out.append(value[:cut])
                if stopped:
                    return ("".join(out),)
            else:
                quoted = shlex.quote(value) if kind == "q" and value else value
                out.append(value[:1][:cut] if kind == "c" else quoted[:cut] if kind in "sq" else quoted)
        literal, stopped = _decoded(form[i:], format_=True)
        out.append(literal)
        values = values[used:]
        if stopped or not used or not values:
            return ("".join(out),)


# The reserved words a simple command's words may start with, which are no part of it.
LEADING = frozenset(
    ("!", "{", "}", "if", "then", "else", "elif", "fi", "do", "done", "while", "until", "esac",
     "coproc")
)
# The words where a segment starts a compound command or a group, which is no one simple command.
COMPOUND = LEADING | frozenset(("for", "case", "select", "function", "[[", "(("))


def _closed(text, i, j, end):
    """Whether the quote opened at i and read to j, just past what closes it, closes before end."""
    return i + 1 < j <= end and text[j - 1] == text[i]


def _command_word(text, i, end):
    """The word at i, before end, as a command's argument, and where it ends: its quotes removed,
    as _word reads them, but for a quote's text holding $ or a backtick and a substitution, $(...),
    `...`, ${...}, $((...)) or $[...], which are kept as written, so a word built by one still holds
    its $ or backtick (in a double quote holding one, an escaped double quote or backslash is
    undone all the same, an escaped $ or backtick kept), a $"..." read as a double quote; a $'...'
    string's escapes are decoded as Bash decodes them, and a word one changed is a Word whose
    written keeps them; a quote that does not close before end ends the word, and the segment with
    it (end is where it returns):
    code_text adds a -c string's line with its closing quote left on, and what follows that quote
    is the outer command's, never the string's."""
    out, kept = [], []
    while i < end:
        c = text[i]
        if c in METACHARACTERS:
            if c != "(" or not out or text[i - 1] != "=":
                break
            # An array assignment's list.
            j = _group_end(text, i + 1)
        elif c == "\\":
            out.append(text[i + 1 : i + 2].replace("\n", ""))
            kept.append(out[-1])
            i += 2
            continue
        elif text.startswith("$((", i) and (arith := _arith_end(text, i + 1)):
            j = arith
        elif text.startswith("$(", i):
            j = _group_end(text, i + 2)
        elif text.startswith("${", i):
            j = _pair_end(text, i + 2, "{", "}", "first")
        elif text.startswith("$[", i):
            j = _pair_end(text, i + 2, "[", "]")
        elif c == "`":
            j = _pair_end(text, i + 1, "`", "`")
        elif c in "'\"" or text.startswith(("$'", '$"'), i):
            # A $"..." locale string is a double quote, its text as written in the C locale.
            dollar = c == "$"
            mark = text[i + 1] if dollar else c
            ansi = dollar and mark == "'"
            j = _pair_end(text, i + 1 + dollar, mark, mark, "esc" if ansi else "")
            if not _closed(text, i + dollar, j, end):
                i = end
                break
            inner = text[i + 1 + dollar : j - 1]
            if mark == '"':
                # One holding $ or a backtick keeps its escaped ones, so it still holds one.
                escaped = r"\\([\\\"])" if "$" in inner or "`" in inner else r"\\([\\\"$`])"
                inner = re.sub(escaped, r"\1", inner).replace("\\\n", "")
            kept.append(inner)
            out.append(_ansi(inner) if ansi else inner)
            i = j
            continue
        else:
            out.append(c)
            kept.append(c)
            i += 1
            continue
        out.append(text[i : min(j, end)])
        kept.append(out[-1])
        i = j
    word, written = "".join(out), "".join(kept)
    return (word if word == written else Word.of(word, written)), i


class Word(str):
    """A word of the walk that Bash makes otherwise than it is written, by a $'...' escape or a
    brace range: written is the word as written, its quotes removed and its escapes kept, by which
    a reader that does not follow such a word (delete_rules.py) names it."""

    written = None

    @classmethod
    def of(cls, word, written):
        made = cls(word)
        made.written = written
        return made


def _ansi(text):
    """A $'...' string's text with its escapes decoded, as Bash's ansicstr decodes them: \\cX a
    control character, octal one to three digits, \\x one or two hex digits, \\u four, \\U eight."""
    out, i = [], 0
    while (k := text.find("\\", i)) >= 0:
        out.append(text[i:k])
        found = ESCAPE.match(text, k)
        if found is None:
            out.append(text[k : k + 2])
            i = k + 2
            continue
        plain, octal, hex_, short, long_, control = found.groups()
        i = found.end()
        if control:
            following = text[i : i + 1]
            out.append(chr(ord(following) & 0x1F) if following else "\\c")
            i += len(following)
        elif plain:
            out.append(ESCAPES.get(plain, plain))
        elif octal is not None:
            digits = octal[:3]
            out.append(chr(int(digits, 8) & 0xFF))
            i = k + 1 + len(digits)
        else:
            code = int(hex_ or short or long_, 16)
            out.append(chr(code) if code < 0x110000 else found.group())
    return "".join(out) + text[i:]


# A $'...' string in a command's text, its escaped characters inside it.
ANSI_STRING = re.compile(r"\$'((?:[^'\\]|\\.)*)'", re.S)


def unquoted(text):
    """The text as Bash reads the names in it: its line continuations (a backslash-newline)
    dropped, each $'...' string's escapes decoded, the $ of each $"..." dropped, and its quotes and
    backslashes removed; so a name spelled with them (cdable_v''ars, C\\DPATH, $'\\x65xtglob') is
    the name, though the text's words may run together."""
    text = ANSI_STRING.sub(lambda found: _ansi(found.group(1)), text.replace("\\\n", ""))
    return re.sub(r"['\"\\]", "", text.replace('$"', '"'))


# The most words one word's brace expansion may give; past it the walk raises, so a guard refuses.
MAX_BRACED = 4096
# A brace range's ends: two whole numbers, or two letters, and an optional step.
RANGE = re.compile(
    r"([-+]?[0-9]+)\.\.([-+]?[0-9]+)(?:\.\.([-+]?[0-9]+))?|([A-Za-z])\.\.([A-Za-z])(?:\.\.([-+]?[0-9]+))?"
)


def _brace_marks(raw):
    """Where the {, , and } of a word's text stand outside its quotes, escapes, substitutions and
    parameters, the only ones Bash's brace expansion reads."""
    marks, i, n = [], 0, len(raw)
    while i < n:
        c = raw[i]
        if c == "\\":
            i += 2
        elif raw.startswith("$((", i) and (arith := _arith_end(raw, i + 1)):
            i = arith
        elif raw.startswith("$(", i):
            i = _group_end(raw, i + 2)
        elif raw.startswith("${", i):
            i = _pair_end(raw, i + 2, "{", "}", "first")
        elif raw.startswith("$[", i):
            i = _pair_end(raw, i + 2, "[", "]")
        elif c == "`":
            i = _pair_end(raw, i + 1, "`", "`")
        elif raw.startswith("$'", i):
            i = _pair_end(raw, i + 2, "'", "'", "esc")
        elif c in "'\"":
            i = _pair_end(raw, i + 1, c, c)
        else:
            if c in "{,}":
                marks.append(i)
            i += 1
    return marks


def _range(body):
    """A brace range's words, as Bash's brace expansion gives them, or None when body is none."""
    found = RANGE.fullmatch(body)
    if not found:
        return None
    first, last, step, low, high, letter_step = found.groups()
    step = abs(int(step or letter_step or 1)) or 1
    if first is not None:
        a, b = int(first), int(last)
        padded = re.match(r"[-+]?0[0-9]", first) or re.match(r"[-+]?0[0-9]", last)
        width = max(len(first), len(last)) if padded else 0
        values = range(a, b + 1, step) if a <= b else range(a, b - 1, -step)
        if len(values) > MAX_BRACED:
            raise ValueError(f"a brace expansion longer than {MAX_BRACED} words")
        return [f"{value:0{width}d}" if width else str(value) for value in values]
    a, b = ord(low), ord(high)
    values = range(a, b + 1, step) if a <= b else range(a, b - 1, -step)
    return [chr(value) for value in values]


def _braced(raw):
    """A word's text brace-expanded as Bash expands it, each piece still as written, and whether a
    range made any: its first {...} holding a , outside a nested one, or a range, expanded, then
    each piece in turn; a { with neither is a character of the word."""
    marks = _brace_marks(raw)
    for k, start in enumerate(marks):
        if raw[start] != "{":
            continue
        depth, commas, close = 0, [], None
        for mark in marks[k:]:
            if raw[mark] == "{":
                depth += 1
            elif raw[mark] == "}":
                depth -= 1
                if depth == 0:
                    close = mark
                    break
            elif depth == 1:
                commas.append(mark)
        if close is None:
            continue
        head, tail = raw[:start], raw[close + 1 :]
        if commas:
            bounds = [start] + commas + [close]
            middles, ranged = [raw[a + 1 : b] for a, b in zip(bounds, bounds[1:])], False
        else:
            middles, ranged = _range(raw[start + 1 : close]), True
            if middles is None:
                continue
        out = []
        for middle in middles:
            pieces, inner = _braced(head + middle + tail)
            out += pieces
            ranged = ranged or inner
            if len(out) > MAX_BRACED:
                raise ValueError(f"a brace expansion longer than {MAX_BRACED} words")
        return out, ranged
    return [raw], False


def _brace_words(raw, word):
    """The words Bash's brace expansion makes of a word whose text is raw: word itself when it
    makes none; each piece's quotes removed as _command_word removes them, an empty one dropped,
    and each a Word, written as word, when a range made them."""
    if "{" not in raw:
        return [word]
    pieces, ranged = _braced(raw)
    if pieces == [raw]:
        return [word]
    out = []
    for piece in pieces:
        if not piece:
            continue
        made, _ = _command_word(piece, 0, len(piece))
        out.append(Word.of(made, getattr(word, "written", None) or word) if ranged else made)
    return out


def _segment_commands(text, start, end, bodies, subscripts, redirects=None, expanding=None):
    """The simple commands of the segment from start to end, each its words, as simple_commands
    says; bodies maps where each heredoc body starts to where its closing line ends, and subscripts
    where each subscript read_command read as one bracket pair starts its word to just past its ].
    With a redirects list, each redirection with a word as its target is appended to it as its
    operator (the fd before it included) and that word; with an expanding list, each word whose
    text as written holds a $ or a backtick the shell expands (_expands), as _command_word reads it."""
    commands, words, i = [], [], start

    def close():
        while words and words[0] in LEADING:
            words.pop(0)
        if words:
            commands.append(list(words))
        words.clear()

    while i < end:
        c = text[i]
        if i in bodies:
            i = bodies[i]
        elif c in " \t":
            i += 1
        elif c == "#" and (i == start or text[i - 1] in " \t\n;&|()"):
            found = text.find("\n", i, end)
            i = end if found < 0 else found
        elif c in "<>" and text[i + 1 : i + 2] == "(":
            # A process substitution, an argument whose commands are a group of their own.
            j = _group_end(text, i + 2)
            words.append(text[i : min(j, end)])
            i = j
        elif (found := REDIRECT.match(text, i)) and found.end() <= end:
            # The operator and its target, a file, an fd or a heredoc's marker, are no words.
            i = _past_blanks(text, found.end())
            if text[i : i + 2] in ("<(", ">("):
                i = _group_end(text, i + 2)
            elif i < end and text[i] not in METACHARACTERS:
                target, i = _command_word(text, i, end)
                if redirects is not None:
                    redirects.append((found.group(), target))
        elif c == "(":
            # A subshell or an arithmetic command, whose commands are a group of their own.
            arith = _arith_end(text, i) if text.startswith("((", i) else None
            i = arith or _group_end(text, i + 1)
        elif c in METACHARACTERS:
            # A separator in a compound command, whose commands are its own pipelines too, or in a
            # quote read_command found open.
            close()
            i += 1
        elif i in subscripts:
            # An element's subscript in an assignment's place, kept as written.
            pair = min(subscripts[i], end)
            rest, after = _command_word(text, pair, end)
            words.append(text[i:pair] + rest)
            i = after
        else:
            word, j = _command_word(text, i, end)
            if expanding is not None and _expands(text[i:j]):
                expanding.append(word)
            if ASSIGNMENT.match(word) and all(w in LEADING or ASSIGNMENT.match(w) for w in words):
                # Bash expands no brace in an assignment before a command's name.
                words.append(word)
            else:
                words += _brace_words(text[i:j], word)
            i = j
    close()
    return commands


def simple_commands(command):
    """Each simple command of every pipeline segment of the command, those in its groups and
    substitutions too, as the list of its words with their quotes removed (_command_word) and
    their braces expanded (_brace_words), but for a subscript read_command read as one bracket
    pair, kept as written to its ]: its redirections, their targets, its comments, its heredocs'
    bodies and the reserved words it starts with left out. A word holding a substitution keeps its text, $ or backtick and all; a quote that never
    closes ends its word and the rest of its segment. A segment holding a compound command yields
    its words too, split at its separators, beside the group's own commands."""
    for _, words in _rooted(command):
        yield words


def _rooted(command):
    """simple_commands, each with the index of the pipeline at the command's top level it stands
    in: its own, or the one holding the group, substitution or compound command it is in."""
    reading = read_command(command)
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    roots = []
    for k, (parent, segments) in enumerate(reading.pipelines):
        # A pipeline's parent comes before it, so its top-level pipeline is known.
        roots.append(k if parent is None else roots[parent[0]])
        for start, end in segments:
            for words in _segment_commands(command, start, end, bodies, reading.subscripts):
                yield roots[k], words


# A function's definition, by function or by its name and (), which runs nothing where it stands.
FUNCTION = re.compile(r"function(?![^\s;&|()<>])|[^\s;&|()<>]+[ \t]*\([ \t]*\)")


def top_pipelines(text):
    """Each pipeline at the text's top level that holds more than blanks or a comment, in order,
    as (its index, as Place.root gives it; its Command when the shell itself runs it in its place,
    else None; the separator after it: "&&", "||", "&" when it is sent to the background, else
    ";"). Its Command is its one segment's when that segment is one simple command, starts with none of
    the reserved words LEADING holds and defines no function (name() or function), and it is not sent to the
    background: so it is not piped (a pipeline of more than one command runs each in a subshell),
    nor a group, an if, while or until command, a function's definition, ! or coproc, nor a
    background job; a [[ ... ]] test does get one."""
    reading = read_command(text)
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    found = []
    for k, (parent, segments) in enumerate(reading.pipelines):
        written = text[segments[0][0] : segments[-1][1]].strip() if segments else ""
        if parent is not None or not written or (len(segments) == 1 and written.startswith("#")):
            continue
        end = segments[-1][1]
        if text.startswith(("&&", "||"), end):
            separator = text[end : end + 2]
        else:
            separator = "&" if text.startswith("&", end) else ";"
        command = None
        if (
            len(segments) == 1
            and separator != "&"
            and written.split(None, 1)[0] not in LEADING
            and not FUNCTION.match(written)
        ):
            simple = _segment_commands(text, *segments[0], bodies, reading.subscripts)
            if len(simple) == 1:
                command = next(_walk(simple[0], text, 0, (), DIRECT))
        found.append((k, command, separator))
    return tuple(found)


def places(text):
    """Each Command commands(text) yields but a script file's or a sourced file's, mapped to the
    Places it stands at, as a dict."""
    found = {}
    for _ in _commands(text, 0, (), DIRECT, None, found):
        pass
    return {command: tuple(at) for command, at in found.items()}


# An assignment, as a command's word, of a variable or of an array's element (X[0]=1, its
# subscript as written, to its last ] before the =), which Bash refuses before a command as no
# identifier and runs the command all the same.
ASSIGNMENT = re.compile(r"[A-Za-z_]\w*(?:\[.*\])?\+?=", re.DOTALL)
# A wrapper's number, its value with no option before it (timeout 10s).
NUMBER = re.compile(r"[0-9][0-9.]*[smhd]?")
# The commands that run the command after them, past their options.
WRAPPERS = frozenset(
    "env command builtin exec nohup time nice ionice stdbuf timeout setsid sudo doas xargs parallel"
    " watch flock".split()
)
SHELLS = frozenset("bash sh zsh dash ksh".split())
# The commands a wrapper's option never takes as its value: those whose strings the walk reads,
# and the ones outbound.py reads.
TOOLS = frozenset(("curl", "wget", "eval", "su", "script", "find")) | SHELLS

# The tools with an option whose value is the command they run as one string: its short names, its
# long names, all the tool's long options (getopt_long takes one by any prefix that names it
# alone), and its short options that take a value, so a cluster is read as getopt reads it
# (env -uSPATH is -u SPATH). env and flock are wrappers, su and script commands of their own.
STRING_OPTIONS = {
    "env": (
        "S",
        {"split-string"},
        frozenset(
            "ignore-environment null unset chdir split-string block-signal default-signal"
            " ignore-signal list-signal-handling debug help version argv0".split()
        ),
        "aCSu",
    ),
    "flock": (
        "c",
        {"command"},
        frozenset(
            "shared exclusive write unlock nonblock nb timeout wait conflict-exit-code close"
            " command no-fork fcntl verbose help version".split()
        ),
        "Ecw",
    ),
    "su": (
        "cC",
        {"command", "session-command"},
        frozenset(
            "command session-command fast login group supp-group preserve-environment pty shell"
            " whitelist-environment help version".split()
        ),
        "cCgGsw",
    ),
    "script": (
        "c",
        {"command"},
        frozenset(
            "append command echo log-in log-out log-io log-timing logging-format return flush force"
            " quiet timing output-limit help version".split()
        ),
        "BEIOTcmo",
    ),
}
# The wrappers that join their command's words into one string a shell runs.
JOINING = frozenset(("watch", "parallel"))
# find's actions that run a command, its words up to a ; or a +.
FIND_EXEC = frozenset(("-exec", "-execdir", "-ok", "-okdir"))
# parallel's separators, after which its words are inputs, not the command's.
PARALLEL_INPUTS = frozenset((":::", "::::", ":::+", "::::+"))

# A URL's scheme, which keeps a parallel input among its command's words.
SCHEME = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*://")
# How a Command was reached: directly, as a simple command of the text; in a string a tool runs (a
# shell's -c, eval, trap's action, su's and script's -c, env -S, flock -c); by find's -exec; in
# what watch or parallel join; as a shell's script file; or by source or `.`.
DIRECT, STRING, FIND, JOINED = "direct", "string", "find -exec", "joined"
SCRIPT, SOURCE = "script", "source"
# The depth of strings within strings past which commands raises.
DEPTH = 20
# A shell's long options that take a value.
SHELL_VALUE_LONG = frozenset(("--rcfile", "--init-file"))


# How the shell running a command string stands to the one running the command that runs it: the
# same shell (eval, trap's action), or another process (a shell's -c, su's, env -S and the rest),
# which holds only the variables exported to it.
SAME, CHILD = "same", "child"


@dataclass(frozen=True)
class Place:
    """Where a Command of the walk stands: the text it is a simple command of, the index of the
    pipeline at that text's top level it stands in (top_pipelines'), and for a command string the
    shell that runs it (SAME or CHILD) and the Place of the command that runs it (around), both
    None in the text walked."""

    text: str
    root: int
    shell: str | None = None
    around: "Place | None" = None


@dataclass(frozen=True)
class Command:
    """A simple command a Bash call runs: the assignments before its name, env's among them; its
    words from the name of what runs on; the wrappers it ran behind, each its own words, the
    outermost first, the command that ran its string, its find, or the shell or source that ran its
    file among them; and how it was reached (DIRECT and the rest)."""

    assignments: tuple
    words: tuple
    wrappers: tuple
    reached: str


def long_options(name, options):
    """The long options name stands for, as getopt_long takes it: itself, or those it is a prefix
    of."""
    if name in options:
        return {name}
    return {option for option in options if option.startswith(name)} if name else set()


def _string_option(word, shorts, longs, options, values):
    """The value word gives an option that names a command as one string (env's -S, flock's -c):
    the text joined to it, "" when it is the next word, or None when word is not it."""
    if word.startswith("--"):
        name, eq, value = word[2:].partition("=")
        named = long_options(name, options)
        return (value if eq else "") if len(named) == 1 and named <= longs else None
    if word.startswith("-") and word != "-":
        _, flag, joined = short_cluster(word, values)
        return joined if flag and flag in shorts else None
    return None


def _assigned(assignments):
    """The assignments as a command's text puts them, each value quoted."""
    pairs = (assignment.partition("=") for assignment in assignments)
    return "".join(f"{name}={shlex.quote(value)} " for name, _, value in pairs)


def _joined(args, parallel):
    """The command strings watch or parallel may run of its words after its name: its command's
    words joined with blanks, unquoted, as the tool joins them, from its first word that is no
    option, and from the next one too when an option before it may take that word as its value;
    under parallel, only the words before its first ::: and the inputs with a scheme after it."""
    cut = len(args)
    if parallel:
        cut = next((k for k, word in enumerate(args) if word in PARALLEL_INPUTS), cut)
    inputs = [word for word in args[cut:] if SCHEME.match(word)]
    first = next((k for k in range(cut) if not args[k].startswith("-")), None)
    if first is None:
        return []
    starts = [first]
    if first and args[first - 1].startswith("-") and first + 1 < cut:
        starts.append(first + 1)
    return [" ".join(args[start:cut] + inputs) for start in starts]


def _command(words):
    """The assignments before the command's own name, env's among them, the words from that name
    on, past its wrappers, as the header says, the command strings those wrappers run, each with
    how it is reached, and each wrapper's own words: a word after a wrapper's option is its value
    unless it names a command read here; env -S's and flock -c's value is a command string, and so
    is what watch and parallel join; under parallel, the words from its first ::: on are its
    inputs, left out but for those with a scheme, which its command takes as URLs."""
    i, n, inputs, strings, wrappers = 0, len(words), False, [], []
    while i < n and ASSIGNMENT.match(words[i]):
        i += 1
    assignments = words[:i]
    while i < n and os.path.basename(words[i]) in WRAPPERS:
        start, wrapper = i, os.path.basename(words[i])
        file_left, option = wrapper == "flock", False
        # command's options (-p, -v, -V) take no value, and builtin takes none, so the word after
        # one may be the builtin they run (source, ., trap); so does time's -p, the reserved word's
        # only option, or --, but the external time's other options, as -o FILE, take a value.
        valueless = wrapper in ("command", "builtin")
        timeless = ("-p", "--") if wrapper == "time" else ()
        inputs = inputs or wrapper == "parallel"
        if wrapper in JOINING:
            joined = _joined(words[i + 1 :], wrapper == "parallel")
            strings += [(JOINED, _assigned(assignments) + text) for text in joined]
        i += 1
        while i < n:
            word = words[i]
            string = None
            if wrapper in STRING_OPTIONS:
                string = _string_option(word, *STRING_OPTIONS[wrapper])
            if string is not None:
                # The option's value, the rest of the word or the next word, is the command, the
                # words after it its arguments.
                after = i + 1 if string else i + 2
                rest = words[after:]
                string = string or (words[i + 1] if i + 1 < n else "")
                tail = " " + shlex.join(rest) if wrapper == "env" and rest else ""
                wrappers.append(tuple(words[start:after]))
                strings.append((STRING, _assigned(assignments) + string + tail))
                return assignments, [], strings, wrappers
            if ASSIGNMENT.match(word):
                assignments.append(word)
                option = False
            elif os.path.basename(word) in TOOLS | WRAPPERS:
                break
            elif wrapper == "env" and word == "-":
                # env's lone -, -i's other name, takes no value.
                option = False
            elif word.startswith("-") and word != "-":
                option = not valueless and word not in timeless
            elif NUMBER.fullmatch(word):
                option = False
            elif option:
                option = False
            elif file_left:
                file_left = False
            else:
                break
            i += 1
        wrappers.append(tuple(words[start:i]))
    words = words[i:]
    if inputs:
        cut = next((k for k, word in enumerate(words) if word in PARALLEL_INPUTS), len(words))
        words = words[:cut] + [word for word in words[cut:] if SCHEME.match(word)]
    return assignments, words, strings, wrappers


def _option_string(args, shorts, longs, options, values):
    """The value of the option of su or script that names the command they run as one string (-c
    alone or in a cluster, or a long one by its name or a prefix, with its value joined by = or
    next), or None."""
    for k, word in enumerate(args):
        if word == "--":
            break
        string = _string_option(word, shorts, longs, options, values)
        if string is not None:
            return string or (args[k + 1] if k + 1 < len(args) else "")
    return None


def _exec_commands(args):
    """The commands find's -exec, -execdir, -ok and -okdir run, each its words up to its ; or +."""
    commands, k = [], 0
    while k < len(args):
        if args[k] in FIND_EXEC:
            end = next((j for j in range(k + 1, len(args)) if args[j] in (";", "+")), len(args))
            commands.append(args[k + 1 : end])
            k = end
        k += 1
    return commands


def _shell_string(args):
    """The string a shell's -c runs, its first word after the options, or None when it has none."""
    runs, k = False, 0
    while k < len(args):
        word = args[k]
        k += 1
        if word == "--":
            break
        if word.startswith("--"):
            continue
        if len(word) > 1 and word[0] in "-+":
            runs = runs or (word[0] == "-" and "c" in word)
            # -o and -O take an option's name.
            k += word[-1] in "oO"
            continue
        return word if runs else None
    return args[k] if runs and k < len(args) else None


def short_cluster(word, value_flags):
    """A cluster of short options read as getopt reads it: its flags up to the first that takes a
    value, that flag or None, and the value joined to it ("" when it is the next word)."""
    for k, flag in enumerate(word[1:], 1):
        if flag in value_flags:
            return word[1:k], flag, word[k + 1 :]
    return word[1:], None, ""


def _shell_script(args):
    """Where the script file is among a shell's words after its name, when it runs one: its first
    operand, past its options (-o and -O, --rcfile and --init-file with their value) and a -- or -
    that ends them; None when it has none, or a -c or -s, so it reads a string or stdin."""
    k = 0
    while k < len(args):
        word = args[k]
        if word in ("--", "-"):
            k += 1
            break
        if word.startswith("--"):
            k += 1 + (word in SHELL_VALUE_LONG)
            continue
        if len(word) > 1 and word[0] in "-+":
            if word[0] == "-" and ("c" in word or "s" in word):
                return None
            k += 1 + (word[-1] in "oO")
            continue
        break
    return k if k < len(args) else None


def _trap_action(args):
    """The action trap sets, its first operand past a --, when a signal follows it and it is no -;
    None when it has none, or an option (-p, -l or -P) makes it print."""
    if args[:1] == ["--"]:
        args = args[1:]
    elif args[:1] and args[0].startswith("-") and args[0] != "-":
        return None
    return args[0] if len(args) > 1 and args[0] != "-" else None


def _walk(words, text, depth, outer, reached, texts=None, places=None, place=None):
    """The Commands of one simple command's words, of the text being walked at depth, behind the
    outer wrappers: the command itself, then what it runs, as commands says; with a texts list,
    each string it walks is appended to it (_commands), and with a places dict, each Command but a
    script file's or a sourced file's is mapped to each Place it stands at: place for the command and what find -exec runs, a Place
    in its string for a command of a string it runs."""
    assignments, words, strings, wrappers = _command(list(words))
    behind = outer + tuple(wrappers)
    command = Command(tuple(assignments), tuple(words), behind, reached)
    if places is not None:
        places.setdefault(command, []).append(place)
    yield command

    def run(string, how, ran, shell=CHILD):
        if string is not None and string != text:
            yield from _commands(string, depth + 1, ran, how, texts, places, place, shell)

    for how, string in strings:
        yield from run(string, how, behind)
    if not words:
        return
    name, args = os.path.basename(words[0]), words[1:]
    here = behind + (tuple(words),)
    # eval and trap's action run in the shell itself, but not behind a wrapper of their own that is
    # a program (env eval), nor run by find -exec.
    plain = all(tuple(wrapper) in (("command",), ("builtin",)) for wrapper in wrappers)
    own = SAME if plain and reached != FIND else CHILD
    if name == "find":
        for found in _exec_commands(args):
            yield from _walk(found, text, depth, here, FIND, texts, places, place)
    elif name in SHELLS:
        string = _shell_string(args)
        script = None if string is not None else _shell_script(args)
        if script is not None:
            shell = behind + (tuple(words[: script + 1]),)
            yield Command((), tuple(args[script:]), shell, SCRIPT)
        yield from run(string, STRING, here)
    elif name in ("source", "."):
        files = args[1:] if args[:1] == ["--"] else args
        if files:
            source = behind + (tuple(words[: len(words) - len(files)]),)
            yield Command((), tuple(files), source, SOURCE)
    elif name in STRING_OPTIONS:
        yield from run(_option_string(args, *STRING_OPTIONS[name]), STRING, here)
    elif name == "eval":
        yield from run(" ".join(args), STRING, here, own)
    elif name == "trap":
        yield from run(_trap_action(args), STRING, here, own)


def _commands(text, depth, outer, reached, texts=None, places=None, around=None, shell=None):
    """The Commands the text runs, as commands says; with a texts list, the text and each string
    the walk walks are appended to it, in the order walked; with a places dict, each Command but a
    script file's or a sourced file's is mapped to each Place it stands at in the text, run by the shell (SAME or CHILD) of the command
    at around, or the walk's own text when around is None."""
    if depth > DEPTH:
        raise ValueError(f"a command string nested deeper than {DEPTH}")
    if texts is not None:
        texts.append(text)
    for root, words in _rooted(text):
        place = Place(text, root, shell, around) if places is not None else None
        yield from _walk(words, text, depth, outer, reached, texts, places, place)


def commands(text):
    """Each Command the text runs, as the header says: each simple command (simple_commands), then
    the commands of each string, find -exec, script file or sourced file it runs, in turn."""
    return _commands(text, 0, (), DIRECT)


# The reserved words before a pipeline that change when or whether it runs in this shell: ! turns
# its status round, and coproc runs it in the background.
UNPLAIN = frozenset(("!", "coproc"))


def plain_sequence(text):
    """The text's simple commands in the order Bash runs them, each with the separator after it
    ("&&", "||", ";" for a semicolon or a newline, "|" for a pipe or |& to the next command of its
    pipeline, "" at the end), when the text is a plain sequence: each pipeline of it at its top
    level and each of its segments one simple command, holding no group, substitution, compound
    command or function, none sent to the background (&) or run after ! or coproc, and no command
    of it running a string, a find -exec, a script file or a sourced file; else None. So no command
    of it runs out of its place or in another shell than its pipeline's."""
    reading = read_command(text)
    if any(parent is not None for parent, _ in reading.pipelines):
        return None
    bodies = {h.body[0]: h.end for h in reading.heredocs}
    found = []
    for _, segments in reading.pipelines:
        if text.startswith("&", segments[-1][1]) and not text.startswith("&&", segments[-1][1]):
            return None
        for k, (start, end) in enumerate(segments):
            simple = _segment_commands(text, start, end, bodies, reading.subscripts)
            if not simple:
                continue
            walked = list(_walk(simple[0], text, 0, (), DIRECT))
            if len(simple) != 1 or len(walked) != 1 or text[start:end].split(None, 1)[0] in UNPLAIN:
                return None
            if k < len(segments) - 1:
                separator = "|"
            else:
                separator = text[end : end + 2] if text.startswith(("&&", "||"), end) else ";" if end < len(text) else ""
            found.append((walked[0], separator))
    return tuple(found)


def call_commands(command):
    """Each Command a Bash call's command runs, for a guard that reads every one: those of each
    of its code parts (code_parts), each heredoc a part still opens blanked, then those of the
    command's own text, whose heredoc bodies the walk leaves out as Bash reads them: a line of the
    code text that an unquoted body keeps from its first $( or backtick on may open a substitution
    that never closes (an escaped backtick), which would hide the lines after it."""
    walked = [found for part in code_parts(command) for found in commands(blank_heredocs(part))]
    walked += commands(command)
    return walked


# The redirections that open no file: a heredoc's and a here-string's, whose word is text.
TEXT_REDIRECTIONS = frozenset(("<<", "<<-", "<<<"))


def redirection_targets(command):
    """Each file a Bash call's command redirects from or to, once each in the order found: the
    target word of each <, >, >>, >|, <>, &>, &>> and of each <& or >& that names no fd (a number,
    or one with a - after it, or - alone), the fd or {name} before the operator any, its quotes
    removed as _command_word removes them, over the same code parts call_commands walks (each
    heredoc a part still opens blanked) and then the command's own text, each with every string
    its walk walks (a shell's -c, eval, trap's action and the rest the header lists), so a
    string is read as the tool runs it. A heredoc's marker and body and a here-string's word are no
    target, and a body no shell reads is no code part."""
    found, texts = [], []
    for text in [blank_heredocs(part) for part in code_parts(command)] + [command]:
        for _ in _commands(text, 0, (), DIRECT, texts):
            pass
    for text in dict.fromkeys(texts):
        reading = read_command(text)
        bodies = {h.body[0]: h.end for h in reading.heredocs}
        for _, segments in reading.pipelines:
            for start, end in segments:
                redirects = []
                _segment_commands(text, start, end, bodies, reading.subscripts, redirects)
                for operator, target in redirects:
                    operator = re.sub(r"^(?:[0-9]+|\{\w+\})", "", operator)
                    if operator in TEXT_REDIRECTIONS:
                        continue
                    if operator in ("<&", ">&") and re.fullmatch(r"[0-9]*-?", target):
                        continue
                    if target not in found:
                        found.append(target)
    return found


# What runs the command after it, past its options, as a reading of where a command starts takes
# it: the wrappers and the shells.
RUNNERS = WRAPPERS | SHELLS


def command_name(word):
    """A word's name as a command: its basename."""
    return os.path.basename(word)


def has_blank(word):
    """Whether a word holds a blank, so a reading of the command's text as written took it as
    more than one word."""
    return re.search(r"\s", word) is not None


def leads(words, starts=(0,), wrappers=True):
    """Where a command's name may stand among words, from the starts on, as a reading of where a
    command starts takes them: past options (each with or without the next word as its value,
    when that word is no option), numbers and assignments, and, with wrappers, past a wrapper or
    a shell (flock with its options and file); a word holding a blank ends the reading.
    It is a second reader of the wrappers' options beside _command, which knows
    which option takes a value and so reads one name; this one reads each name an option's value
    may hide. A wrapper or option _command learns may need reading here too."""
    reach, n = set(starts), len(words)
    for k, word in enumerate(words):
        if k not in reach:
            continue
        yield k
        if has_blank(word):
            continue
        if word.startswith("-"):
            reach.add(k + 1)
            if k + 1 < n and not words[k + 1].startswith("-") and not has_blank(words[k + 1]):
                reach.add(k + 2)
        elif NUMBER.fullmatch(word) or ASSIGNMENT.match(word):
            reach.add(k + 1)
        elif wrappers and command_name(word) == "flock":
            j = k + 1
            while j < n and words[j].startswith("-") and not has_blank(words[j]):
                j += 1
            reach.add(j + 1)
        elif wrappers and command_name(word) in RUNNERS:
            reach.add(k + 1)


def from_wrappers(command: Command):
    """Each of the command's wrappers (a shell's too) with the words after it: its own, the later
    wrappers' and the command's."""
    for t, wrapper in enumerate(command.wrappers):
        if wrapper and command_name(wrapper[0]) in RUNNERS:
            yield wrapper + tuple(word for words in command.wrappers[t + 1 :] for word in words) + command.words


def heads_behind(command: Command):
    """Each way of reading the command's words from its name on, with the names of what it ran
    behind: the walk's own words behind every wrapper's name, and from each word after a wrapper
    that may be the name of what it runs, where the walk took it as an option's value, behind the
    wrappers before that one and each wrapper or shell named before that word; a word holding a
    blank, or an option, is never a name."""
    names = tuple(command_name(wrapper[0]) for wrapper in command.wrappers if wrapper)
    yield command.words, names
    for t, wrapper in enumerate(command.wrappers):
        if not wrapper or command_name(wrapper[0]) not in RUNNERS:
            continue
        words = wrapper + tuple(word for later in command.wrappers[t + 1 :] for word in later) + command.words
        outer = tuple(command_name(before[0]) for before in command.wrappers[:t] if before)
        for k in leads(words):
            if k and not words[k].startswith("-") and not has_blank(words[k]):
                ran = tuple(command_name(word) for word in words[:k] if command_name(word) in RUNNERS)
                yield words[k:], outer + ran


def heads(command: Command):
    """Each way of reading the command's words from its name on, as heads_behind reads them."""
    for words, _ in heads_behind(command):
        yield words


def main():
    if sys.argv[1:] == ["--commands"]:
        try:
            for command in commands(sys.stdin.read()):
                fields = {"reached": command.reached, "assignments": command.assignments}
                fields.update(wrappers=command.wrappers, words=command.words)
                line = json.dumps(fields, ensure_ascii=False, separators=(",", ":"))
                sys.stdout.write(line + "\n")
        except Exception as error:  # noqa: BLE001 - a guard that cannot decide refuses
            sys.stderr.write(f"command_text.py: {type(error).__name__}: {error}\n")
            return 1
        return 0
    if sys.argv[1:] == ["--redirections"]:
        try:
            for target in redirection_targets(sys.stdin.read()):
                sys.stdout.write(json.dumps(target, ensure_ascii=False) + "\n")
        except Exception as error:  # noqa: BLE001 - a guard that cannot decide refuses
            sys.stderr.write(f"command_text.py: {type(error).__name__}: {error}\n")
            return 1
        return 0
    if sys.argv[1:]:
        sys.stderr.write("usage: python3 -I command_text.py [--commands | --redirections]   (the command on stdin)\n")
        return 2
    sys.stdout.write(code_text(sys.stdin.read()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
