use std::path::Path;

use tree_sitter::Node;

use crate::allowlist::Entry;
use crate::source::Kind;

pub(crate) struct Language {
    pub(crate) name: &'static str,
    pub(crate) extensions: &'static [&'static str],
    pub(crate) grammar: fn() -> tree_sitter::Language,
    comment_nodes: &'static [&'static str],
    is_docstring: fn(Node<'_>) -> bool,
    pub(crate) allowlist: &'static [Entry],
}

const SCRIPT_COMMENTS: &[&str] = &["comment"];
const SCRIPT_ALLOWLIST: &[Entry] = &[Entry::LicenseHeader, Entry::ScriptDirective];

const LANGUAGES: &[Language] = &[
    Language {
        name: "rust",
        extensions: &["rs"],
        grammar: || tree_sitter_rust::LANGUAGE.into(),
        comment_nodes: &["line_comment", "block_comment"],
        is_docstring: |_| false,
        allowlist: &[Entry::LicenseHeader],
    },
    Language {
        name: "python",
        extensions: &["py", "pyi"],
        grammar: || tree_sitter_python::LANGUAGE.into(),
        comment_nodes: &["comment"],
        is_docstring: is_python_docstring,
        allowlist: &[
            Entry::LicenseHeader,
            Entry::Shebang,
            Entry::Encoding,
            Entry::PythonDirective,
        ],
    },
    Language {
        name: "typescript",
        extensions: &["ts", "mts", "cts"],
        grammar: || tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into(),
        comment_nodes: SCRIPT_COMMENTS,
        is_docstring: |_| false,
        allowlist: SCRIPT_ALLOWLIST,
    },
    Language {
        name: "tsx",
        extensions: &["tsx"],
        grammar: || tree_sitter_typescript::LANGUAGE_TSX.into(),
        comment_nodes: SCRIPT_COMMENTS,
        is_docstring: |_| false,
        allowlist: SCRIPT_ALLOWLIST,
    },
    Language {
        name: "javascript",
        extensions: &["js", "mjs", "cjs", "jsx"],
        grammar: || tree_sitter_javascript::LANGUAGE.into(),
        comment_nodes: SCRIPT_COMMENTS,
        is_docstring: |_| false,
        allowlist: SCRIPT_ALLOWLIST,
    },
];

impl Language {
    pub(crate) fn for_path(path: &str) -> Option<&'static Language> {
        let extension = Path::new(path).extension()?.to_str()?;
        LANGUAGES
            .iter()
            .find(|language| language.extensions.contains(&extension))
    }

    pub(crate) fn comment_kind(&self, node: Node<'_>) -> Option<Kind> {
        if self.comment_nodes.contains(&node.kind()) {
            Some(Kind::Comment)
        } else {
            (self.is_docstring)(node).then_some(Kind::Docstring)
        }
    }
}

fn is_python_docstring(statement: Node<'_>) -> bool {
    statement.kind() == "expression_statement"
        && matches!(
            code_children(statement).as_slice(),
            [only] if matches!(only.kind(), "string" | "concatenated_string")
        )
        && statement.parent().is_some_and(|body| {
            takes_a_docstring(body) && code_children(body).first() == Some(&statement)
        })
}

fn takes_a_docstring(body: Node<'_>) -> bool {
    match body.kind() {
        "module" => true,
        "block" => body.parent().is_some_and(|owner| {
            matches!(owner.kind(), "class_definition" | "function_definition")
        }),
        _ => false,
    }
}

fn code_children(node: Node<'_>) -> Vec<Node<'_>> {
    node.children(&mut node.walk())
        .filter(|child| !child.is_extra())
        .collect()
}
