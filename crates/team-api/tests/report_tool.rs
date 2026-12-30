#![cfg(test)]

use serde_json::json;
use team_api::report_tool::tool_schema;
use team_model::report::KINDS;

#[test]
fn the_tool_schema_is_one_object_whose_kind_names_every_kind() {
    let schema = tool_schema();
    assert_eq!(schema["type"], "object");
    for top in ["oneOf", "anyOf", "allOf"] {
        assert!(schema.get(top).is_none(), "{top} at the top: {schema}");
    }
    let kinds: Vec<&str> = schema["properties"]["kind"]["enum"]
        .as_array()
        .unwrap()
        .iter()
        .map(|kind| kind.as_str().unwrap())
        .collect();
    assert_eq!(kinds, KINDS);
    assert_eq!(schema["required"], json!(["kind", "fields"]));
    assert_eq!(
        schema["properties"]["fields"]["oneOf"]
            .as_array()
            .unwrap()
            .len(),
        KINDS.len()
    );
    let text = schema.to_string();
    for field in [
        "what",
        "why",
        "way",
        "commits",
        "conflicts",
        "pairs",
        "report",
        "guarded",
        "confirmed",
    ] {
        assert!(text.contains(&format!("\"{field}\"")), "{field} in {text}");
    }
}
