use std::collections::BTreeSet;
use std::fmt;
use std::ops::{Range, RangeInclusive};

use serde::Serialize;
use tree_sitter::{Node, Parser, Tree};

use crate::allowlist::{self, Entry};
use crate::language::Language;
use crate::shell;

const SHEBANG_NODES: &[&str] = &["hash_bang_line", "shebang"];
const SHELL_ALLOWLIST: &[Entry] = &[Entry::LicenseHeader, Entry::ShellcheckDirective];

#[derive(Clone, Copy)]
pub(crate) enum Reader {
    Grammar(&'static Language),
    Shell,
}

impl Reader {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::Grammar(language) => language.name,
            Self::Shell => "shell",
        }
    }
}

#[derive(Serialize)]
pub(crate) struct Comment {
    #[serde(rename = "start_line")]
    pub(crate) first_line: usize,
    #[serde(rename = "end_line")]
    pub(crate) last_line: usize,
    pub(crate) kind: Kind,
    pub(crate) text: String,
    #[serde(skip)]
    pub(crate) opens_file: bool,
    #[serde(skip)]
    pub(crate) starts_its_line: bool,
}

#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum Kind {
    Comment,
    Docstring,
}

impl fmt::Display for Kind {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            Self::Comment => "comment",
            Self::Docstring => "docstring",
        })
    }
}

pub(crate) enum Source {
    Generated,
    Written { counted: Vec<Comment> },
}

struct LocatedComment {
    starts_at: usize,
    allowlist: &'static [Entry],
    comment: Comment,
}

struct Located {
    code_from: usize,
    comments: Vec<LocatedComment>,
    unreadable: Option<String>,
}

pub(crate) struct Trees {
    pub(crate) file: Tree,
    pub(crate) blocks: Vec<(&'static Language, Tree)>,
    pub(crate) unreadable: Option<String>,
}

pub(crate) fn trees(language: &Language, text: &str) -> Result<Trees, String> {
    let mut parser = Parser::new();
    let file = parse(&mut parser, language, text)?;
    let mut blocks = Vec::new();
    let mut unreadable = None;
    for block in (language.blocks)(file.root_node(), text) {
        let block = match block {
            Ok(block) => block,
            Err(why) => {
                unreadable.get_or_insert(why);
                continue;
            }
        };
        parser
            .set_included_ranges(&[block.range])
            .map_err(|why| format!("cannot parse a block of it: {why}"))?;
        blocks.push((block.language, parse(&mut parser, block.language, text)?));
    }
    Ok(Trees {
        file,
        blocks,
        unreadable,
    })
}

pub(crate) fn read(reader: Reader, text: &str) -> Result<Source, String> {
    let Located {
        code_from,
        mut comments,
        unreadable,
    } = match reader {
        Reader::Grammar(language) => located_in_a_tree(language, text)?,
        Reader::Shell => located_in_shell(text),
    };
    if let Some(first) = comments.first_mut() {
        first.comment.opens_file = text.get(code_from..first.starts_at).is_some_and(is_blank);
    }
    if comments
        .iter()
        .any(|located| allowlist::marks_a_generated_file(&located.comment))
    {
        return Ok(Source::Generated);
    }
    if let Some(why) = unreadable {
        return Err(why);
    }
    Ok(Source::Written {
        counted: comments
            .into_iter()
            .filter(|located| {
                !located
                    .allowlist
                    .iter()
                    .any(|entry| entry.exempts(&located.comment))
            })
            .map(|located| located.comment)
            .collect(),
    })
}

pub(crate) fn lines_spanned(comments: &[Comment]) -> usize {
    comments
        .iter()
        .flat_map(|comment| comment.first_line..=comment.last_line)
        .collect::<BTreeSet<_>>()
        .len()
}

fn parse(parser: &mut Parser, language: &Language, text: &str) -> Result<Tree, String> {
    parser
        .set_language(&(language.grammar)())
        .map_err(|why| format!("cannot load its grammar: {why}"))?;
    parser
        .parse(text, None)
        .ok_or_else(|| "the parser gave no tree".to_owned())
}

fn located_in_a_tree(language: &'static Language, text: &str) -> Result<Located, String> {
    let Trees {
        file,
        blocks,
        unreadable,
    } = trees(language, text)?;
    let mut comments = comments_in(&file, language, text);
    for (language, tree) in &blocks {
        comments.extend(comments_in(tree, language, text));
    }
    comments.sort_by_key(|located| located.starts_at);
    Ok(Located {
        code_from: end_of_shebang(file.root_node()),
        comments,
        unreadable,
    })
}

fn located_in_shell(text: &str) -> Located {
    let read = shell::comments(text);
    let mut line = 1;
    let mut counted_to = 0;
    let comments = read
        .comments
        .into_iter()
        .map(|range| {
            let passed = text.get(counted_to..range.start).unwrap_or_default();
            line += passed.matches('\n').count();
            counted_to = range.start;
            LocatedComment {
                starts_at: range.start,
                allowlist: SHELL_ALLOWLIST,
                comment: comment_over(range, line..=line, Kind::Comment, text),
            }
        })
        .collect();
    Located {
        code_from: read.code_from,
        comments,
        unreadable: read.unreadable,
    }
}

fn comments_in(tree: &Tree, language: &Language, text: &str) -> Vec<LocatedComment> {
    comments_and_docstrings(tree.root_node(), language)
        .into_iter()
        .map(|(node, kind)| LocatedComment {
            starts_at: node.start_byte(),
            allowlist: language.allowlist,
            comment: comment(node, kind, text),
        })
        .collect()
}

fn end_of_shebang(root: Node<'_>) -> usize {
    root.child(0)
        .filter(|first| SHEBANG_NODES.contains(&first.kind()))
        .map_or(0, |shebang| shebang.end_byte())
}

fn comments_and_docstrings<'tree>(
    root: Node<'tree>,
    language: &Language,
) -> Vec<(Node<'tree>, Kind)> {
    let mut found = Vec::new();
    let mut cursor = root.walk();
    loop {
        let node = cursor.node();
        let kind = language.comment_kind(node);
        if let Some(kind) = kind {
            found.push((node, kind));
        }
        if kind.is_none() && cursor.goto_first_child() {
            continue;
        }
        while !cursor.goto_next_sibling() {
            if !cursor.goto_parent() {
                return found;
            }
        }
    }
}

fn comment(node: Node<'_>, kind: Kind, source: &str) -> Comment {
    let start = node.start_position();
    let end = node.end_position();
    let ends_with_its_newline = end.column == 0 && end.row > start.row;
    let last_row = if ends_with_its_newline {
        end.row - 1
    } else {
        end.row
    };
    comment_over(
        node.byte_range(),
        start.row + 1..=last_row + 1,
        kind,
        source,
    )
}

fn comment_over(
    range: Range<usize>,
    lines: RangeInclusive<usize>,
    kind: Kind,
    source: &str,
) -> Comment {
    let before = source.get(..range.start).unwrap_or(source);
    let before_on_its_line = before.rsplit('\n').next().unwrap_or(before);
    let (first_line, last_line) = lines.into_inner();
    Comment {
        first_line,
        last_line,
        kind,
        text: source
            .get(range)
            .unwrap_or_default()
            .trim_end_matches(['\r', '\n'])
            .to_owned(),
        opens_file: false,
        starts_its_line: is_blank(before_on_its_line),
    }
}

fn is_blank(text: &str) -> bool {
    text.trim_start_matches('\u{feff}').trim().is_empty()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lines_of(path: &str, text: &str) -> usize {
        let language = Language::for_path(path).expect("a language");
        match read(Reader::Grammar(language), text).expect("a source") {
            Source::Written { counted } => lines_spanned(&counted),
            Source::Generated => panic!("read as generated: {text:?}"),
        }
    }

    #[test]
    fn a_shebang_line_is_no_code_before_a_license_header() {
        for (path, text, lines) in [
            (
                "a.js",
                "#!/usr/bin/env node\n// SPDX-License-Identifier: MIT\n",
                0,
            ),
            (
                "a.ts",
                "#!/usr/bin/env node\n\n/* Copyright 2026 A. */\nrun();\n",
                0,
            ),
            (
                "a.tsx",
                "#!/usr/bin/env node\n// Copyright 2026 A.\n// Prose.\n",
                1,
            ),
            (
                "a.rs",
                "#!/usr/bin/env cargo\n// SPDX-License-Identifier: MIT\n",
                0,
            ),
            (
                "a.js",
                "#!/usr/bin/env node\nrun();\n// SPDX-License-Identifier: MIT\n",
                1,
            ),
            ("a.rs", "#![no_std]\n// SPDX-License-Identifier: MIT\n", 1),
            (
                "a.py",
                "#!/usr/bin/env python3\n# SPDX-License-Identifier: MIT\n",
                1,
            ),
        ] {
            assert_eq!(lines_of(path, text), lines, "{path}: {text:?}");
        }
    }

    #[test]
    fn a_vue_license_header_opens_the_whole_file_not_one_of_its_blocks() {
        for (text, lines) in [
            ("<!-- Copyright 2026 A. -->\n<template></template>\n", 0),
            (
                "<!-- SPDX-License-Identifier: MIT -->\n<script>\n// Prose.\n</script>\n",
                1,
            ),
            ("<script>\n// Copyright 2026 A.\n</script>\n", 1),
            (
                "<template></template>\n<style>\n/* Copyright 2026 A. */\n</style>\n",
                1,
            ),
            (
                "<script>\n// Prose.\n</script>\n<!-- Copyright 2026 A. -->\n",
                2,
            ),
        ] {
            assert_eq!(lines_of("a.vue", text), lines, "{text:?}");
        }
    }

    #[test]
    fn a_generated_vue_file_is_skipped_even_with_a_block_the_checker_cannot_read() {
        let language = Language::for_path("a.vue").expect("a language");
        for text in [
            "<!-- @generated -->\n<style lang=\"scss\">\n</style>\n",
            "<style lang=\"scss\">\n</style>\n<script>\n// DO NOT EDIT.\n</script>\n",
        ] {
            assert!(
                matches!(read(Reader::Grammar(language), text), Ok(Source::Generated)),
                "{text:?}"
            );
        }
    }

    #[test]
    fn a_count_is_the_distinct_lines_the_comments_span() {
        for (text, lines) in [
            ("", 0),
            ("fn a() {}\n", 0),
            ("/// A.\n/// B.\nfn a() {}\n", 2),
            ("//! A.\n\nfn a() {}\n", 1),
            ("/* A.\n\nB. */\nfn a() {}\n", 3),
            ("/* a */ fn a() {} // b\n", 1),
            ("fn a() {} /* a\n*/ fn b() {} // b\n", 2),
            ("fn a() {}\r\n// A.\r\n", 1),
            ("// At the end", 1),
            ("fn a() { let _ = \"// text, not a comment\"; }\n", 0),
            ("fn a( {\n// Beside a parse error.\n", 1),
        ] {
            assert_eq!(lines_of("a.rs", text), lines, "{text:?}");
        }
    }
}
