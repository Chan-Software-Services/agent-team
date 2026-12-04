#![cfg(target_os = "linux")]

use team_platform_linux::parent_in_stat;

#[test]
fn a_stat_line_gives_its_parent_even_when_the_command_holds_a_parenthesis() {
    assert_eq!(
        parent_in_stat("4242 (claude) S 4141 4242 4242 0 -1"),
        Some(4141)
    );
    assert_eq!(parent_in_stat("4242 (a) b (c) R 77 4242"), Some(77));
    assert_eq!(parent_in_stat("4242 claude S 4141"), None);
    assert_eq!(parent_in_stat("4242 (claude) S"), None);
}
