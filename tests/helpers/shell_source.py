"""The shell source of the tests, read far enough for the checks of it: tests/guard-paths,
tests/bound-kills, tests/bare-negations, tests/bounded-waits and tests/test-executables import it.

Lexer(text, line_of=...).run() reads a shell file into its commands, each a Command: a list of
Words (its span, its line, its $ expansions and whether it is a redirection's target), with the
operator that ended it and the group it was read in. It reads them as the file's own shell expands
it: a single-quoted string, a quoted heredoc's body, a comment and an escaped \\$x are left as they
are; an unquoted heredoc's body is read as code, its quotes as text; a $(...) or a backtick's
commands are commands of their own, a group of their own, listed before the command they stand
in. A newline or an operator (a pipe, ;, &, &&, ||, a parenthesis) ends a command, but for the two
forms at a command's start, past reserved words (if, !, ...): [[ ... ]] is one command whose words
run to its ]], with &&, ||, !, parentheses, < and > among them read as words, and (( ... )) is one
command of one word, the whole expression; $(( ... )) is an expansion in a word, as before.
line_finder(text) gives the line_of function the Lexer takes; raw(text, w) a word as written;
running(words) the words of what a command runs, its reserved words, assignments and wrappers
(env, timeout, xargs, ...) passed; shell_files(root) every tracked shell file under tests/ but
tests/vendor/ and tests/fixtures/, by bin/lib/shell-files.sh, which it runs (.sh, .bash or .bats,
or a sh or bash shebang), and source_among(root, paths) those of the given paths that are;
usage(path) a script's header, its --help; unquoted(text) a word without its quotes and
backslashes; UNIT and CLOSE the lines that open (a function or an @test) and close a block at
column 0; check_main(name, script, argv, findings) the command line tests/bare-negations and
tests/bounded-waits share: a file's findings, or those of every tests' source file, one per line.
"""

import os
import re
import subprocess
import sys

NAME = r"(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+)"
PLAIN = re.compile(rf"^({NAME})(\[[^\]]*\])?$")
GUARDED = re.compile(rf"^({NAME})(\[[^\]]*\])?:\?")
OPERATORS = set(";&|()<>")
# The words a command may start with: [[ or (( after them still starts a command.
OPENERS = {"!", "{", "do", "elif", "else", "if", "then", "time", "until", "while"}
# The reserved words a command may start with, as the lexer leaves them on its words.
RESERVED = {"!", "{", "}", "do", "done", "elif", "else", "fi", "if", "then", "until", "while"}
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?\+?=")
# Each wrapper with its options that take a value, and how many operands it takes before the
# command it runs (timeout's duration).
WRAPPERS = {
    "builtin": (set(), 0), "command": (set(), 0), "exec": ({"-a"}, 0), "nohup": (set(), 0),
    "time": (set(), 0), "setsid": (set(), 0), "nice": ({"-n"}, 0), "run": (set(), 0),
    "sudo": ({"-u", "-g", "-C", "-D", "-h", "-p", "-r", "-t", "-U"}, 0),
    "env": ({"-u", "-C", "-S", "--unset", "--chdir", "--split-string"}, 0),
    "timeout": ({"-k", "-s", "--kill-after", "--signal"}, 1),
    "xargs": ({"-a", "-d", "-E", "-I", "-L", "-n", "-P", "-s", "--arg-file", "--delimiter",
               "--max-args", "--max-lines", "--max-procs", "--max-chars"}, 0),
}
# The line that opens a function or an @test block at column 0, and the line that closes it.
UNIT = re.compile(r"^(?:@test\b|function\s+([A-Za-z_][\w:-]*)|([A-Za-z_][\w:-]*)\s*\(\s*\))")
CLOSE = re.compile(r"^\}\s*(#.*)?$")
HEREDOC = re.compile(r"<<(-?)[ \t]*((?:'[^'\n]*'|\"[^\"\n]*\"|\\.|[^\s;&|()<>'\"\\])+)")


class Expansion:
    """A $ expansion the outer shell runs: its span in the text and its kind."""

    def __init__(self, start, end, kind, text=""):
        self.start, self.end, self.kind, self.text = start, end, kind, text


class Word:
    def __init__(self, start, line):
        self.start, self.end, self.line = start, start, line
        self.expansions = []
        self.redirect = False


class Command(list):
    """A command's Words, with the operator that ended it (|, |&, ||, &&, ;, &, ( or ), a newline,
    or None at the end of its group's text) and its group: the text, $(...) or backtick it was
    read in, the same object for each command of one."""

    def __init__(self, group):
        super().__init__()
        self.group, self.ended = group, None


class Lexer:
    """Reads shell text into commands, each a list of words, far enough for the forms above."""

    def __init__(self, text, base=0, line_of=None, heredoc=False):
        self.text, self.base, self.heredoc = text, base, heredoc
        self.line_of = line_of
        self.commands = []
        self.pending = []
        self.i = 0

    def run(self):
        self.code(None)
        return self.commands

    def at(self, k=0):
        j = self.i + k
        return self.text[j] if j < len(self.text) else ""

    def code(self, stop):
        """Reads commands until the stop character (")" or "`") at depth 0, or the text's end."""
        group = object()
        words, depth, redirect = Command(group), 0, False

        def end(operator=None):
            nonlocal words
            if words:
                words.ended = operator
                self.commands.append(words)
            words = Command(group)

        while self.i < len(self.text):
            c = self.at()
            if c in " \t":
                self.i += 1
            elif c == "\\" and self.at(1) == "\n":
                self.i += 2
            elif c == "\n":
                self.i += 1
                end("\n")
                self.bodies()
            elif c in "[(" and self.at(1) == c and self.starts(words) and self.compound(words, c):
                pass
            elif c == "#":
                while self.i < len(self.text) and self.at() != "\n":
                    self.i += 1
            elif stop == "`" and c == "`":
                self.i += 1
                break
            elif c == ")" and stop == ")" and depth == 0:
                self.i += 1
                break
            elif c in OPERATORS:
                if c == "(":
                    depth += 1
                elif c == ")":
                    depth -= 1
                if c == "<" and self.text.startswith("<<", self.i) and not self.text.startswith("<<<", self.i):
                    m = HEREDOC.match(self.text, self.i)
                    if m:
                        marker = m.group(2)
                        quoted = any(q in marker for q in "'\"\\")
                        self.pending.append((re.sub(r"['\"\\]", "", marker), m.group(1) == "-", quoted))
                        self.i = m.end()
                        continue
                if c in "<>" and self.at(1) == "(":
                    self.i += 1
                    redirect = False
                    continue
                if c in "<>":
                    redirect = True
                    while self.at() in ("<", ">", "&", "|") and self.at():
                        self.i += 1
                    continue
                operator = self.text[self.i:self.i + 2]
                operator = operator if operator in ("|&", "||", "&&") else c
                self.i += len(operator)
                redirect = False
                end(operator)
            else:
                w = self.word()
                w.redirect = redirect
                redirect = False
                words.append(w)
        end()

    def starts(self, words):
        """Whether the next word starts a command: nothing before it but reserved words."""
        return all(self.text[w.start - self.base:w.end - self.base] in OPENERS for w in words)

    def compound(self, words, c):
        """Reads [[ ... ]] or (( ... )) at the position into words as one command's words, and says
        so; with no closing ]] or )) it reads nothing."""
        if c == "[":
            if self.at(2) not in " \t\n":
                return False
            start, kept = self.i, len(self.commands)
            found = self.test_words()
            if found is None:
                self.i = start
                del self.commands[kept:]
                return False
            words.extend(found)
            return True
        depth, j = 0, self.i + 2
        while j < len(self.text):
            ch = self.text[j]
            if ch == "\\":
                j += 1
            elif ch == "(":
                depth += 1
            elif ch == ")":
                if depth == 0 and self.text.startswith("))", j):
                    break
                depth -= 1
                if depth < 0:
                    return False
            j += 1
        else:
            return False
        w = Word(self.base + self.i, self.line_of(self.base + self.i))
        w.end = self.base + j + 2
        self.i = j + 2
        words.append(w)
        return True

    def test_words(self):
        """The words of [[ ... ]] from the [[ at the position to its ]], or None with no ]]: a word
        is a run of characters but blanks, and an operator character is a word of its own."""
        found = []
        while self.i < len(self.text):
            c = self.at()
            if c in " \t\n":
                self.i += 1
            elif c == "\\" and self.at(1) == "\n":
                self.i += 2
            elif c in OPERATORS:
                w = Word(self.base + self.i, self.line_of(self.base + self.i))
                self.i += 1
                w.end = self.base + self.i
                found.append(w)
            else:
                w = self.word()
                found.append(w)
                if self.text[w.start - self.base:w.end - self.base] == "]]":
                    return found
        return None

    def bodies(self):
        """Reads the bodies of the heredocs opened on the line just ended."""
        pending, self.pending = self.pending, []
        for marker, tabs, quoted in pending:
            start = self.i
            while self.i < len(self.text):
                eol = self.text.find("\n", self.i)
                eol = len(self.text) if eol < 0 else eol
                line = self.text[self.i:eol]
                if (line.lstrip("\t") if tabs else line) == marker:
                    body_end = self.i
                    self.i = min(eol + 1, len(self.text))
                    break
                self.i = eol + 1
            else:
                body_end = len(self.text)
            if not quoted:
                sub = Lexer(self.text[start:body_end], self.base + start, self.line_of, heredoc=True)
                self.commands.extend(sub.run())

    def word(self):
        w = Word(self.base + self.i, self.line_of(self.base + self.i))
        while self.i < len(self.text):
            c = self.at()
            if c in " \t\n" or c in OPERATORS:
                break
            if c == "\\":
                self.i += 2
            elif c == "'" and not self.heredoc:
                close = self.text.find("'", self.i + 1)
                self.i = len(self.text) if close < 0 else close + 1
            elif c == '"':
                self.i += 1
                self.double(w)
            elif c == "$":
                self.dollar(w)
            elif c == "`":
                self.i += 1
                self.code("`")
            else:
                self.i += 1
        w.end = self.base + self.i
        return w

    def double(self, w):
        while self.i < len(self.text):
            c = self.at()
            if c == "\\":
                self.i += 2
            elif c == '"':
                self.i += 1
                return
            elif c == "$":
                self.dollar(w)
            elif c == "`":
                self.i += 1
                self.code("`")
            else:
                self.i += 1

    def dollar(self, w):
        start = self.i
        nxt = self.at(1)
        if self.text.startswith("$((", self.i):
            self.i += 3
            depth = 2
            while self.i < len(self.text) and depth:
                depth += {"(": 1, ")": -1}.get(self.at(), 0)
                self.i += 1
            w.expansions.append(Expansion(self.base + start, self.base + self.i, "arith"))
        elif nxt == "(":
            self.i += 2
            self.code(")")
            w.expansions.append(Expansion(self.base + start, self.base + self.i, "command"))
        elif nxt == "{":
            self.i += 2
            depth, inner, scratch = 1, self.i, Word(0, 0)
            while self.i < len(self.text) and depth:
                c = self.at()
                if c == "\\":
                    self.i += 2
                elif self.text.startswith("${", self.i):
                    depth += 1
                    self.i += 2
                elif c == "$":
                    self.dollar(scratch)
                elif c == '"':
                    self.i += 1
                    self.double(scratch)
                else:
                    depth -= c == "}"
                    self.i += 1
            body = self.text[inner:self.i - 1]
            kind = "plain" if PLAIN.match(body) else "guarded" if GUARDED.match(body) else "hand"
            w.expansions.append(Expansion(self.base + start, self.base + self.i, kind, body))
        elif re.match(r"[A-Za-z_]", nxt):
            m = re.compile(r"[A-Za-z_][A-Za-z0-9_]*").match(self.text, self.i + 1)
            self.i = m.end()
            w.expansions.append(Expansion(self.base + start, self.base + self.i, "plain", m.group()))
        elif nxt.isdigit():
            self.i += 2
            w.expansions.append(Expansion(self.base + start, self.base + self.i, "plain", nxt))
        elif nxt and nxt in "@*#?$!-":
            self.i += 2
            w.expansions.append(Expansion(self.base + start, self.base + self.i, "hand", nxt))
        elif nxt == "'":
            self.i += 2
            while self.i < len(self.text) and self.at() != "'":
                self.i += 2 if self.at() == "\\" else 1
            self.i += 1
        else:
            self.i += 1


def running(words):
    """The words of what a command runs, its reserved words, assignments and wrappers passed."""
    k = 0
    while k < len(words) and (words[k] in RESERVED or ASSIGNMENT.match(words[k])):
        k += 1
    while k < len(words) and os.path.basename(words[k]) in WRAPPERS:
        wrapper = os.path.basename(words[k])
        values, operands = WRAPPERS[wrapper]
        k += 1
        # bats' run takes its options (-<status>, --separate-stderr) and a ! before the command.
        while k < len(words) and (words[k].startswith("-") or ASSIGNMENT.match(words[k])
                                  or (wrapper == "run" and words[k] == "!")):
            k += 2 if words[k] in values else 1
        k += operands
    return words[k:]


def raw(text, w):
    return text[w.start:w.end]


def line_finder(text):
    """The line_of function of the text: the line number, from 1, of a position in it."""
    starts = [0] + [m.end() for m in re.finditer("\n", text)]

    def line_of(pos):
        lo, hi = 0, len(starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if starts[mid] <= pos:
                lo = mid
            else:
                hi = mid - 1
        return lo + 1

    return line_of


def source_among(root, paths):
    """The tests' source files among paths (relative to root, which holds them on disk): those
    under tests/ but tests/vendor/ and tests/fixtures/ that are shell files, by
    bin/lib/shell-files.sh, which it runs, in the order given."""
    lib = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "..", "bin", "lib", "shell-files.sh")
    chosen = subprocess.run(
        ["bash", "-c", 'source "$1" && tests_source_paths | shell_files_among "$2"', "bash", lib, root],
        input="".join(f"{p}\0" for p in paths).encode("utf-8", "surrogateescape"), check=True,
        capture_output=True).stdout.decode("utf-8", "surrogateescape")
    return [p for p in chosen.split("\0") if p]


def shell_files(root):
    """The tests' source files of the repository at root, as (path, full path): the shell files under
    tests/ but tests/vendor/ and tests/fixtures/, as bin/lib/shell-files.sh reads them, the one rule
    that tests/run and the git pre-commit hook read too."""
    listed = subprocess.run(["git", "-C", root, "ls-files", "-z", "tests"], check=True,
                            capture_output=True).stdout.decode("utf-8", "surrogateescape")
    return [(path, os.path.join(root, path))
            for path in sorted(source_among(root, [p for p in listed.split("\0") if p]))]


def usage(path):
    with open(path) as f:
        lines = f.read().splitlines()[1:]
    header = []
    for line in lines:
        if not line.startswith("#"):
            break
        header.append(line[2:] if line.startswith("# ") else line[1:])
    return "\n".join(header)


def unquoted(text):
    return re.sub(r"[\"'\\]", "", text)


def check_main(name, script, argv, findings, suffix=""):
    """The command line of a check of the tests' source: --help prints the script's header, an
    option is a usage error (exit 2), and each file named, or each tests' source file of the
    checkout holding the script, is printed as "<file>:<line>: <what><suffix>" for each finding
    findings(file, text) gives as (line, what); exit 1 with any finding, else 0."""
    if argv and argv[0] in ("-h", "--help"):
        print(usage(script))
        return 0
    for arg in argv:
        if arg.startswith("-"):
            print(f"{name}: unknown option {arg}\nusage: {name} [<file>...]", file=sys.stderr)
            return 2
    root = os.path.dirname(os.path.dirname(os.path.realpath(script)))
    files = [(a, a) for a in argv] if argv else shell_files(root)
    status = 0
    for shown, path in files:
        with open(path, encoding="utf-8") as f:
            text = f.read()
        for line, what in findings(shown, text):
            print(f"{shown}:{line}: {what}{suffix}")
            status = 1
    return status
