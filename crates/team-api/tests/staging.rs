#![cfg(test)]

use std::fs::{self, Permissions};
use std::os::unix::fs::PermissionsExt;

use team_api::staging::read_once;

#[test]
fn a_file_below_a_directory_that_may_be_searched_but_not_listed_is_read() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let passed = root.path().join("passed");
    let inner = passed.join("inner");
    fs::create_dir_all(&inner).expect("the directories");
    let file = inner.join("shot.png");
    fs::write(&file, "bytes").expect("the file");
    for directory in [&inner, &passed] {
        fs::set_permissions(directory, Permissions::from_mode(0o311)).expect("search alone");
    }
    let read = read_once(&file, 5);
    for directory in [&passed, &inner] {
        fs::set_permissions(directory, Permissions::from_mode(0o700)).expect("listed again");
    }
    let read = read.expect("the file is read");
    assert_eq!(read.bytes, b"bytes");
    assert_eq!(read.path, file.canonicalize().expect("the real path"));
}
