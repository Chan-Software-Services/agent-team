use std::collections::BTreeSet;
use std::fmt;

use serde::Serialize;
use tree_sitter::{Node, Parser};

use crate::allowlist;
use crate::language::Language;

const SHEBANG_NODES: &[&str] = &["hash_bang_line", "shebang"];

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

pub(crate) fn read(language: &Language, text: &str) -> Result<Source, String> {
    let mut parser = Parser::new();
    parser
        .set_language(&(language.grammar)())
        .map_err(|why| format!("cannot load its grammar: {why}"))?;
    let tree = parser
        .parse(text, None)
        .ok_or_else(|| "the parser gave no tree".to_owned())?;
    let code_from = end_of_shebang(tree.root_node());
    let comments: Vec<Comment> = comments_and_docstrings(tree.root_node(), language)
        .into_iter()
        .enumerate()
        .map(|(index, (node, kind))| {
            let opens_file =
                index == 0 && text.get(code_from..node.start_byte()).is_some_and(is_blank);
            comment(node, kind, text, opens_file)
        })
        .collect();
    if comments.iter().any(allowlist::marks_a_generated_file) {
        return Ok(Source::Generated);
    }
    Ok(Source::Written {
        counted: comments
            .into_iter()
            .filter(|comment| {
                !language
                    .allowlist
                    .iter()
                    .any(|entry| entry.exempts(comment))
            })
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

fn comment(node: Node<'_>, kind: Kind, source: &str, opens_file: bool) -> Comment {
    let start = node.start_position();
    let end = node.end_position();
    let ends_with_its_newline = end.column == 0 && end.row > start.row;
    let last_row = if ends_with_its_newline {
        end.row - 1
    } else {
        end.row
    };
    let before = source.get(..node.start_byte()).unwrap_or(source);
    let before_on_its_line = before.rsplit('\n').next().unwrap_or(before);
    Comment {
        first_line: start.row + 1,
        last_line: last_row + 1,
        kind,
        text: source
            .get(node.byte_range())
            .unwrap_or_default()
            .trim_end_matches(['\r', '\n'])
            .to_owned(),
        opens_file,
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
        match read(language, text).expect("a source") {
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
