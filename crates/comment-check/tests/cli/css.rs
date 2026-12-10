use crate::support::{Repository, passed};

#[test]
fn css_comments_beside_a_parse_error_are_counted_and_the_error_fails_nothing() {
    let repository = Repository::from_fixture("css");

    let check = repository.run(&["check"]);
    let list = repository.run(&["list"]);

    assert_eq!(check, passed());
    assert_eq!(
        list.stdout,
        "src/narrow.css:1-1: comment: /* Narrow screens. */\nsrc/narrow.css:3-4: comment: /* One column,\nsrc/narrow.css:9-9: comment: /* After the query. */\n"
    );
}
