use std::path::Path;

use tree_sitter::{Node, Range};

use crate::allowlist::Entry;
use crate::source::Kind;
use crate::vue;

pub(crate) struct Language {
    pub(crate) name: &'static str,
    pub(crate) extensions: &'static [&'static str],
    pub(crate) grammar: fn() -> tree_sitter::Language,
    comment_nodes: &'static [&'static str],
    is_docstring: fn(Node<'_>) -> bool,
    pub(crate) allowlist: &'static [Entry],
    pub(crate) blocks: fn(Node<'_>, &str) -> Result<Vec<Block>, String>,
}

pub(crate) struct Block {
    pub(crate) language: &'static Language,
    pub(crate) range: Range,
}

const LANGUAGES: &[Language] = &[
    Language {
        name: "rust",
        extensions: &["rs"],
        grammar: || tree_sitter_rust::LANGUAGE.into(),
        comment_nodes: &["line_comment", "block_comment"],
        is_docstring: no_docstrings,
        allowlist: &[Entry::LicenseHeader],
        blocks: no_blocks,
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
        blocks: no_blocks,
    },
    TYPESCRIPT,
    TSX,
    JAVASCRIPT,
    CSS,
    Language {
        name: "vue",
        extensions: &["vue"],
        grammar: || tree_sitter_html::LANGUAGE.into(),
        comment_nodes: &["comment"],
        is_docstring: no_docstrings,
        allowlist: &[Entry::LicenseHeader, Entry::TemplateDirective],
        blocks: vue::blocks,
    },
];

pub(crate) const TYPESCRIPT: Language = script("typescript", &["ts", "mts", "cts"], || {
    tree_sitter_typescript::LANGUAGE_TYPESCRIPT.into()
});

pub(crate) const TSX: Language = script("tsx", &["tsx"], || {
    tree_sitter_typescript::LANGUAGE_TSX.into()
});

pub(crate) const JAVASCRIPT: Language = script("javascript", &["js", "mjs", "cjs", "jsx"], || {
    tree_sitter_javascript::LANGUAGE.into()
});

pub(crate) const CSS: Language = Language {
    name: "css",
    extensions: &["css"],
    grammar: || tree_sitter_css::LANGUAGE.into(),
    comment_nodes: &["comment"],
    is_docstring: no_docstrings,
    allowlist: &[Entry::LicenseHeader, Entry::StyleDirective],
    blocks: no_blocks,
};

const fn script(
    name: &'static str,
    extensions: &'static [&'static str],
    grammar: fn() -> tree_sitter::Language,
) -> Language {
    Language {
        name,
        extensions,
        grammar,
        comment_nodes: &["comment"],
        is_docstring: no_docstrings,
        allowlist: &[Entry::LicenseHeader, Entry::ScriptDirective],
        blocks: no_blocks,
    }
}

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

fn no_docstrings(_: Node<'_>) -> bool {
    false
}

#[expect(
    clippy::unnecessary_wraps,
    reason = "a row's blocks may be ones the checker cannot read"
)]
fn no_blocks(_: Node<'_>, _: &str) -> Result<Vec<Block>, String> {
    Ok(Vec::new())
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
