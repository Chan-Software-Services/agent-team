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

#[test]
fn a_socket_descriptor_names_its_inode_and_the_table_gives_its_path() {
    use team_platform_linux::{socket_inode, sockets_held};

    assert_eq!(socket_inode("socket:[48213]"), Some(48213));
    assert_eq!(socket_inode("pipe:[48213]"), None);
    assert_eq!(socket_inode("/dev/null"), None);
    let table = "Num       RefCount Protocol Flags    Type St Inode Path\n\
        0000: 00000002 00000000 00010000 0001 01 48213 /tmp/agent-team-T1/cc-socks/9.sock\n\
        0000: 00000003 00000000 00000000 0001 03 48214 /tmp/agent-team-T1/cc-socks/9.sock\n\
        0000: 00000002 00000000 00010000 0001 01 48215 /run/user/1000/a b.sock\n\
        0000: 00000002 00000000 00010000 0001 01 48216 @abstract\n\
        0000: 00000002 00000000 00000000 0001 03 48217\n";
    assert_eq!(
        sockets_held(table, &[48213, 48214, 48215, 48216, 48217]),
        [
            std::path::PathBuf::from("/run/user/1000/a b.sock"),
            std::path::PathBuf::from("/tmp/agent-team-T1/cc-socks/9.sock"),
        ]
    );
    assert!(sockets_held(table, &[1]).is_empty());
}
