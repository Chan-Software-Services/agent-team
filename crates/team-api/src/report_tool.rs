use serde_json::{Map, Value, json};
use team_model::report::{Body, KINDS};

#[must_use]
pub fn tool_schema() -> Value {
    let generated = schemars::schema_for!(Body).to_value();
    let fields: Vec<Value> = generated
        .get("oneOf")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|variant| variant.pointer("/properties/fields").cloned())
        .collect();
    let mut schema = Map::new();
    schema.insert("type".to_owned(), json!("object"));
    schema.insert(
        "properties".to_owned(),
        json!({
            "kind": {"type": "string", "enum": KINDS},
            "fields": {"oneOf": fields},
        }),
    );
    schema.insert("required".to_owned(), json!(["kind", "fields"]));
    schema.insert("additionalProperties".to_owned(), json!(false));
    if let Some(defs) = generated.get("$defs") {
        schema.insert("$defs".to_owned(), defs.clone());
    }
    Value::Object(schema)
}
