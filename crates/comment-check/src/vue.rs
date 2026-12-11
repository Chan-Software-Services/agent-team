use tree_sitter::Node;

use crate::language::{Block, CSS, JAVASCRIPT, TSX, TYPESCRIPT};

pub(crate) fn blocks(document: Node<'_>, source: &str) -> Vec<Result<Block, String>> {
    document
        .children(&mut document.walk())
        .filter_map(|node| match node.kind() {
            "script_element" => block("script", node, source).transpose(),
            "style_element" => block("style", node, source).transpose(),
            _ => check_markup(node, source).err().map(Err),
        })
        .collect()
}

fn block(tag: &str, element: Node<'_>, source: &str) -> Result<Option<Block>, String> {
    if element.has_error() {
        return Err(format!(
            "the <{tag}> on line {} has a malformed tag, as <{tag} /> is: end it with </{tag}>",
            element.start_position().row + 1
        ));
    }
    let language = match (tag, lang_of(element, source)) {
        ("script", None | Some("js")) => &JAVASCRIPT,
        ("script", Some("ts")) => &TYPESCRIPT,
        ("script", Some("tsx")) => &TSX,
        ("style", None | Some("css")) => &CSS,
        (_, lang) => return Err(no_grammar(tag, lang.unwrap_or_default())),
    };
    Ok(child(element, "raw_text").map(|content| Block {
        language,
        range: content.range(),
    }))
}

fn check_markup(node: Node<'_>, source: &str) -> Result<(), String> {
    if node.has_error()
        && let Some(content) = raw_text_within(node)
    {
        return Err(format!(
            "the <script> or <style> on line {} is inside another tag or never closed",
            content.start_position().row + 1
        ));
    }
    if node.is_error()
        && let Some(line) = line_that_ends_a_block(node, source)
    {
        return Err(format!(
            "a tag that does not parse takes in the <script> or <style> that ends on line {line}"
        ));
    }
    match lang_of(node, source) {
        Some(lang) if lang != "html" && tag_of(node, source) == Some("template") => {
            Err(no_grammar("template", lang))
        }
        _ => Ok(()),
    }
}

fn no_grammar(tag: &str, lang: &str) -> String {
    format!("no grammar for its <{tag} lang=\"{lang}\">")
}

fn raw_text_within(node: Node<'_>) -> Option<Node<'_>> {
    if node.kind() == "raw_text" {
        return Some(node);
    }
    node.children(&mut node.walk()).find_map(raw_text_within)
}

fn line_that_ends_a_block(node: Node<'_>, source: &str) -> Option<usize> {
    let text = source.get(node.byte_range())?;
    let end = ["</script", "</style"]
        .into_iter()
        .filter_map(|tag| text.find(tag))
        .min()?;
    Some(node.start_position().row + text.get(..end)?.matches('\n').count() + 1)
}

fn tag_of<'source>(element: Node<'_>, source: &'source str) -> Option<&'source str> {
    let name = child(child(element, "start_tag")?, "tag_name")?;
    source.get(name.byte_range())
}

fn lang_of<'source>(element: Node<'_>, source: &'source str) -> Option<&'source str> {
    let text = |node: Node<'_>| source.get(node.byte_range()).unwrap_or_default();
    let start_tag = child(element, "start_tag")?;
    let attribute = start_tag
        .children(&mut start_tag.walk())
        .find(|attribute| child(*attribute, "attribute_name").map(text) == Some("lang"))?;
    let value_parent = child(attribute, "quoted_attribute_value").unwrap_or(attribute);
    Some(
        child(value_parent, "attribute_value")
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
            .into_iter()
            .map(|block| block.map(|block| block.language.name))
            .collect()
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
            ("template", "pug"),
            ("template", "md"),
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
            "<template>\n  <div>\n</template>\n",
            "<template>\n  <p>{{ '</script>' }}</p>\n</template>\n",
            "<template>\n  <p>{{ a<b }}</p>\n  <!-- </style> -->\n</template>\n",
        ] {
            let source = format!("{template}<script lang=\"ts\">\n// A.\n</script>\n");

            assert_eq!(languages_of(&source), Ok(vec!["typescript"]), "{source:?}");
        }
    }

    #[test]
    fn a_script_or_style_inside_another_tag_or_never_closed_is_refused_by_its_line() {
        for (source, line) in [
            (
                "<template>\n  <p>{{ \"<style>\" }}</p>\n</template>\n<script>a</script>\n",
                2,
            ),
            (
                "<docs>\nA `<style>` block.\n</docs>\n<style>a {}</style>\n",
                2,
            ),
            (
                "<template>\n  <template v-if=\"a\">\n</template>\n<script>a</script>\n",
                4,
            ),
            ("<template>\n  <div>\n<script>a</script>\n", 3),
            ("<template></template>\n<style>\na {}\n", 2),
        ] {
            assert_eq!(
                languages_of(source),
                Err(format!(
                    "the <script> or <style> on line {line} is inside another tag or never closed"
                )),
                "{source:?}"
            );
        }
    }

    #[test]
    fn a_script_or_style_taken_in_by_a_tag_that_does_not_parse_is_refused_by_the_line_it_ends_on() {
        for (source, line) in [
            (
                "<template>\n  <p title=\"a>b</p>\n</template>\n<script>\n// A.\n</script>\n",
                6,
            ),
            (
                "<template>\n  <p title=\"a>b</p>\n</template>\n<style>\n/* A. */\n</style>\n",
                6,
            ),
            (
                "<template>\n  <p title=\"a>b</p>\n</template>\n<script setup lang=\"ts\">\n// A.\n</script>\n",
                6,
            ),
            (
                "<template>\n  <p title='a>b</p>\n</template>\n<script>\nconst a = 'x';\n// A.\n</script>\n",
                7,
            ),
            (
                "<template>\n  <p title=\"a>b</p>\n</template>\n<script>\nconst a = \"x>y\";\n// A.\n</script>\n",
                7,
            ),
            ("<script setup lang=\"ts>\n// A.\n</script>\n", 3),
        ] {
            assert_eq!(
                languages_of(source),
                Err(format!(
                    "a tag that does not parse takes in the <script> or <style> that ends on line {line}"
                )),
                "{source:?}"
            );
        }
    }

    #[test]
    fn a_script_or_style_that_closes_itself_is_refused_before_it_swallows_what_follows() {
        for (source, tag, line) in [
            (
                "<script src=\"a.js\" />\n<template></template>\n<script>a</script>\n",
                "script",
                1,
            ),
            (
                "<template></template>\n<style src=\"a.css\"/>\n<style>a {}</style>\n",
                "style",
                2,
            ),
        ] {
            assert_eq!(
                languages_of(source),
                Err(format!(
                    "the <{tag}> on line {line} has a malformed tag, as <{tag} /> is: end it with </{tag}>"
                )),
                "{source:?}"
            );
        }
    }

    #[test]
    fn a_tag_that_is_no_top_level_script_or_style_holds_no_block() {
        for source in [
            "<template><p>a</p></template>",
            "<template lang=\"html\"><p>a</p></template>",
            "<docs>\n<script>a</script>\n</docs>\n",
            "<i18n lang=\"yaml\">a: b</i18n>",
            "<docs lang=\"md\">a</docs>",
        ] {
            assert_eq!(languages_of(source), Ok(Vec::new()), "{source:?}");
        }
    }
}
