#![cfg(test)]

use team_api::door::name_fault;

#[test]
fn an_attachments_name_is_not_empty_and_holds_no_slash_or_control_character() {
    let cases = [
        ("shot.png", None),
        ("a shot \u{e9}.png", None),
        ("", Some("its name is empty")),
        ("a/shot.png", Some("its name holds a slash")),
        ("a\nshot.png", Some("its name holds a control character")),
        ("a\u{7f}.png", Some("its name holds a control character")),
    ];
    for (name, fault) in cases {
        assert_eq!(name_fault(name), fault, "{name:?}");
    }
}
