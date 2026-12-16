#![cfg(test)]
#![allow(clippy::panic, reason = "a failed row is the test's report")]

use std::path::{Path, PathBuf};

use team_model::codegraph::{
    BuiltinServer, Channel, Filter, INDEX, LaunchFacts, Search, SimpleCommand, builtin_servers,
    bundled_launcher, query_call, reminder, reminder_due, simple_commands, tree_searches,
};
use team_model::role::Role;

const ROOT: &str = "/work/tree";
const HOME: &str = "/home/u";

fn due(command: &str) -> Option<Search> {
    reminder_due(command, Path::new(ROOT), Path::new(ROOT), Path::new(HOME))
}

fn search(program: &str, pattern: Option<&str>, paths: &[&str], filters: &[Filter]) -> Search {
    Search {
        program: program.to_owned(),
        pattern: pattern.map(str::to_owned),
        paths: paths.iter().map(|path| (*path).to_owned()).collect(),
        filters: filters.to_vec(),
    }
}

fn glob(text: &str) -> Filter {
    Filter::Glob(text.to_owned())
}

fn kind(text: &str) -> Filter {
    Filter::Type(text.to_owned())
}

#[test]
fn the_index_is_the_codegraph_database_under_the_root() {
    assert_eq!(INDEX, ".codegraph/codegraph.db");
}

#[test]
fn the_reader_yields_simple_commands_their_words_and_whether_each_heads_a_pipeline() {
    let command = |words: &[&str], head: bool| SimpleCommand {
        words: words.iter().map(|word| (*word).to_owned()).collect(),
        head,
    };
    for (text, expected) in [
        (
            "grep \"a b\" 'c d' $'e\\tf' g\\ h",
            vec![command(&["grep", "a b", "c d", "e\tf", "g h"], true)],
        ),
        (
            "a; b && c || d & e\nf",
            ["a", "b", "c", "d", "e", "f"]
                .map(|word| command(&[word], true))
                .to_vec(),
        ),
        (
            "a | b |& c; d",
            vec![
                command(&["a"], true),
                command(&["b"], false),
                command(&["c"], false),
                command(&["d"], true),
            ],
        ),
        (
            "A=1 B=x\\ y command nohup nice -n 5 time -p env -i -u X C=2 timeout -s KILL 5 exec grep x",
            vec![command(&["grep", "x"], true)],
        ),
        ("builtin cd /x", vec![command(&["cd", "/x"], true)]),
        (
            "{ grep x; } ( ls )",
            vec![command(&["grep", "x"], true), command(&["ls"], true)],
        ),
        (
            "echo $(grep -r x .) `grep -r y .` <(grep -r z .) \"$(a)\"",
            vec![command(
                &[
                    "echo",
                    "$(grep -r x .)",
                    "`grep -r y .`",
                    "<(grep -r z .)",
                    "$(a)",
                ],
                true,
            )],
        ),
        (
            "grep x 2>/dev/null >out <in 2>&1 &>log",
            vec![command(&["grep", "x"], true)],
        ),
        (
            "cat <<'EOF' >f\ngrep -r x .\nEOF\nls",
            vec![command(&["cat"], true), command(&["ls"], true)],
        ),
        (
            "ls # grep -r x .\npwd",
            vec![command(&["ls"], true), command(&["pwd"], true)],
        ),
        ("a\\\nb", vec![command(&["ab"], true)]),
        (
            "echo 'x; grep -r y .'",
            vec![command(&["echo", "x; grep -r y ."], true)],
        ),
        ("", vec![]),
    ] {
        assert_eq!(simple_commands(text), expected, "{text:?}");
    }
}

#[test]
fn tree_searches_reads_each_programs_pattern_paths_and_filters() {
    for (text, expected) in [
        (
            "grep -rn foo src lib",
            vec![search("grep", Some("foo"), &["src", "lib"], &[])],
        ),
        ("grep -n foo src", vec![]),
        ("grep -er x", vec![]),
        ("grep -re x", vec![search("grep", Some("x"), &["."], &[])]),
        (
            "grep --include=*.rs -r foo",
            vec![search("grep", Some("foo"), &["."], &[glob("*.rs")])],
        ),
        (
            "grep --include '*.md' -R -e foo -e bar src",
            vec![search("grep", Some("foo"), &["src"], &[glob("*.md")])],
        ),
        (
            "grep -d recurse foo",
            vec![search("grep", Some("foo"), &["."], &[])],
        ),
        (
            "grep --directories=recurse -- -x src",
            vec![search("grep", Some("-x"), &["src"], &[])],
        ),
        (
            "grep foo -r src",
            vec![search("grep", Some("foo"), &["src"], &[])],
        ),
        ("ugrep foo src", vec![]),
        ("ug -rn foo", vec![search("ug", Some("foo"), &["."], &[])]),
        (
            "/usr/bin/egrep -r foo",
            vec![search("egrep", Some("foo"), &["."], &[])],
        ),
        (
            "git -C d grep foo src",
            vec![search("git grep", Some("foo"), &["d/src"], &[])],
        ),
        (
            "git -C d grep foo",
            vec![search("git grep", Some("foo"), &["d"], &[])],
        ),
        (
            "git grep -n foo -- '*.sh' ':(glob)**/*.md'",
            vec![search(
                "git grep",
                Some("foo"),
                &["*.sh", "**/*.md"],
                &[glob("*.sh"), glob("**/*.md")],
            )],
        ),
        ("git log --grep foo", vec![]),
        ("rg foo", vec![search("rg", Some("foo"), &["."], &[])]),
        ("rg --files", vec![search("rg", None, &["."], &[])]),
        ("rg --files src", vec![search("rg", None, &["src"], &[])]),
        (
            "rg -e foo -t rust -g '*.rs' -g '!*.md' --iglob=*.toml src",
            vec![search(
                "rg",
                Some("foo"),
                &["src"],
                &[kind("rust"), glob("*.rs"), glob("*.toml")],
            )],
        ),
        ("ag foo lib", vec![search("ag", Some("foo"), &["lib"], &[])]),
        (
            "ack --type=sh foo",
            vec![search("ack", Some("foo"), &["."], &[kind("sh")])],
        ),
        (
            "find . src -name '*.rs' -type f",
            vec![search("find", Some("*.rs"), &[".", "src"], &[glob("*.rs")])],
        ),
        (
            "bfs -name x",
            vec![search("bfs", Some("x"), &["."], &[glob("x")])],
        ),
        ("find . -type f", vec![search("find", None, &["."], &[])]),
        (
            "fd -e rs foo src",
            vec![search("fd", Some("foo"), &["src"], &[glob("*.rs")])],
        ),
        (
            "fd -e rs",
            vec![search("fd", None, &["."], &[glob("*.rs")])],
        ),
        (
            "fdfind -g '*.rs' src",
            vec![search("fdfind", Some("*.rs"), &["src"], &[glob("*.rs")])],
        ),
        ("cat f | grep -r x .", vec![]),
        ("command -v rg", vec![]),
        ("ls -R", vec![]),
    ] {
        assert_eq!(tree_searches(text), expected, "{text:?}");
    }
}

struct Row {
    command: &'static str,
    due: bool,
    twin: Option<&'static str>,
}

const fn yes(command: &'static str) -> Row {
    Row {
        command,
        due: true,
        twin: None,
    }
}

const fn no(command: &'static str, twin: &'static str) -> Row {
    Row {
        command,
        due: false,
        twin: Some(twin),
    }
}

const ROWS: &[Row] = &[
    yes("grep -rn foo src"),
    no("grep -n foo src", "grep -rn foo src"),
    no("grep -er x", "grep -re x"),
    yes("grep --include=*.rs -r foo"),
    yes("grep -R foo ."),
    yes("grep --recursive foo"),
    yes("grep --dereference-recursive foo"),
    yes("grep -d recurse foo"),
    yes("grep --directories=recurse foo"),
    yes("egrep -r foo"),
    yes("fgrep -r foo"),
    yes("ugrep -r foo"),
    no("ugrep foo src", "ugrep -r foo src"),
    yes("ug -rn foo"),
    yes("git -C d grep foo"),
    yes("git grep foo"),
    no("git -C /elsewhere grep foo", "git -C d grep foo"),
    no("git log --grep foo", "git grep foo"),
    yes("rg foo"),
    yes("rg --files"),
    yes("ag foo"),
    yes("ack foo"),
    yes("find . -name x"),
    yes("find . -name '*.rs'"),
    yes("bfs src -name x"),
    no("find /etc -name x", "find . -name x"),
    yes("fd -e rs"),
    yes("fdfind foo"),
    no("fd -e md", "fd -e rs"),
    no("ls -R", "grep -R x"),
    yes("grep -r 'a b' src"),
    yes("grep -r \"a b\" src"),
    yes("grep -r $'a\\tb' src"),
    yes("grep -r a\\ b src"),
    no("grep -n 'x; grep -r y .' src", "grep -n x; grep -r y ."),
    no("echo \"grep -r x .\"", "echo; grep -r x ."),
    no("echo $'grep -r x .'", "echo; grep -r x ."),
    no("echo grep\\ -r\\ x", "echo; grep -r x"),
    yes("true; grep -r x ."),
    yes("true && grep -r x ."),
    yes("false || grep -r x ."),
    yes("true\ngrep -r x ."),
    yes("sleep 1 & grep -r x ."),
    yes("grep -r x . | head"),
    no("cat f | grep -r x .", "cat f; grep -r x ."),
    no("cat f |& grep -r x .", "cat f && grep -r x ."),
    yes("FOO=1 grep -r x ."),
    yes("command grep -r x ."),
    no("command -v rg", "command rg foo"),
    no("command -V grep -r x .", "command grep -r x ."),
    no("command -pv rg", "command -p rg foo"),
    yes("exec grep -r x ."),
    yes("nohup grep -r x ."),
    yes("nice -n 5 grep -r x ."),
    yes("time -p grep -r x ."),
    yes("env -i A=1 grep -r x ."),
    yes("timeout -s KILL 5 grep -r x ."),
    yes("timeout 5s rg x"),
    yes("{ grep -r x .; }"),
    yes("(cd sub && rg x)"),
    no("echo $(grep -r x .)", "echo; grep -r x ."),
    no("echo `grep -r x .`", "echo; grep -r x ."),
    no("diff <(grep -r x .) y", "diff y; grep -r x ."),
    no("cat <<EOF\ngrep -r x .\nEOF", "cat\ngrep -r x ."),
    no("ls # grep -r x .", "ls; grep -r x ."),
    no("cd /elsewhere && grep -r x .", "cd sub && grep -r x ."),
    yes("cd sub && grep -r x ."),
    no("cd .. && grep -r x .", "cd sub/.. && grep -r x ."),
    yes("cd /elsewhere && cd /work/tree/src && grep -r x ."),
    yes("cd && grep -r x ."),
    yes("cd - && grep -r x ."),
    yes("cd $D && grep -r x ."),
    no("grep -r x ~/notes", "grep -r x ./notes"),
    no("grep -r x ~", "grep -r x ."),
    no("grep -r x /etc", "grep -r x /work/tree/src"),
    no("grep -r x /work/treehouse", "grep -r x /work/tree/house"),
    no("grep -r x /work/tree/..", "grep -r x /work/tree/."),
    yes("grep -r x /work/tree/../tree/src"),
    yes("grep -r x $DIR"),
    yes("grep -r x \"$DIR/src\""),
    yes("grep -r x `pwd`"),
    yes("grep -r x /etc src"),
    yes("rg x 'src/**/*.rs'"),
    no("rg x '/etc/*/y'", "rg x 'src/*/y'"),
    no("grep -r --include=*.sh x .", "grep -r --include=*.rs x ."),
    no(
        "grep -r --include '*.md' x .",
        "grep -r --include '*.rs' x .",
    ),
    no(
        "grep -r --include=*.sh --include=*.bats x .",
        "grep -r --include=*.sh --include=*.rs x .",
    ),
    no(
        "grep -r --include=*.{sh,md} x .",
        "grep -r --include=*.{sh,rs} x .",
    ),
    no("grep -r --include=*.MD x .", "grep -r --include=*.RS x ."),
    yes("grep -r --include=Makefile x ."),
    yes("grep -r --include=*.* x ."),
    no("rg -t md x", "rg -t rust x"),
    no("rg --type=sh x", "rg --type=rust x"),
    yes("rg -g '*.rs' -g '*.md' x"),
    no("rg -g '*.md' x", "rg -g '*.rs' x"),
    yes("rg -g '!*.md' x"),
    no("find . -name '*.json'", "find . -name '*.rs'"),
    no("git grep x -- '*.sh'", "git grep x -- '*.rs'"),
    no(
        "git grep x -- ':(glob)**/*.md'",
        "git grep x -- ':(glob)**/*.rs'",
    ),
    no("fd -e sh -e bats", "fd -e sh -e rs"),
];

#[test]
fn the_reminder_is_due_for_a_recursive_search_of_the_tree_that_is_not_filtered_away() {
    for row in ROWS {
        assert_eq!(due(row.command).is_some(), row.due, "{:?}", row.command);
        if let Some(twin) = row.twin {
            assert!(
                due(twin).is_some(),
                "{:?}: its twin {twin:?} must be due, so the row tests only its clause",
                row.command
            );
        }
    }
}

#[test]
fn the_due_search_is_the_first_inside_the_tree_and_not_filtered_away() {
    assert_eq!(
        due("grep -r x /etc; rg -t md y; grep -r z src | head"),
        Some(search("grep", Some("z"), &["src"], &[]))
    );
}

#[test]
fn the_home_and_the_current_directory_decide_inside() {
    let inside = |command: &str, cwd: &str, home: &str| {
        reminder_due(command, Path::new(cwd), Path::new(ROOT), Path::new(home)).is_some()
    };
    assert!(inside("grep -r x ~/src", "/elsewhere", "/work/tree"));
    assert!(inside("grep -r x ~", "/elsewhere", "/work/tree"));
    assert!(!inside("grep -r x .", "/elsewhere", HOME));
    assert!(inside("grep -r x tree", "/work", HOME));
    assert!(inside("grep -r x ..", "/work/tree/src", HOME));
    assert!(!inside("grep -r x ../..", "/work/tree/src", HOME));
}

#[test]
fn the_reminder_is_one_line_naming_the_tool_and_the_cleaned_pattern() {
    let line = |pattern: Option<&str>| reminder(&search("grep", pattern, &["."], &[]));
    assert_eq!(
        line(Some("foo")),
        "CodeGraph: this worktree is indexed, so the codegraph_explore tool, or codegraph explore \"foo\", finds where code is and what calls it in one call; grep stays right for literal text, config and files CodeGraph does not index (bash, Markdown)."
    );
    assert!(line(Some("a\"b`c\\d\te\u{7}f\ng")).contains("codegraph explore \"abcdefg\","));
    assert!(line(Some("  spaced  ")).contains("codegraph explore \"spaced\","));
    let long = "x".repeat(59) + "é" + &"y".repeat(20);
    assert!(line(Some(&long)).contains(&format!("codegraph explore \"{}é\",", "x".repeat(59))));
    for empty in [None, Some(""), Some(" \"` ")] {
        assert!(
            line(empty).contains("codegraph explore \"<symbol names or a question>\","),
            "{empty:?}"
        );
    }
    for pattern in [None, Some("foo"), Some(long.as_str())] {
        let text = line(pattern);
        assert!(
            text.chars().count() <= 300 && !text.contains('\n'),
            "{text}"
        );
    }
}

#[test]
fn a_query_call_is_the_mcp_tool_or_a_codegraph_query_subcommand() {
    assert_eq!(
        query_call("mcp__codegraph__codegraph_explore", ""),
        Some(Channel::Mcp)
    );
    assert_eq!(
        query_call("mcp__codegraph__codegraph_node", ""),
        Some(Channel::Mcp)
    );
    for verb in [
        "explore",
        "node",
        "query",
        "context",
        "callers",
        "callees",
        "impact",
        "implementations",
        "affected",
        "files",
    ] {
        assert_eq!(
            query_call("Bash", &format!("codegraph {verb} x")),
            Some(Channel::Cli),
            "{verb}"
        );
    }
    for (tool, command, expected) in [
        ("Bash", "codegraph sync", None),
        ("Bash", "codegraph status", None),
        ("Bash", "codegraph init", None),
        ("Bash", "codegraph index", None),
        ("Bash", "codegraph --verbose explore x", Some(Channel::Cli)),
        ("Bash", "cd src && codegraph explore x", Some(Channel::Cli)),
        ("Bash", "echo x | codegraph query x", Some(Channel::Cli)),
        ("Bash", "echo codegraph explore x", None),
        ("Bash", "echo $(codegraph explore x)", None),
        ("Bash", "grep -r x .", None),
        ("Read", "codegraph explore x", None),
        ("mcp__team__report", "", None),
    ] {
        assert_eq!(query_call(tool, command), expected, "{tool} {command:?}");
    }
}

fn facts(indexed: bool, codegraph: Option<&str>) -> LaunchFacts {
    LaunchFacts {
        launcher: PathBuf::from("/code/bin/team"),
        task: "T7".to_owned(),
        session: "T7-builder-04".to_owned(),
        worktree: PathBuf::from("/work/tree"),
        indexed,
        codegraph: codegraph.map(PathBuf::from),
    }
}

fn team() -> BuiltinServer {
    BuiltinServer::Team {
        launcher: PathBuf::from("/code/bin/team"),
        task: "T7".to_owned(),
        session: "T7-builder-04".to_owned(),
    }
}

fn codegraph() -> BuiltinServer {
    BuiltinServer::CodeGraph {
        launcher: PathBuf::from("/code/bin/team"),
        program: PathBuf::from("/usr/bin/codegraph"),
        worktree: PathBuf::from("/work/tree"),
    }
}

#[test]
fn the_built_in_servers_are_team_for_every_role_but_topic_and_codegraph_for_an_indexed_worker_with_codegraph_found()
 {
    let with = Some("/usr/bin/codegraph");
    let cases = [
        (Role::Planner, true, with, vec![team(), codegraph()]),
        (Role::Builder, true, with, vec![team(), codegraph()]),
        (Role::Reviewer, true, with, vec![team(), codegraph()]),
        (Role::Ops, true, with, vec![team()]),
        (Role::Topic, true, with, vec![]),
        (Role::Planner, false, with, vec![team()]),
        (Role::Builder, false, with, vec![team()]),
        (Role::Reviewer, false, with, vec![team()]),
        (Role::Ops, false, with, vec![team()]),
        (Role::Topic, false, with, vec![]),
        (Role::Planner, true, None, vec![team()]),
        (Role::Builder, true, None, vec![team()]),
        (Role::Reviewer, true, None, vec![team()]),
        (Role::Ops, true, None, vec![team()]),
        (Role::Topic, true, None, vec![]),
        (Role::Planner, false, None, vec![team()]),
        (Role::Builder, false, None, vec![team()]),
        (Role::Reviewer, false, None, vec![team()]),
        (Role::Ops, false, None, vec![team()]),
        (Role::Topic, false, None, vec![]),
        (Role::Coordinator, true, with, vec![team()]),
        (Role::Assistant, true, with, vec![team()]),
        (Role::AssistantRead, true, with, vec![team()]),
    ];
    for (role, indexed, program, expected) in cases {
        assert_eq!(
            builtin_servers(role, &facts(indexed, program)),
            expected,
            "{role:?} indexed {indexed} codegraph {program:?}"
        );
    }
}

#[test]
fn the_bundled_launcher_is_beside_the_npm_shim_for_each_os_and_architecture() {
    let shim = Path::new("/n/lib/node_modules/@colbymchenry/codegraph/dist/npm-shim.js");
    for (os, arch, package) in [
        ("linux", "x86_64", "codegraph-linux-x64"),
        ("linux", "aarch64", "codegraph-linux-arm64"),
        ("macos", "x86_64", "codegraph-darwin-x64"),
        ("macos", "aarch64", "codegraph-darwin-arm64"),
    ] {
        assert_eq!(
            bundled_launcher(shim, os, arch),
            Some(PathBuf::from(format!(
                "/n/lib/node_modules/@colbymchenry/codegraph/dist/node_modules/@colbymchenry/{package}/bin/codegraph"
            ))),
            "{os} {arch}"
        );
    }
}

#[test]
fn no_bundled_launcher_for_another_file_name_or_an_unmapped_os_or_architecture() {
    let shim = Path::new("/n/dist/npm-shim.js");
    assert_eq!(
        bundled_launcher(Path::new("/usr/bin/codegraph"), "linux", "x86_64"),
        None
    );
    assert_eq!(
        bundled_launcher(Path::new("/n/dist/npm-shim.mjs"), "linux", "x86_64"),
        None
    );
    assert_eq!(bundled_launcher(Path::new("/"), "linux", "x86_64"), None);
    assert_eq!(bundled_launcher(shim, "windows", "x86_64"), None);
    assert_eq!(bundled_launcher(shim, "linux", "riscv64"), None);
}
