use serde_json::{Map, Value};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KindRename {
    pub old: &'static str,
    pub new: &'static str,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum On {
    Every,
    Kinds(&'static [&'static str]),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FieldRename {
    pub old: &'static str,
    pub new: &'static str,
    pub on: On,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Shape {
    One,
    List,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Reference {
    pub field: &'static str,
    pub on: On,
    pub shape: Shape,
}

pub const VERSION: u64 = 2;

pub const DOOR: &str = "discord";

pub const KINDS: &[KindRename] = &[
    KindRename {
        old: "thread",
        new: "conversation",
    },
    KindRename {
        old: "interview-thread",
        new: "interview-conversation",
    },
    KindRename {
        old: "walk-note",
        new: "walk-message",
    },
    KindRename {
        old: "image-posted",
        new: "attachment-posted",
    },
    KindRename {
        old: "image-retracted",
        new: "attachment-retracted",
    },
];

pub const FIELDS: &[FieldRename] = &[
    FieldRename {
        old: "discord_thread",
        new: "conversation",
        on: On::Kinds(&[
            "thread",
            "interview-thread",
            "image-posted",
            "image-retracted",
        ]),
    },
    FieldRename {
        old: "discord_message",
        new: "message",
        on: On::Every,
    },
    FieldRename {
        old: "discord_channel",
        new: "channel",
        on: On::Every,
    },
    FieldRename {
        old: "thread",
        new: "conversation_kind",
        on: On::Kinds(&["image-posted", "image-retracted", "walk"]),
    },
    FieldRename {
        old: "threads",
        new: "conversations",
        on: On::Kinds(&["closed"]),
    },
];

pub const REFERENCES: &[Reference] = &[
    Reference {
        field: "conversation",
        on: On::Every,
        shape: Shape::One,
    },
    Reference {
        field: "message",
        on: On::Every,
        shape: Shape::One,
    },
    Reference {
        field: "channel",
        on: On::Every,
        shape: Shape::One,
    },
    Reference {
        field: "delegation",
        on: On::Kinds(&["merged"]),
        shape: Shape::One,
    },
    Reference {
        field: "relay",
        on: On::Kinds(&["done"]),
        shape: Shape::One,
    },
    Reference {
        field: "reseeded",
        on: On::Kinds(&["walk"]),
        shape: Shape::One,
    },
    Reference {
        field: "conversations",
        on: On::Kinds(&["closed"]),
        shape: Shape::List,
    },
    Reference {
        field: "messages",
        on: On::Every,
        shape: Shape::List,
    },
];

pub const GENERATED: &str = "by team-model's rename table (crates/team-model); edit the table, then run teamd generate upcast-jq > bin/lib/upcast.jq";

pub const ABOUT: &[&str] = &[
    "The wire's door-neutral names, schema version 2: wire_upcast takes a ledger line of any version to version 2's names and shapes, which every later version keeps, and passes a line already in them unchanged.",
    "It renames the line's kind, then each field the table renames on that kind, then makes each door reference, a string of digits or a whole number, the object {\"door\": \"discord\", \"id\": \"<digits>\"}; anything but an object with a string event it leaves as it is, and it writes no v.",
    "ledger_jq in bin/lib/ledger-read.sh includes it, and ledger_events in bin/lib/ledger.jq applies it after canonical_event, so the library's readers read version 2's names only.",
];

#[must_use]
pub fn new_kind(old: &str) -> Option<&'static str> {
    KINDS
        .iter()
        .find(|rename| rename.old == old)
        .map(|rename| rename.new)
}

#[must_use]
pub fn wire_upcast(line: &Value) -> Value {
    let Value::Object(fields) = line else {
        return line.clone();
    };
    let Some(Value::String(old)) = fields.get("event") else {
        return line.clone();
    };
    let kind = new_kind(old).unwrap_or(old.as_str()).to_owned();
    let mut upcast = Map::with_capacity(fields.len());
    for (name, value) in fields {
        let name = if name == "event" {
            name.as_str()
        } else {
            new_field(&kind, name).unwrap_or(name.as_str())
        };
        let value = if name == "event" {
            Value::from(kind.as_str())
        } else {
            value.clone()
        };
        upcast.insert(name.to_owned(), value);
    }
    for reference in REFERENCES {
        if !on(reference.on, &kind) {
            continue;
        }
        if let Some(value) = upcast.get_mut(reference.field) {
            *value = match (reference.shape, &*value) {
                (Shape::One, _) => door_reference(value),
                (Shape::List, Value::Array(items)) => {
                    Value::Array(items.iter().map(door_reference).collect())
                }
                (
                    Shape::List,
                    Value::Null
                    | Value::Bool(_)
                    | Value::Number(_)
                    | Value::String(_)
                    | Value::Object(_),
                ) => value.clone(),
            };
        }
    }
    Value::Object(upcast)
}

#[must_use]
pub fn version_1_names(line: &Value) -> Vec<String> {
    let Value::Object(fields) = line else {
        return Vec::new();
    };
    let Some(Value::String(old)) = fields.get("event") else {
        return Vec::new();
    };
    let kind = new_kind(old).unwrap_or(old.as_str());
    let mut names = Vec::new();
    if kind != old {
        names.push(format!("{old} is version 1's name; write {kind}"));
    }
    for name in fields.keys() {
        if name == "event" {
            continue;
        }
        if let Some(new) = new_field(kind, name) {
            names.push(format!("{old}.{name} is version 1's name; write {new}"));
        }
    }
    names
}

#[must_use]
pub fn door_id(value: &Value) -> &Value {
    match value {
        Value::Object(reference) => reference.get("id").unwrap_or(&Value::Null),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) | Value::Array(_) => {
            value
        }
    }
}

fn new_field(kind: &str, old: &str) -> Option<&'static str> {
    FIELDS
        .iter()
        .find(|rename| rename.old == old && on_old(rename.on, kind))
        .map(|rename| rename.new)
}

fn on_old(on: On, kind: &str) -> bool {
    match on {
        On::Every => true,
        On::Kinds(kinds) => kinds.iter().any(|old| new_kind(old).unwrap_or(old) == kind),
    }
}

fn on(on: On, kind: &str) -> bool {
    match on {
        On::Every => true,
        On::Kinds(kinds) => kinds.contains(&kind),
    }
}

fn door_reference(value: &Value) -> Value {
    let id = match value {
        Value::String(text) => text.clone(),
        Value::Number(number) => number.to_string(),
        Value::Null | Value::Bool(_) | Value::Array(_) | Value::Object(_) => {
            return value.clone();
        }
    };
    if !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit()) {
        let mut reference = Map::new();
        reference.insert("door".to_owned(), Value::from(DOOR));
        reference.insert("id".to_owned(), Value::from(id));
        Value::Object(reference)
    } else {
        value.clone()
    }
}

fn comment_lines(paragraph: &str) -> String {
    let mut lines = String::new();
    let mut line = String::from("#");
    for word in paragraph.split_whitespace() {
        if line.len() > 1 && line.chars().count() + 1 + word.chars().count() > 100 {
            lines.push_str(&line);
            lines.push('\n');
            line.truncate(1);
        }
        line.push(' ');
        line.push_str(word);
    }
    lines.push_str(&line);
    lines.push('\n');
    lines
}

#[must_use]
pub fn upcast_jq() -> String {
    let mut text = comment_lines(&format!("@generated {GENERATED}"));
    text.push_str("#\n");
    for sentence in ABOUT {
        text.push_str(&comment_lines(sentence));
    }
    text.push_str("\ndef wire_upcast:\n");
    text.push_str(&format!(
        "  def door_reference: if (type == \"string\" or type == \"number\") and (tostring | test(\"\\\\A[0-9]+\\\\z\")) then {{\"door\": {}, \"id\": tostring}} else . end;\n",
        json(&Value::from(DOOR))
    ));
    text.push_str(
        "  def door_references: if type == \"array\" then map(door_reference) else . end;\n",
    );
    text.push_str("  if type == \"object\" and (.event | type) == \"string\" then\n");
    text.push_str(&format!(
        "    .event = ({}[.event] // .event)\n",
        json(&kind_map())
    ));
    text.push_str("    | .event as $kind\n");
    text.push_str(&format!(
        "    | ({} + ({}[$kind] // {{}})) as $fields\n",
        json(&every_field_map()),
        json(&kind_field_map())
    ));
    text.push_str(
        "    | (if any(keys_unsorted[]; $fields[.] != null) then with_entries(.key |= ($fields[.] // .)) else . end)\n",
    );
    for reference in REFERENCES {
        let field = json(&Value::from(reference.field));
        let apply = match reference.shape {
            Shape::One => "door_reference",
            Shape::List => "door_references",
        };
        let when = match reference.on {
            On::Every => format!("has({field})"),
            On::Kinds(kinds) => format!(
                "($kind | IN({})) and has({field})",
                kinds
                    .iter()
                    .map(|kind| json(&Value::from(*kind)))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
        };
        text.push_str(&format!(
            "    | (if {when} then .[{field}] |= {apply} else . end)\n"
        ));
    }
    text.push_str("  else . end;\n");
    text
}

fn kind_map() -> Value {
    Value::Object(
        KINDS
            .iter()
            .map(|rename| (rename.old.to_owned(), Value::from(rename.new)))
            .collect(),
    )
}

fn every_field_map() -> Value {
    Value::Object(
        FIELDS
            .iter()
            .filter(|rename| rename.on == On::Every)
            .map(|rename| (rename.old.to_owned(), Value::from(rename.new)))
            .collect(),
    )
}

fn kind_field_map() -> Value {
    let mut kinds: Map<String, Value> = Map::new();
    for rename in FIELDS {
        let On::Kinds(on) = rename.on else {
            continue;
        };
        for kind in on {
            let kind = new_kind(kind).unwrap_or(kind);
            let fields = kinds
                .entry(kind.to_owned())
                .or_insert_with(|| Value::Object(Map::new()));
            if let Value::Object(fields) = fields {
                fields.insert(rename.old.to_owned(), Value::from(rename.new));
            }
        }
    }
    Value::Object(kinds)
}

fn json(value: &Value) -> String {
    value.to_string()
}
