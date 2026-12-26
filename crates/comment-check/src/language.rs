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
    definition_nodes: &'static [&'static str],
    bound_name: fn(Node<'_>) -> Option<Node<'_>>,
    pub(crate) allowlist: &'static [Entry],
    pub(crate) blocks: fn(Node<'_>, &str) -> Vec<Result<Block, String>>,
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
        definition_nodes: &[
            "function_item",
            "struct_item",
            "enum_item",
            "union_item",
            "trait_item",
            "type_item",
            "const_item",
            "static_item",
            "mod_item",
            "macro_definition",
        ],
        bound_name: no_bound_names,
        allowlist: &[Entry::LicenseHeader],
        blocks: no_blocks,
    },
    Language {
        name: "python",
        extensions: &["py", "pyi"],
        grammar: || tree_sitter_python::LANGUAGE.into(),
        comment_nodes: &["comment"],
        is_docstring: is_python_docstring,
        definition_nodes: &["function_definition", "class_definition"],
        bound_name: python_module_variable,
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
        definition_nodes: &[],
        bound_name: no_bound_names,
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
    definition_nodes: &[],
    bound_name: no_bound_names,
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
        definition_nodes: &[
            "function_declaration",
            "generator_function_declaration",
            "class_declaration",
            "abstract_class_declaration",
            "interface_declaration",
            "type_alias_declaration",
            "enum_declaration",
            "method_definition",
        ],
        bound_name: script_variable,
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

    pub(crate) fn defined_name<'tree>(&self, node: Node<'tree>) -> Option<Node<'tree>> {
        if self.definition_nodes.contains(&node.kind()) {
            node.child_by_field_name("name")
        } else {
            (self.bound_name)(node)
        }
    }
}

fn no_docstrings(_: Node<'_>) -> bool {
    false
}

fn no_bound_names(_: Node<'_>) -> Option<Node<'_>> {
    None
}

pub(crate) fn scope_around(node: Node<'_>) -> Option<Node<'_>> {
    std::iter::successors(node.parent(), Node::parent)
        .find(|outer| !(node.kind() == "assignment" && outer.kind() == "assignment"))
}

fn script_variable(node: Node<'_>) -> Option<Node<'_>> {
    identifier_field(node, "variable_declarator", "name")
}

fn python_module_variable(node: Node<'_>) -> Option<Node<'_>> {
    let statement = scope_around(node).filter(|outer| outer.kind() == "expression_statement")?;
    let at_module_level = statement.parent()?.kind() == "module";
    identifier_field(node, "assignment", "left").filter(|_| at_module_level)
}

fn identifier_field<'tree>(node: Node<'tree>, kind: &str, field: &str) -> Option<Node<'tree>> {
    (node.kind() == kind)
        .then(|| node.child_by_field_name(field))
        .flatten()
        .filter(|name| name.kind() == "identifier")
}

fn no_blocks(_: Node<'_>, _: &str) -> Vec<Result<Block, String>> {
    Vec::new()
}

pub(crate) fn is_python_docstring(statement: Node<'_>) -> bool {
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
