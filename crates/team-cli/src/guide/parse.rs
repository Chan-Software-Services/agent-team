use std::ops::Range;

use team_model::guide::{Broken, Element, Node};
use tree_sitter::{Node as Syntax, Parser};

const VOID: [&str; 14] = [
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track",
    "wbr", "param",
];

pub fn page(bytes: &[u8]) -> Result<Vec<Node>, Broken> {
    let source = std::str::from_utf8(bytes).map_err(|_| broken(1, "the file is not UTF-8"))?;
    let mut parser = Parser::new();
    let tree = parser
        .set_language(&tree_sitter_html::LANGUAGE.into())
        .ok()
        .and_then(|()| parser.parse(source, None))
        .ok_or_else(|| broken(1, "the page does not parse"))?;
    let root = tree.root_node();
    if root.has_error() {
        return Err(broken(error_line(root), "the page does not parse"));
    }
    nodes(source, root, false)
}

fn broken(line: usize, what: &str) -> Broken {
    Broken {
        line,
        what: what.to_owned(),
    }
}

fn line(node: Syntax<'_>) -> usize {
    node.start_position().row + 1
}

fn children<'tree>(node: Syntax<'tree>) -> Vec<Syntax<'tree>> {
    let mut cursor = node.walk();
    node.children(&mut cursor).collect()
}

fn child<'tree>(node: Syntax<'tree>, kind: &str) -> Option<Syntax<'tree>> {
    children(node)
        .into_iter()
        .find(|child| child.kind() == kind)
}

fn text_of<'source>(source: &'source str, node: Syntax<'_>) -> &'source str {
    source.get(node.byte_range()).unwrap_or_default()
}

fn error_line(node: Syntax<'_>) -> usize {
    if node.is_error() || node.is_missing() {
        return line(node);
    }
    children(node)
        .into_iter()
        .find(|child| child.has_error())
        .map_or_else(|| line(node), error_line)
}

fn nodes(source: &str, parent: Syntax<'_>, drawing: bool) -> Result<Vec<Node>, Broken> {
    let mut all = Vec::new();
    let mut run: Option<Range<usize>> = None;
    let mut run_line = 1;
    for node in children(parent) {
        if matches!(node.kind(), "text" | "entity") {
            match &mut run {
                Some(range) => range.end = node.end_byte(),
                None => {
                    run = Some(node.byte_range());
                    run_line = line(node);
                }
            }
            continue;
        }
        if let Some(range) = run.take() {
            all.push(text(source, range, run_line));
        }
        match node.kind() {
            "element" | "script_element" | "style_element" => {
                all.push(Node::Element(element(source, node, drawing)?));
            }
            "erroneous_end_tag" => {
                let what = format!("`{}` closes nothing", text_of(source, node));
                return Err(broken(line(node), &what));
            }
            _ => {}
        }
    }
    if let Some(range) = run {
        all.push(text(source, range, run_line));
    }
    Ok(all)
}

fn text(source: &str, range: Range<usize>, line: usize) -> Node {
    let raw = source.get(range).unwrap_or_default();
    let ahead = raw.len() - raw.trim_start().len();
    let skipped = raw.get(..ahead).unwrap_or_default().matches('\n').count();
    Node::Text {
        text: decoded(raw),
        line: line + skipped,
    }
}

fn element(source: &str, node: Syntax<'_>, drawing: bool) -> Result<Element, Broken> {
    let start = child(node, "start_tag");
    let closed = child(node, "self_closing_tag");
    let Some(tag) = start.or(closed) else {
        return Err(broken(line(node), "the page does not parse"));
    };
    let name = child(tag, "tag_name")
        .map(|name| text_of(source, name).to_ascii_lowercase())
        .unwrap_or_default();
    let drawing = drawing || name == "svg";
    let void = VOID.contains(&name.as_str());
    if closed.is_some() && !void && !drawing {
        let what = format!("`<{name}/>` is not a void element, so it has no end tag");
        return Err(broken(line(node), &what));
    }
    if closed.is_none() && !void && child(node, "end_tag").is_none() {
        let what = format!("`<{name}>` has no end tag");
        return Err(broken(line(node), &what));
    }
    Ok(Element {
        attributes: attributes(source, tag),
        line: line(node),
        span: node.byte_range(),
        children: nodes(source, node, drawing)?,
        name,
    })
}

fn attributes(source: &str, tag: Syntax<'_>) -> Vec<(String, String)> {
    children(tag)
        .into_iter()
        .filter(|node| node.kind() == "attribute")
        .map(|attribute| {
            let name = child(attribute, "attribute_name")
                .map(|name| text_of(source, name).to_ascii_lowercase())
                .unwrap_or_default();
            let value = child(attribute, "attribute_value")
                .or_else(|| {
                    child(attribute, "quoted_attribute_value")
                        .and_then(|quoted| child(quoted, "attribute_value"))
                })
                .map(|value| decoded(text_of(source, value)))
                .unwrap_or_default();
            (name, value)
        })
        .collect()
}

fn decoded(raw: &str) -> String {
    let mut pieces = raw.split('&');
    let mut decoded = pieces.next().unwrap_or_default().to_owned();
    for piece in pieces {
        match piece
            .split_once(';')
            .and_then(|(name, rest)| Some((character(name)?, rest)))
        {
            Some((character, rest)) => {
                decoded.push(character);
                decoded.push_str(rest);
            }
            None => {
                decoded.push('&');
                decoded.push_str(piece);
            }
        }
    }
    decoded
}

fn character(name: &str) -> Option<char> {
    match name {
        "amp" => Some('&'),
        "lt" => Some('<'),
        "gt" => Some('>'),
        "quot" => Some('"'),
        "apos" => Some('\''),
        "nbsp" => Some('\u{a0}'),
        _ => {
            let number = name.strip_prefix('#')?;
            let code = match number.strip_prefix(['x', 'X']) {
                Some(hex) => u32::from_str_radix(hex, 16).ok()?,
                None => number.parse().ok()?,
            };
            char::from_u32(code)
        }
    }
}
