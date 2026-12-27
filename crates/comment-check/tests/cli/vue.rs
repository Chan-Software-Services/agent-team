use crate::support::{Repository, broken, passed};

#[test]
fn a_block_is_read_in_the_language_its_lang_names_or_the_file_cannot_be_read() {
    let repository = Repository::from_fixture("vue-languages");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        broken(&[
            "src/Coffee.vue: cannot read it: no grammar for its <script lang=\"coffee\">",
            "src/Markup.vue: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/Markup.vue)",
            "src/Pug.vue: cannot read it: no grammar for its <template lang=\"pug\">",
            "src/Sass.vue: cannot read it: no grammar for its <style lang=\"scss\">",
        ])
    );
}

#[test]
fn a_block_that_cannot_be_told_apart_from_the_markup_around_it_fails_the_file() {
    let repository = Repository::from_fixture("vue-misplaced");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        broken(&[
            "src/Documented.vue: cannot read it: the <script> or <style> on line 2 is inside another tag or never closed",
            "src/Quoted.vue: cannot read it: the <script> or <style> on line 2 is inside another tag or never closed",
            "src/Unterminated.vue: cannot read it: a tag that does not parse takes in the <script> or <style> that ends on line 7",
        ])
    );
}

#[test]
fn a_directive_is_exempt_in_the_part_whose_tools_read_it_and_nowhere_else() {
    let repository = Repository::from_fixture("vue-directives");

    let check = repository.run(&["check"]);
    let list = repository.run(&["list"]);

    assert_eq!(check, passed());
    assert_eq!(
        list.stdout.lines().collect::<Vec<_>>(),
        [
            "src/Directives.vue:5-5: comment: <!-- stylelint-disable -->",
            "src/Directives.vue:6-6: comment: <!-- @ts-ignore -->",
            "src/Directives.vue:13-13: comment: // stylelint-disable",
            "src/Directives.vue:19-19: comment: /* eslint-disable */",
            "src/Directives.vue:20-20: comment: /* @ts-ignore */",
        ]
    );
}

#[test]
fn a_vue_file_counts_each_part_at_its_own_lines_beside_a_parse_error() {
    let repository = Repository::from_fixture("vue");

    let check = repository.run(&["check"]);
    let list = repository.run(&["list"]);

    assert_eq!(check, passed());
    assert_eq!(
        list.stdout.lines().collect::<Vec<_>>(),
        [
            "src/Counter.vue:1-1: comment: <!-- The counter and its button. -->",
            "src/Counter.vue:4-5: comment: <!-- The sign,",
            "src/Counter.vue:7-7: comment: <!-- The button writes through the store. -->",
            "src/Counter.vue:13-13: comment: // The store owns the count.",
            "src/Counter.vue:16-18: comment: /**",
            "src/Counter.vue:20-20: comment: /* and saves */",
            "src/Counter.vue:25-25: comment: /* The button sits beside the sign. */",
        ]
    );
}
