---
layer: implementation
kind: adr
describes: [crates/comment-check/src/shell.rs, crates/comment-check/src/source.rs]
verified: 2026-12-30
sources: [T1213]
status: accepted
---

# `comment-check` reads shell with a reader of its own, not with the tree-sitter grammar

`comment-check` finds every other language's comments with a tree-sitter grammar, so shell would be expected to use `tree-sitter-bash`.
Measured against bash's own parse, that grammar gave an error node in 48 of this repository's 276 shell files, all of which bash accepts, and in four of them it lost comments without a word, 160 in one file.
Counting such a file hides comments, and refusing it refuses a valid script.

So the crate has a small reader of shell that finds only where comments are, tracking quotes, expansions, here-documents, `case` patterns and regexes.
It is judged by what bash itself reads as a comment (`bash --posix` for a script of `sh`), and it agreed with bash on every comment outside backticks of 842 scripts, this repository's 277 among them.
It refused by name 27 more, none of them this repository's, for a backslash in backticks.
A script that leaves a quote, an expansion, a parenthesis, a subscript, a backtick, a `case`, a `[[` outside a `( )` subshell or a here-document open at its end, has a `)` that closes nothing, or uses a form the reader does not take, is named as unreadable and fails the check, never counted as holding no comments, unless it is marked generated, which skips it.
An unclosed `if`, `do` or `{` is not noticed, nor is a `[[` left open inside a `( )` subshell.
The forms it does not take include `${ command; }`, a here-document's word that the reader would have to expand or decode, and a here-document whose substitution, `$(…)`, `<(…)`, `>(…)` or backticks, closes before its body; `comment-check check --help` names them all.
Backticks are refused when they hold a backslash, or when their first closing backtick is in a quote or a here-document's body: bash takes the backslashes off and ends the backticks at the first bare one before it reads their text, so what the reader would read there is not what bash reads, and `$( )` says the same with neither rule.
A substitution between single quotes, or a `$'…'` escape that can write one, is refused in arithmetic, in a subscript and in a `${ }` that takes no pattern: bash runs it in some of those places and keeps it as text in others, such as the quotes of an unquoted `${x:-'…'}`, and the reader refuses it in all of them rather than tell them apart.

Two kinds of comment are stated limits, neither counted nor refused:

- A comment inside a substitution in a here-document's body: bash runs the substitution, and the reader takes the whole body as text.
- A comment in a string that a command evaluates only when it runs, `eval`, `trap` or a quoted subscript of `declare`, `unset`, `read`, `let` or `[[ ]]`: it is text to the reader, as it is to bash's parser.

## Consequences

- A form of shell the reader does not know shows as a script named unreadable when it leaves the reader with something open or closing nothing, and is added to the reader with a case in its table of tests.
- A change to the reader is compared with bash's parse (`bash --pretty-print`, which runs nothing) on real scripts before it merges, by the test of `shell.rs` that is run by hand, `agrees_with_bash_on_named_scripts`.
- A misreading that leaves nothing open would not show, which is why that comparison is run on every change to the reader.
- [ADR 0022](0022-only-a-guards-shell-reading-waits-for-step-8.md) keeps a reader that decides a guard's verdict in Python: no guard's verdict depends on this one, whose failure holds back a commit or a merge and never lets a command through, so it does not bind this reader, and no guard may call it.

## Considered and rejected

- `tree-sitter-bash`, counting files with error nodes: comments vanish in silence.
- `tree-sitter-bash`, refusing files with error nodes: valid scripts could not be checked, one of them for `exec {fd}<>"$file"`.
- The text reading of `comment-check width`: it sees whole-line comments only.
- Running `bash` from the checker: its answer would depend on the version of bash on each machine.
