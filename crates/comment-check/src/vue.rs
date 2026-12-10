use tree_sitter::Node;

use crate::language::{Block, CSS, JAVASCRIPT, Language, TSX, TYPESCRIPT};

pub(crate) fn blocks(document: Node<'_>, source: &str) -> Result<Vec<Block>, String> {
    let mut found = Vec::new();
    for element in top_level(document) {
        let tag = match element.kind() {
            "script_element" => "script",
            "style_element" => "style",
            _ => continue,
        };
        let language = language_of(tag, lang_of(element, source))?;
        if let Some(content) = child(element, "raw_text") {
            found.push(Block {
                language,
                range: content.range(),
            });
        }
    }
    Ok(found)
}

fn top_level(node: Node<'_>) -> Vec<Node<'_>> {
    node.children(&mut node.walk())
        .flat_map(|child| {
            if child.is_error() {
                top_level(child)
            } else {
                vec![child]
            }
        })
        .collect()
}

fn language_of(tag: &str, lang: Option<&str>) -> Result<&'static Language, String> {
    match (tag, lang) {
        ("script", None | Some("js")) => Ok(&JAVASCRIPT),
        ("script", Some("ts")) => Ok(&TYPESCRIPT),
        ("script", Some("tsx")) => Ok(&TSX),
        ("style", None | Some("css")) => Ok(&CSS),
        (_, lang) => Err(format!(
            "no grammar for its <{tag} lang=\"{}\">",
            lang.unwrap_or_default()
        )),
    }
}

fn lang_of<'source>(element: Node<'_>, source: &'source str) -> Option<&'source str> {
    let text = |node: Node<'_>| source.get(node.byte_range()).unwrap_or_default();
    let start_tag = child(element, "start_tag")?;
    let lang = start_tag
        .children(&mut start_tag.walk())
        .find(|attribute| child(*attribute, "attribute_name").map(text) == Some("lang"))?;
    let holder = child(lang, "quoted_attribute_value").unwrap_or(lang);
    Some(
        child(holder, "attribute_value")
            .map(text)
            .unwrap_or_default(),
    )
}

fn child<'tree>(node: Node<'tree>, kind: &str) -> Option<Node<'tree>> {
    node.children(&mut node.walk())
        .find(|child| child.kind() == kind)
}

#[cfg(test)]
mod tests {
    use tree_sitter::Parser;

    use super::*;

    fn languages_of(source: &str) -> Result<Vec<&'static str>, String> {
        let mut parser = Parser::new();
        parser
            .set_language(&tree_sitter_html::LANGUAGE.into())
            .expect("the HTML grammar");
        let tree = parser.parse(source, None).expect("a tree");
        blocks(tree.root_node(), source)
            .map(|blocks| blocks.iter().map(|block| block.language.name).collect())
    }

    #[test]
    fn a_block_takes_the_grammar_its_lang_names() {
        for (source, language) in [
            ("<script>a</script>", "javascript"),
            ("<script setup>a</script>", "javascript"),
            ("<script lang=\"js\">a</script>", "javascript"),
            ("<script setup lang=\"ts\">a</script>", "typescript"),
            ("<script lang='ts' setup>a</script>", "typescript"),
            ("<script lang=ts>a</script>", "typescript"),
            ("<script lang=\"tsx\">a</script>", "tsx"),
            ("<style>a {}</style>", "css"),
            ("<style scoped lang=\"css\">a {}</style>", "css"),
        ] {
            assert_eq!(languages_of(source), Ok(vec![language]), "{source:?}");
        }
    }

    #[test]
    fn a_block_in_a_language_with_no_grammar_is_refused_by_its_name() {
        for (tag, lang) in [
            ("style", "scss"),
            ("style", "less"),
            ("style", "stylus"),
            ("style", "ts"),
            ("script", "coffee"),
            ("script", "css"),
            ("script", "jsx"),
            ("script", ""),
        ] {
            for content in ["a", ""] {
                let source = format!("<{tag} lang=\"{lang}\">{content}</{tag}>");

                assert_eq!(
                    languages_of(&source),
                    Err(format!("no grammar for its <{tag} lang=\"{lang}\">")),
                    "{source:?}"
                );
            }
        }
    }

    #[test]
    fn a_top_level_block_is_found_beside_a_template_that_does_not_parse() {
        for template in [
            "<template>\n  <p>{{ a<b ? 'x' : 'y' }}</p>\n</template>\n",
            "<template>\n  </span>\n</template>\n",
            "<template>\n  <div>\n",
        ] {
            let source = format!("{template}<script lang=\"ts\">\n// A.\n</script>\n");

            assert_eq!(languages_of(&source), Ok(vec!["typescript"]), "{source:?}");
        }
    }

    #[test]
    fn a_tag_that_is_no_top_level_script_or_style_holds_no_block() {
        for source in [
            "<template><p>a</p></template>",
            "<i18n lang=\"yaml\">a: b</i18n>",
            "<docs lang=\"md\">a</docs>",
        ] {
            assert_eq!(languages_of(source), Ok(Vec::new()), "{source:?}");
        }
    }
}
