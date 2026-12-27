#![cfg(test)]

use std::collections::BTreeSet;
use std::sync::LazyLock;

use serde_json::{Value, json};
use team_model::contract::{CONTRACT, FieldType, TEAMD_KINDS};
use team_model::rename::{
    ABOUT, DOOR, FIELDS, GENERATED, KINDS, On, REFERENCES, Shape, VERSION, new_kind, upcast_jq,
    version_1_names,
};

static VERSION_1: LazyLock<Value> = LazyLock::new(|| {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/ledger-contract-origin.json"
    );
    let text = std::fs::read_to_string(path).expect("origin's contract reads");
    serde_json::from_str(&text).expect("origin's contract is JSON")
});

fn version_1_fields(kind: &str) -> Vec<(String, String)> {
    let spec = &VERSION_1["kinds"][kind];
    assert!(spec.is_object(), "{kind} is no kind of version 1");
    ["required", "optional"]
        .iter()
        .filter_map(|part| spec[*part].as_object())
        .flatten()
        .map(|(name, held)| (name.clone(), held.as_str().unwrap_or_default().to_owned()))
        .collect()
}

fn version_1_has_field(kind: &str, field: &str) -> bool {
    version_1_fields(kind).iter().any(|(name, _)| name == field)
}

fn version_1_kinds() -> Vec<String> {
    VERSION_1["kinds"]
        .as_object()
        .into_iter()
        .flatten()
        .map(|(kind, _)| kind.clone())
        .collect()
}

fn contract_fields(kind: &str) -> Vec<(&'static str, FieldType)> {
    CONTRACT
        .kind(kind)
        .unwrap_or_else(|| panic!("{kind} is no kind of the contract"))
        .field_types()
}

fn has_field(kind: &str, field: &str) -> bool {
    contract_fields(kind).iter().any(|(name, _)| *name == field)
}

fn every_contract_field() -> BTreeSet<&'static str> {
    CONTRACT
        .kinds
        .iter()
        .flat_map(|kind| kind.field_types())
        .map(|(name, _)| name)
        .collect()
}

fn covers(on: On, kind: &str) -> bool {
    match on {
        On::Every => true,
        On::Kinds(kinds) => kinds.contains(&kind),
    }
}

fn old_kind(new: &str) -> &str {
    KINDS
        .iter()
        .find(|rename| rename.new == new)
        .map_or(new, |rename| rename.old)
}

#[test]
fn the_wire_takes_its_door_neutral_names_at_version_2_and_older_references_name_discord() {
    assert_eq!(VERSION, 2);
    assert_eq!(DOOR, "discord");
}

#[test]
fn each_old_kind_is_a_kind_of_version_1_and_its_new_name_the_contracts_in_its_place() {
    for rename in KINDS {
        assert!(
            VERSION_1["kinds"][rename.old].is_object(),
            "{} is no kind of version 1",
            rename.old
        );
        assert!(
            CONTRACT.kind(rename.old).is_none(),
            "{} is a kind of the contract still",
            rename.old
        );
        assert!(
            VERSION_1["kinds"][rename.new].is_null(),
            "{} is a kind of version 1 already",
            rename.new
        );
        assert!(
            CONTRACT.kind(rename.new).is_some(),
            "{} is no kind of the contract",
            rename.new
        );
        assert_eq!(new_kind(rename.old), Some(rename.new));
    }
    assert_eq!(new_kind("asked"), None);
}

#[test]
fn each_old_field_is_a_field_of_version_1_on_each_kind_it_is_renamed_on() {
    for rename in FIELDS {
        match rename.on {
            On::Every => assert!(
                version_1_kinds()
                    .iter()
                    .any(|kind| version_1_has_field(kind, rename.old)),
                "{} is a field of no kind of version 1",
                rename.old
            ),
            On::Kinds(kinds) => {
                for kind in kinds {
                    assert!(
                        version_1_has_field(kind, rename.old),
                        "{kind} has no field {} in version 1",
                        rename.old
                    );
                    let new = new_kind(kind).unwrap_or(kind);
                    assert!(
                        has_field(new, rename.new),
                        "{new} has no field {} in the contract",
                        rename.new
                    );
                }
            }
        }
    }
}

#[test]
fn each_new_field_is_none_of_version_1s_and_each_old_one_none_of_the_contracts() {
    let fields = every_contract_field();
    let version_1: BTreeSet<String> = version_1_kinds()
        .iter()
        .flat_map(|kind| version_1_fields(kind))
        .map(|(name, _)| name)
        .collect();
    for rename in FIELDS {
        assert!(
            !version_1.contains(rename.new),
            "{} is a field of version 1 already",
            rename.new
        );
        assert!(
            fields.contains(rename.new),
            "{} is a field of no kind of the contract",
            rename.new
        );
        assert!(
            !fields.contains(rename.old),
            "{} is a field of the contract still",
            rename.old
        );
    }
}

#[test]
fn each_field_the_contract_types_as_an_id_is_a_door_reference() {
    for kind in CONTRACT.kinds {
        for (field, _) in kind
            .field_types()
            .into_iter()
            .filter(|(_, held)| *held == FieldType::Id)
        {
            assert!(
                REFERENCES.iter().any(|reference| reference.field == field
                    && reference.shape == Shape::One
                    && covers(reference.on, kind.name)),
                "{}.{field} is an id of the contract, and no door reference of the table",
                kind.name
            );
        }
    }
}

#[test]
fn each_field_version_1_types_as_an_id_is_a_door_reference_in_its_new_name() {
    for kind in version_1_kinds() {
        for (field, _) in version_1_fields(&kind)
            .into_iter()
            .filter(|(_, held)| held == "id")
        {
            let new = FIELDS
                .iter()
                .find(|rename| rename.old == field && covers(rename.on, &kind))
                .map_or(field.as_str(), |rename| rename.new);
            let new_kind = new_kind(&kind).unwrap_or(&kind);
            assert!(
                REFERENCES.iter().any(|reference| reference.field == new
                    && reference.shape == Shape::One
                    && covers(reference.on, new_kind)),
                "{kind}.{field} is an id of version 1, and no door reference of the table"
            );
        }
    }
}

const ADDED_AT_VERSION_2: &[&str] = &["merge-delegated", "merge-delegation-withdrawn", "trial"];

#[test]
fn each_door_reference_is_an_id_of_the_contract_or_a_list_of_them() {
    for reference in REFERENCES {
        let kinds: Vec<&str> = match reference.on {
            On::Every => CONTRACT
                .kinds
                .iter()
                .map(|kind| kind.name)
                .filter(|kind| has_field(kind, reference.field))
                .collect(),
            On::Kinds(kinds) => kinds.to_vec(),
        };
        assert!(
            !kinds.is_empty(),
            "{} is a field of no kind of the contract",
            reference.field
        );
        for kind in kinds {
            assert!(
                VERSION_1["kinds"][old_kind(kind)].is_object()
                    || (reference.on == On::Every
                        && (TEAMD_KINDS.contains(&kind) || ADDED_AT_VERSION_2.contains(&kind))),
                "{kind} is a kind of no version 1 name, and no kind teamd writes at version 2"
            );
            let want = match reference.shape {
                Shape::One => FieldType::Id,
                Shape::List => FieldType::Array,
            };
            assert!(
                contract_fields(kind)
                    .iter()
                    .any(|(name, held)| *name == reference.field && *held == want),
                "{kind}.{} is no {want:?} of the contract",
                reference.field
            );
        }
    }
}

#[test]
fn the_jq_module_carries_its_generated_marker_and_one_def() {
    let text = upcast_jq();
    assert!(text.starts_with("# @generated "));
    let defs: Vec<&str> = text
        .lines()
        .filter(|line| line.starts_with("def "))
        .collect();
    assert_eq!(defs, ["def wire_upcast:"]);
    assert!(text.ends_with("  else . end;\n"));
}

#[test]
fn the_jq_module_header_stays_within_100_characters_and_keeps_every_word() {
    let text = upcast_jq();
    let header: Vec<&str> = text
        .lines()
        .take_while(|line| line.starts_with('#'))
        .collect();
    let wide: Vec<&&str> = header
        .iter()
        .filter(|line| line.chars().count() > 100)
        .collect();
    assert_eq!(wide, Vec::<&&str>::new());
    let words: Vec<&str> = header
        .iter()
        .flat_map(|line| line.split_whitespace())
        .filter(|word| *word != "#")
        .collect();
    let said = format!("@generated {GENERATED} {}", ABOUT.join(" "));
    assert_eq!(words, said.split_whitespace().collect::<Vec<_>>());
}

#[test]
fn a_line_in_version_1s_names_is_named_kind_and_field_with_what_to_write() {
    assert_eq!(
        version_1_names(
            &json!({"event": "image-posted", "thread": "task", "discord_thread": "1", "discord_message": "2", "file": "a.png"})
        ),
        [
            "image-posted is version 1's name; write attachment-posted",
            "image-posted.thread is version 1's name; write conversation_kind",
            "image-posted.discord_thread is version 1's name; write conversation",
            "image-posted.discord_message is version 1's name; write message",
        ]
    );
    assert_eq!(
        version_1_names(
            &json!({"event": "merged", "discord_message": "2", "discord_channel": "3"})
        ),
        [
            "merged.discord_message is version 1's name; write message",
            "merged.discord_channel is version 1's name; write channel",
        ]
    );
    assert_eq!(
        version_1_names(&json!({"event": "walk", "state": "on", "thread": "interview"})),
        ["walk.thread is version 1's name; write conversation_kind"]
    );
    assert_eq!(
        version_1_names(&json!({"event": "closed", "threads": ["1"]})),
        ["closed.threads is version 1's name; write conversations"]
    );
    for kind in KINDS {
        assert_eq!(
            version_1_names(&json!({"event": kind.old})),
            [format!(
                "{} is version 1's name; write {}",
                kind.old, kind.new
            )]
        );
        assert_eq!(
            version_1_names(&json!({"event": kind.new})),
            Vec::<String>::new()
        );
    }
}

#[test]
fn a_line_in_version_2s_names_or_no_event_has_no_version_1_name() {
    for line in [
        json!({"event": "attachment-posted", "conversation_kind": "task", "conversation": "1", "message": "2"}),
        json!({"event": "walk", "state": "on", "conversation_kind": "interview"}),
        json!({"event": "closed", "conversations": ["1"]}),
        json!({"event": "asked", "thread": "a field no table renames on asked"}),
        json!({"discord_message": "2"}),
        json!(["discord_message"]),
    ] {
        assert_eq!(version_1_names(&line), Vec::<String>::new(), "{line}");
    }
}
