use std::path::Path;

use crate::allowlist::Entry;

pub(crate) struct Language {
    pub(crate) name: &'static str,
    pub(crate) extensions: &'static [&'static str],
    pub(crate) grammar: fn() -> tree_sitter::Language,
    pub(crate) comment_nodes: &'static [&'static str],
    pub(crate) allowlist: &'static [Entry],
}

const LANGUAGES: &[Language] = &[Language {
    name: "rust",
    extensions: &["rs"],
    grammar: || tree_sitter_rust::LANGUAGE.into(),
    comment_nodes: &["line_comment", "block_comment"],
    allowlist: &[Entry::LicenseHeader],
}];

impl Language {
    pub(crate) fn for_path(path: &str) -> Option<&'static Language> {
        let extension = Path::new(path).extension()?.to_str()?;
        LANGUAGES
            .iter()
            .find(|language| language.extensions.contains(&extension))
    }
}
