#![cfg(test)]
#![cfg(unix)]

use std::path::Path;
use std::process::Command;

fn home() -> tempfile::TempDir {
    tempfile::tempdir().expect("tempdir")
}

fn write(home: &Path, path: &str, text: &str) {
    let path = home.join(path);
    std::fs::create_dir_all(path.parent().expect("a parent")).expect("dir");
    std::fs::write(path, text).expect("file");
}

fn memory(name: &str) -> String {
    format!("---\nname: {name}\ndescription: the {name}\nmetadata:\n  type: fact\n---\n\nbody\n")
}

fn run(home: &Path, words: &[&str]) -> (Option<i32>, String, String) {
    team(home, &[&["check"], words].concat())
}

fn team(home: &Path, words: &[&str]) -> (Option<i32>, String, String) {
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .arg("memory")
        .args(words)
        .env("HOME", home)
        .env("TEAM_HOME", home)
        .env_remove("XDG_RUNTIME_DIR")
        .output()
        .expect("team runs");
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

fn clean(home: &Path, project: &str) {
    write(home, &format!("memory/{project}/a.md"), &memory("a"));
    write(
        home,
        &format!("memory/{project}/MEMORY.md"),
        "- [the a](a.md)\n",
    );
}

#[test]
fn a_clean_team_home_prints_one_summary_line_a_project_and_exits_0() {
    let home = home();
    clean(home.path(), "beta");
    clean(home.path(), "alpha");
    write(home.path(), "memory/loose/a.md", &memory("a"));
    let (code, out, err) = run(home.path(), &[]);
    assert_eq!(
        (code, out.as_str(), err.as_str()),
        (
            Some(0),
            "alpha: MEMORY.md 1 line, 15 characters\nbeta: MEMORY.md 1 line, 15 characters\n",
            ""
        )
    );
}

#[test]
fn a_team_home_with_no_memory_directory_prints_nothing_and_exits_0() {
    let home = home();
    assert_eq!(
        run(home.path(), &[]),
        (Some(0), String::new(), String::new())
    );
    let (code, out, _) = run(home.path(), &["--json"]);
    let json: serde_json::Value = serde_json::from_str(&out).expect("json");
    assert_eq!(
        (code, json["projects"].clone()),
        (Some(0), serde_json::json!([]))
    );
    assert_eq!(json["limits"]["note_bytes"], 4096);
}

#[test]
fn each_finding_is_a_line_and_the_exit_status_is_1_with_the_json_printed() {
    let home = home();
    clean(home.path(), "alpha");
    write(home.path(), "memory/alpha/b.md", &memory("b"));
    write(
        home.path(),
        "memory/alpha/MEMORY.md",
        "- [the a](a.md)\n- [gone](gone.md)\n- [cut](cut-is-aga...\n",
    );
    let (code, out, _) = run(home.path(), &["alpha"]);
    assert_eq!(code, Some(1));
    assert_eq!(
        out,
        "alpha: MEMORY.md 3 lines, 55 characters\nalpha: unreachable b.md\nalpha: MEMORY.md links gone.md, which is missing\nalpha: MEMORY.md line 3 is an index line with no whole link\n"
    );
    let (code, out, _) = run(home.path(), &["--json"]);
    assert_eq!(code, Some(1));
    let json: serde_json::Value = serde_json::from_str(&out).expect("json");
    assert_eq!(json["limits"]["headroom_lines"], 150);
    let alpha = &json["projects"][0];
    assert_eq!(alpha["project"], "alpha");
    assert_eq!(alpha["unreachable"], serde_json::json!(["b.md"]));
    assert_eq!(
        alpha["missing"],
        serde_json::json!([{"file": "MEMORY.md", "link": "gone.md"}])
    );
    assert_eq!(
        alpha["broken"],
        serde_json::json!([{"file": "MEMORY.md", "line": 3}])
    );
    assert_eq!(alpha["index"]["past_cap"], false);
}

#[test]
fn an_index_past_its_headroom_exits_1_and_a_named_project_with_no_index_reads_as_not_read() {
    let home = home();
    let lines: String = (0..151).map(|n| format!("- [m{n}](m{n}.md)\n")).collect();
    write(home.path(), "memory/big/MEMORY.md", &lines);
    for n in 0..151 {
        write(home.path(), &format!("memory/big/m{n}.md"), &memory("m"));
    }
    let (code, out, _) = run(home.path(), &["big"]);
    assert_eq!(code, Some(1));
    assert!(
        out.contains("big: MEMORY.md is past the headroom of 150 lines or 18,750 characters\n"),
        "{out}"
    );
    let (code, out, _) = run(home.path(), &["empty"]);
    assert_eq!(
        (code, out.as_str()),
        (Some(0), "empty: MEMORY.md not read\n")
    );
}

#[test]
fn a_project_that_is_no_name_is_refused() {
    let home = home();
    let (code, _, err) = run(home.path(), &["../x"]);
    assert_eq!(code, Some(1));
    assert!(err.contains("no directory name"), "{err}");
}

fn set_mode(path: &Path, mode: u32) {
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).expect("the mode");
}

#[test]
fn a_memory_directory_that_cannot_be_read_fails_the_check_and_is_named() {
    let home = home();
    clean(home.path(), "alpha");
    let memory = home.path().join("memory");
    set_mode(&memory, 0o000);
    let runs = [
        run(home.path(), &[]),
        run(home.path(), &["--json"]),
        run(home.path(), &["alpha"]),
    ];
    set_mode(&memory, 0o755);
    for (code, out, err) in runs {
        assert_eq!((code, out.as_str()), (Some(75), ""));
        assert!(
            err.contains(&format!("could not read {}:", memory.display())),
            "{err}"
        );
    }
}

#[test]
fn a_memory_path_that_is_a_file_fails_the_check_and_is_named() {
    let home = home();
    write(home.path(), "memory", "not a directory\n");
    let memory = home.path().join("memory");
    for words in [&[][..], &["alpha"]] {
        let (code, out, err) = run(home.path(), words);
        assert_eq!((code, out.as_str()), (Some(75), ""));
        assert!(
            err.contains(&format!("could not read {}:", memory.display())),
            "{err}"
        );
    }
}

#[test]
fn a_memory_link_that_leads_nowhere_fails_the_check_and_is_named() {
    let home = home();
    let memory = home.path().join("memory");
    std::os::unix::fs::symlink(home.path().join("gone"), &memory).expect("the link");
    for words in [&[][..], &["alpha"]] {
        let (code, out, err) = run(home.path(), words);
        assert_eq!((code, out.as_str()), (Some(75), ""));
        assert!(
            err.contains(&format!("could not read {}:", memory.display())),
            "{err}"
        );
    }
}

#[test]
fn a_project_link_that_leads_nowhere_fails_the_check_and_the_printed_map_and_is_named() {
    let home = home();
    clean(home.path(), "beta");
    let alpha = home.path().join("memory/alpha");
    std::os::unix::fs::symlink(home.path().join("gone"), &alpha).expect("the link");
    for words in [
        &["check"][..],
        &["check", "alpha"],
        &["regroup", "alpha", "--print-map"],
    ] {
        let (code, out, err) = team(home.path(), words);
        assert_eq!((code, out.as_str()), (Some(75), ""), "{words:?}");
        assert!(
            err.contains(&format!("could not read {}:", alpha.display())),
            "{err}"
        );
    }
    assert_eq!(run(home.path(), &["beta"]).0, Some(0));
}

#[test]
fn an_index_link_that_leads_nowhere_fails_the_check_and_is_named() {
    let home = home();
    write(home.path(), "memory/alpha/a.md", &memory("a"));
    let index = home.path().join("memory/alpha/MEMORY.md");
    std::os::unix::fs::symlink(home.path().join("gone"), &index).expect("the link");
    for words in [&[][..], &["alpha"]] {
        let (code, out, err) = run(home.path(), words);
        assert_eq!((code, out.as_str()), (Some(75), ""), "{words:?}");
        assert!(
            err.contains(&format!("could not read {}:", index.display())),
            "{err}"
        );
    }
}

#[test]
fn an_index_that_is_no_plain_file_fails_the_check_and_is_named() {
    let linked = |index: &Path| {
        let good = index.with_file_name("elsewhere.txt");
        std::fs::write(&good, "- [the a](a.md)\n").expect("a good index");
        std::os::unix::fs::symlink(&good, index).expect("the link");
    };
    let dead = |index: &Path| {
        std::os::unix::fs::symlink(index.with_file_name("nothing"), index).expect("the link");
    };
    let directory = |index: &Path| std::fs::create_dir(index).expect("a directory");
    let no_plain_file =
        "it is no plain file, so the memories are not checked: put a plain file there";
    for (index_is, cause) in [
        (&linked as &dyn Fn(&Path), no_plain_file),
        (&dead, "No such file or directory (os error 2)"),
        (&directory, no_plain_file),
    ] {
        let home = home();
        write(home.path(), "memory/alpha/a.md", &memory("a"));
        let index = home.path().join("memory/alpha/MEMORY.md");
        index_is(&index);
        for words in [&[][..], &["alpha"]] {
            let (code, out, err) = run(home.path(), words);
            assert_eq!((code, out.as_str()), (Some(75), ""), "{words:?}");
            assert!(
                err.contains(&format!("could not read {}: {cause}", index.display())),
                "{err}"
            );
        }
    }
}

#[test]
fn mark_prints_each_files_mark_with_no_teamd_and_a_stamp_leaves_it_as_it_was() {
    use team_model::memory::{Checker, mark, stamp};
    let home = home();
    let plain = memory("a");
    let day = "2026-12-20".parse().expect("a day");
    let stamped = stamp(&plain, day, &Checker::Approve).expect("stamped");
    write(home.path(), "a.md", &plain);
    write(home.path(), "b.md", &stamped);
    write(home.path(), "c.md", &format!("{plain}More.\n"));
    write(home.path(), "d.md", &plain);
    let at = |name: &str| home.path().join(name).display().to_string();
    let files = [at("a.md"), at("b.md"), at("c.md"), at("d.md")];
    set_mode(&home.path().join("d.md"), 0o000);
    let words: Vec<&str> = ["mark"]
        .into_iter()
        .chain(files.iter().map(String::as_str))
        .collect();
    let (code, out, err) = team(home.path(), &words);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    let known = mark(Some(&plain));
    let edited = mark(Some(&format!("{plain}More.\n")));
    assert_ne!(known, edited);
    assert_eq!(
        out,
        format!(
            "{known}\t{}\n{known}\t{}\n{edited}\t{}\n-\t{}\n",
            files[0], files[1], files[2], files[3]
        )
    );
}

#[test]
fn mark_names_a_file_that_is_not_there_and_prints_no_mark() {
    let home = home();
    write(home.path(), "a.md", &memory("a"));
    let there = home.path().join("a.md").display().to_string();
    let gone = home.path().join("gone.md").display().to_string();
    let (code, out, err) = team(home.path(), &["mark", &there, &gone]);
    assert_eq!((code, out.as_str()), (Some(1), ""));
    assert!(err.contains(&format!("{gone} is not there")), "{err}");
}
