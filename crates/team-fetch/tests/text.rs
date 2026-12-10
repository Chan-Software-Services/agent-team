#![cfg(test)]

use proptest::prelude::*;
use team_fetch::text::{Line, MOST_CHARACTERS, MOST_IN_A_LINE, Text};

fn cleaned(raw: &str) -> String {
    Text::read(raw)
        .map(|text| text.as_str().to_owned())
        .unwrap_or_default()
}

fn line(raw: &str) -> String {
    Line::read(raw)
        .map(|line| line.as_str().to_owned())
        .unwrap_or_default()
}

#[test]
fn control_characters_go_but_newlines_and_tabs_stay() {
    assert_eq!(
        cleaned("one\u{0}\u{7}\u{8}\r\n\ttwo\u{7f}\u{85} three"),
        "one\n\ttwo three"
    );
}

#[test]
fn terminal_escapes_go_whole() {
    for (raw, left) in [
        ("\u{1b}[31mred\u{1b}[0m", "red"),
        ("\u{1b}[?1049h\u{1b}[2J\u{1b}[1;1Hhome", "home"),
        ("\u{9b}31mred\u{9b}m", "red"),
        ("\u{1b}]0;a title\u{7}after", "after"),
        (
            "\u{1b}]8;;https://example.org\u{1b}\\a link\u{1b}]8;;\u{1b}\\",
            "a link",
        ),
        ("\u{9d}52;c;aGk=\u{9c}after", "after"),
        ("\u{1b}P1$r0m\u{1b}\\after", "after"),
        ("\u{1b}(Bplain\u{1b}=\u{1b}7", "plain"),
    ] {
        assert_eq!(cleaned(raw), left, "{raw:?}");
    }
}

#[test]
fn an_escape_with_no_end_takes_no_other_line_with_it() {
    assert_eq!(
        cleaned("\u{1b}]0;never closed\nthe next line"),
        "0;never closed\nthe next line"
    );
    assert_eq!(cleaned("before\u{1b}[31"), "before");
    assert_eq!(cleaned("before\u{1b}"), "before");
}

#[test]
fn bidirectional_controls_zero_width_and_tag_characters_go() {
    assert_eq!(
        cleaned("a\u{202e}b\u{2066}c\u{2069}d\u{200e}e\u{61c}f"),
        "abcdef"
    );
    assert_eq!(
        cleaned("a\u{200b}b\u{200c}c\u{200d}d\u{2060}e\u{feff}f\u{ad}g"),
        "abcdefg"
    );
    assert_eq!(cleaned("a\u{e0000}\u{e0001}\u{e0041}\u{e007f}b"), "ab");
    assert_eq!(cleaned("a\u{fe0f}\u{e0100}b"), "ab");
}

#[test]
fn every_character_that_unicode_shows_as_nothing_goes() {
    for hidden in [
        '\u{34f}',
        '\u{115f}',
        '\u{1160}',
        '\u{17b4}',
        '\u{180b}',
        '\u{180e}',
        '\u{180f}',
        '\u{3164}',
        '\u{ffa0}',
        '\u{fff0}',
        '\u{fff9}',
        '\u{fffb}',
        '\u{1bca0}',
        '\u{1d173}',
        '\u{e0080}',
        '\u{e0fff}',
    ] {
        assert_eq!(cleaned(&format!("a{hidden}b")), "ab", "{hidden:?}");
    }
}

#[test]
fn a_line_or_paragraph_separator_is_a_newline() {
    assert_eq!(cleaned("one\u{2028}two \u{2029}three"), "one\ntwo\nthree");
}

#[test]
fn letters_of_every_script_stay() {
    let text = "Grüße, 東京, Привет, שלום, مرحبا, नमस्ते 🎬";
    assert_eq!(cleaned(text), text);
}

#[test]
fn lines_lose_their_trailing_blanks_and_the_text_its_blank_ends() {
    assert_eq!(cleaned("\n \n  one \t\n\ttwo\u{a0}\n\n"), "  one\n\ttwo");
}

#[test]
fn three_or_more_blank_lines_become_one_and_fewer_stay() {
    assert_eq!(cleaned("a\n\nb"), "a\n\nb");
    assert_eq!(cleaned("a\n\n\nb"), "a\n\n\nb");
    assert_eq!(cleaned("a\n\n\n\nb"), "a\n\nb");
    assert_eq!(cleaned("a\n \n\t\n\u{200b}\n\n\nb"), "a\n\nb");
}

#[test]
fn a_text_with_nothing_to_read_is_no_text() {
    for raw in ["", " \n\t\n", "\u{200b}\u{202e}\u{e0041}", "\u{1b}[31m"] {
        assert_eq!(Text::read(raw), None, "{raw:?}");
        assert_eq!(Line::read(raw), None, "{raw:?}");
    }
}

#[test]
fn a_text_over_the_limit_is_cut_at_400_000_characters_and_says_so() {
    let whole = Text::read(&"é".repeat(400_000)).expect("a text");
    assert_eq!((whole.characters(), whole.was_cut()), (400_000, false));
    let cut = Text::read(&"é".repeat(400_001)).expect("a text");
    assert_eq!((cut.characters(), cut.was_cut()), (400_000, true));
    let thinned = Text::read(&"é\u{200b}".repeat(400_000)).expect("a text");
    assert_eq!((thinned.characters(), thinned.was_cut()), (400_000, false));
}

#[test]
fn a_line_is_one_line_of_300_characters_at_most() {
    assert_eq!(
        line("  A\u{202e} title\r\n over\ttwo  lines\u{2028}or three "),
        "A title over two lines or three"
    );
    assert_eq!(line(&"é".repeat(301)).chars().count(), 300);
}

fn hidden(one: char) -> bool {
    matches!(
        u32::from(one),
        0x00..=0x08
            | 0x0b..=0x1f
            | 0x7f..=0x9f
            | 0x061c
            | 0x200b..=0x200f
            | 0x202a..=0x202e
            | 0x2060..=0x206f
            | 0xfeff
            | 0xe0000..=0xe007f
    )
}

fn hostile() -> impl Strategy<Value = String> {
    let pieces = prop_oneof![
        any::<char>().prop_map(String::from),
        prop::char::range('\u{0}', '\u{a0}').prop_map(String::from),
        prop::char::range('\u{2000}', '\u{2070}').prop_map(String::from),
        prop::char::range('\u{e0000}', '\u{e0080}').prop_map(String::from),
        prop::sample::select(vec![
            "\u{1b}[", "\u{1b}]", "\u{1b}\\", "\u{9b}", "\u{9d}", "\n", "\n\n\n", " ", "a", "7m",
        ])
        .prop_map(str::to_owned),
    ];
    prop::collection::vec(pieces, 0..60).prop_map(|parts| parts.concat())
}

proptest! {
    #[test]
    fn no_control_bidirectional_zero_width_or_tag_character_survives(raw in hostile()) {
        let text = cleaned(&raw);
        prop_assert!(!text.chars().any(hidden), "{text:?}");
        prop_assert!(!text.contains("\n\n\n\n"), "{text:?}");
        prop_assert!(text.lines().all(|line| line.trim_end() == line), "{text:?}");
        prop_assert!(text.chars().count() <= MOST_CHARACTERS);
        prop_assert_eq!(cleaned(&text), text.clone());
        let line = line(&raw);
        prop_assert!(!line.chars().any(hidden) && !line.contains(['\n', '\t']), "{line:?}");
        prop_assert!(line.chars().count() <= MOST_IN_A_LINE);
    }
}
