#![cfg(test)]

use std::collections::BTreeSet;

use team_model::contract::{CONTRACT, FieldType};
use team_model::rename::{
    DOOR, FIELDS, GENERATED, KINDS, On, REFERENCES, Shape, VERSION, new_kind, upcast_jq,
};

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

fn old_field<'name>(kind: &str, new: &'name str) -> &'name str {
    FIELDS
        .iter()
        .find(|rename| rename.new == new && covers(rename.on, kind))
        .map_or(new, |rename| rename.old)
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
fn each_old_kind_is_a_kind_of_the_contract_and_each_new_one_is_none_of_version_1s() {
    for rename in KINDS {
        assert!(
            CONTRACT.kind(rename.old).is_some(),
            "{} is no kind of the contract",
            rename.old
        );
        assert!(
            CONTRACT.kind(rename.new).is_none(),
            "{} is a kind of version 1 already",
            rename.new
        );
        assert_eq!(new_kind(rename.old), Some(rename.new));
    }
    assert_eq!(new_kind("asked"), None);
}

#[test]
fn each_old_field_is_a_field_of_the_contract_on_each_kind_it_is_renamed_on() {
    for rename in FIELDS {
        match rename.on {
            On::Every => assert!(
                CONTRACT
                    .kinds
                    .iter()
                    .any(|kind| has_field(kind.name, rename.old)),
                "{} is a field of no kind of the contract",
                rename.old
            ),
            On::Kinds(kinds) => {
                for kind in kinds {
                    assert!(
                        has_field(kind, rename.old),
                        "{kind} has no field {} in the contract",
                        rename.old
                    );
                }
            }
        }
    }
}

#[test]
fn each_new_field_is_none_of_version_1s() {
    let fields = every_contract_field();
    for rename in FIELDS {
        assert!(
            !fields.contains(rename.new),
            "{} is a field of version 1 already",
            rename.new
        );
    }
}

#[test]
fn each_field_the_contract_types_as_an_id_is_a_door_reference_in_its_new_name() {
    let mut want: BTreeSet<(&str, &str)> = BTreeSet::new();
    for kind in CONTRACT.kinds {
        for (field, _) in kind
            .field_types()
            .into_iter()
            .filter(|(_, kind)| *kind == FieldType::Id)
        {
            let new = FIELDS
                .iter()
                .find(|rename| rename.old == field && covers(rename.on, kind.name))
                .map_or(field, |rename| rename.new);
            want.insert((new_kind(kind.name).unwrap_or(kind.name), new));
        }
    }
    for (kind, field) in &want {
        assert!(
            REFERENCES.iter().any(|reference| reference.field == *field
                && reference.shape == Shape::One
                && covers(reference.on, kind)),
            "{kind}.{field} is an id of the contract, and no door reference of the table"
        );
    }
}

#[test]
fn each_door_reference_is_an_id_of_the_contract_or_a_list_of_them_in_its_old_name() {
    for reference in REFERENCES {
        let kinds: Vec<&str> = match reference.on {
            On::Every => CONTRACT
                .kinds
                .iter()
                .map(|kind| kind.name)
                .filter(|kind| has_field(kind, old_field(kind, reference.field)))
                .collect(),
            On::Kinds(kinds) => kinds.iter().map(|kind| old_kind(kind)).collect(),
        };
        assert!(
            !kinds.is_empty(),
            "{} is a field of no kind of the contract",
            reference.field
        );
        for kind in kinds {
            let field = old_field(kind, reference.field);
            let want = match reference.shape {
                Shape::One => FieldType::Id,
                Shape::List => FieldType::Array,
            };
            assert!(
                contract_fields(kind)
                    .iter()
                    .any(|(name, held)| *name == field && *held == want),
                "{kind}.{field} is no {want:?} of the contract"
            );
        }
    }
}

#[test]
fn the_jq_module_carries_its_generated_marker_and_one_def() {
    let text = upcast_jq();
    assert!(text.starts_with(&format!("# @generated {GENERATED}\n")));
    let defs: Vec<&str> = text
        .lines()
        .filter(|line| line.starts_with("def "))
        .collect();
    assert_eq!(defs, ["def wire_upcast:"]);
    assert!(text.ends_with("  else . end;\n"));
}
