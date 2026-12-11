#![cfg(test)]

use std::fs;
use std::os::unix::fs::symlink;
use std::path::Path;
use std::process::Command;

use fetch_sites::work;

#[test]
fn a_file_the_stages_wrote_is_read_up_to_the_limit_given() {
    let directory = tempfile::tempdir().unwrap();
    fs::create_dir(directory.path().join("post")).unwrap();
    fs::write(directory.path().join("post/sound.wav"), "sound").unwrap();

    let name = Path::new("post/sound.wav");
    assert_eq!(work::read(directory.path(), name, 100).unwrap(), b"sound");
    assert_eq!(work::read(directory.path(), name, 3).unwrap(), b"sou");
}

#[test]
fn a_link_in_the_work_directory_is_refused_wherever_it_stands() {
    let outside = tempfile::tempdir().unwrap();
    fs::write(outside.path().join("secret"), "planted").unwrap();
    let directory = tempfile::tempdir().unwrap();
    symlink(
        outside.path().join("secret"),
        directory.path().join("sound.wav"),
    )
    .unwrap();
    symlink(outside.path(), directory.path().join("post")).unwrap();
    fs::write(directory.path().join("real"), "real").unwrap();
    symlink("real", directory.path().join("beside")).unwrap();

    for name in ["sound.wav", "post/secret", "beside"] {
        assert!(
            work::open(directory.path(), Path::new(name)).is_err(),
            "{name} was opened"
        );
    }
}

#[test]
fn a_name_that_leaves_the_work_directory_is_refused() {
    let parent = tempfile::tempdir().unwrap();
    let directory = parent.path().join("work");
    fs::create_dir(&directory).unwrap();
    let secret = parent.path().join("secret");
    fs::write(&secret, "planted").unwrap();

    for name in [Path::new("../secret"), &secret, Path::new("")] {
        assert!(
            work::open(&directory, name).is_err(),
            "{} was opened",
            name.display()
        );
    }
}

#[test]
fn what_is_no_regular_file_is_refused_at_once() {
    let directory = tempfile::tempdir().unwrap();
    fs::create_dir(directory.path().join("directory")).unwrap();
    let made = Command::new("mkfifo")
        .arg(directory.path().join("pipe"))
        .status()
        .unwrap();
    assert!(made.success());

    for name in ["directory", "pipe"] {
        assert!(
            work::open(directory.path(), Path::new(name)).is_err(),
            "{name} was opened"
        );
    }
}
