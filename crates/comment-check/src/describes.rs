use std::fmt;
use std::path::Path;

use tree_sitter::Tree;

use crate::language::{Language, scope_around};
use crate::source;

#[derive(Debug, PartialEq, Eq)]
pub enum Unresolved {
    Outside,
    Missing,
    NoSymbol { file: String, symbol: String },
    Unreadable { file: String, why: String },
}

impl fmt::Display for Unresolved {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Outside => formatter.write_str("outside the repository"),
            Self::Missing => formatter.write_str("which does not exist"),
            Self::NoSymbol { file, symbol } => {
                write!(formatter, "but {file} defines no {symbol}")
            }
            Self::Unreadable { file, why } => {
                write!(formatter, "but cannot read {file}: {why}")
            }
        }
    }
}

pub fn resolve(root: &Path, entry: &str) -> Result<(), Unresolved> {
    let (path, symbol) = match entry.split_once('#') {
        Some((path, symbol)) => (path, Some(symbol)),
        None => (entry, None),
    };
    if path.starts_with('/') || path.split('/').any(|segment| segment == "..") {
        return Err(Unresolved::Outside);
    }
    let named = root.join(path);
    let exists = if symbol.is_none() && path.ends_with('/') {
        named.is_dir()
    } else {
        named.is_file()
    };
    if !exists {
        return Err(Unresolved::Missing);
    }
    if !really_within(root, &named) {
        return Err(Unresolved::Outside);
    }
    let Some(symbol) = symbol else {
        return Ok(());
    };
    match defines(&named, path, symbol) {
        Ok(true) => Ok(()),
        Ok(false) => Err(Unresolved::NoSymbol {
            file: path.to_owned(),
            symbol: symbol.to_owned(),
        }),
        Err(why) => Err(Unresolved::Unreadable {
            file: path.to_owned(),
            why,
        }),
    }
}

fn really_within(root: &Path, named: &Path) -> bool {
    match (root.canonicalize(), named.canonicalize()) {
        (Ok(root), Ok(named)) => named.starts_with(root),
        _ => false,
    }
}

fn defines(file: &Path, path: &str, symbol: &str) -> Result<bool, String> {
    let Some(language) = Language::for_path(path) else {
        return Ok(false);
    };
    let text = std::fs::read_to_string(file).map_err(|why| why.to_string())?;
    let trees = source::trees(language, &text)?;
    let found = tree_defines(language, &trees.file, &text, symbol)
        || trees
            .blocks
            .iter()
            .any(|(language, tree)| tree_defines(language, tree, &text, symbol));
    match trees.unreadable {
        Some(why) if !found => Err(why),
        _ => Ok(found),
    }
}

fn tree_defines(language: &Language, tree: &Tree, text: &str, symbol: &str) -> bool {
    let mut pending = vec![tree.root_node()];
    while let Some(node) = pending.pop() {
        let mut names_outwards = std::iter::successors(Some(node), |inner| scope_around(*inner))
            .filter_map(|node| language.defined_name(node))
            .filter_map(|name| name.utf8_text(text.as_bytes()).ok());
        if symbol
            .rsplit('.')
            .all(|segment| names_outwards.next() == Some(segment))
        {
            return true;
        }
        pending.extend(node.children(&mut node.walk()));
    }
    false
}
