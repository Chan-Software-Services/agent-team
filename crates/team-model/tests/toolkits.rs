#![cfg(test)]

use std::collections::BTreeMap;
use std::path::Path;

use team_model::check::toolkits::{
    Kind, ONE_OWNER, Shipped, Toolkit, one_owner, problems as toolkit_problems, read,
};
use team_model::check::{Problem, Tree};
use team_model::codegraph::BuiltinServer;
use team_model::rules::{self, Rule};

#[derive(Default)]
struct Memory {
    files: BTreeMap<String, String>,
}

impl Memory {
    fn file(mut self, path: &str, text: &str) -> Self {
        self.files.insert(path.to_owned(), text.to_owned());
        self
    }
}

impl Tree for Memory {
    fn files(&self) -> Vec<String> {
        self.files.keys().cloned().collect()
    }

    fn text(&self, path: &str) -> Option<String> {
        self.files.get(path).cloned()
    }

    fn has_symbol(&self, _path: &str, _symbol: &str) -> bool {
        false
    }
}

fn skill(name: &str) -> String {
    format!("---\nname: {name}\ndescription: A skill.\n---\n\n# {name}\n")
}

fn servers(names: &[&str]) -> String {
    let body: Vec<String> = names
        .iter()
        .map(|name| format!("    \"{name}\": {{ \"command\": \"node\" }}"))
        .collect();
    format!("{{\n  \"mcpServers\": {{\n{}\n  }}\n}}\n", body.join(",\n"))
}

fn shipped(kind: Kind, name: &str, path: &str) -> Shipped {
    Shipped {
        kind,
        name: name.to_owned(),
        path: path.to_owned(),
        line: 1,
    }
}

fn toolkit(name: &str, shipped: Vec<Shipped>) -> Toolkit {
    Toolkit {
        name: name.to_owned(),
        shipped,
    }
}

fn path_line_and_reason(found: &[Problem]) -> Vec<String> {
    found
        .iter()
        .map(|problem| {
            assert_eq!(problem.rule, ONE_OWNER);
            format!("{}:{}: {}", problem.path, problem.line, problem.problem)
        })
        .collect()
}

fn rules_of_registry() -> &'static [Rule] {
    rules::all().expect("the registry parses")
}

fn root() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn add_real(tree: &mut Memory, dir: &Path, relative: &str) {
    for entry in std::fs::read_dir(dir).expect("a directory") {
        let entry = entry.expect("an entry");
        let name = entry.file_name().to_string_lossy().into_owned();
        if name == "node_modules" {
            continue;
        }
        let here = format!("{relative}/{name}");
        if entry.path().is_dir() {
            add_real(tree, &entry.path(), &here);
        } else if name == ".mcp.json" || name == "SKILL.md" || here.contains("/agents/") {
            let text = std::fs::read_to_string(entry.path()).expect("a real file");
            tree.files.insert(here, text);
        }
    }
}

fn real_tree() -> Memory {
    let mut tree = Memory::default();
    add_real(&mut tree, &root().join("toolkits"), "toolkits");
    tree
}

#[test]
fn the_real_toolkits_ship_each_name_once_and_the_registry_names_the_rule() {
    let rules = rules_of_registry();
    assert_eq!(
        rules
            .iter()
            .filter(|rule| rule.area == "toolkits")
            .map(|rule| rule.id.as_str())
            .collect::<Vec<_>>(),
        [ONE_OWNER]
    );
    let tree = real_tree();
    let (toolkits, unread) = read(&tree);
    assert_eq!(path_line_and_reason(&unread), Vec::<String>::new());
    assert!(toolkits.len() >= 10, "{toolkits:?}");
    assert!(
        toolkits
            .iter()
            .flat_map(|toolkit| &toolkit.shipped)
            .any(|shipped| shipped.kind == Kind::Agent),
        "the spec-review toolkit's agents are read"
    );
    assert_eq!(
        path_line_and_reason(&toolkit_problems(rules, &tree)),
        Vec::<String>::new()
    );
}

#[test]
fn two_toolkits_shipping_one_skill_agent_or_server_name_are_named_with_both_owners() {
    let tree = Memory::default()
        .file("toolkits/a/skills/one/SKILL.md", &skill("same-skill"))
        .file("toolkits/b/skills/two/SKILL.md", &skill("same-skill"))
        .file("toolkits/a/agents/helper.md", "---\nname: helper\n---\n")
        .file("toolkits/b/agents/helper.md", "---\nname: helper\n---\n")
        .file("toolkits/a/.mcp.json", &servers(&["alpha", "shared"]))
        .file("toolkits/b/.mcp.json", &servers(&["shared"]))
        .file("toolkits/c/.mcp.json", &servers(&["alpha"]));
    let (toolkits, unread) = read(&tree);
    assert_eq!(path_line_and_reason(&unread), Vec::<String>::new());
    assert_eq!(
        path_line_and_reason(&one_owner(&toolkits)),
        [
            "toolkits/b/.mcp.json:3: toolkit b ships the server name shared, which toolkit a ships too (toolkits/a/.mcp.json:4), so one would replace the other",
            "toolkits/b/agents/helper.md:2: toolkit b ships the agent name helper, which toolkit a ships too (toolkits/a/agents/helper.md:2), so one would replace the other",
            "toolkits/b/skills/two/SKILL.md:2: toolkit b ships the skill name same-skill, which toolkit a ships too (toolkits/a/skills/one/SKILL.md:2), so one would replace the other",
            "toolkits/c/.mcp.json:3: toolkit c ships the server name alpha, which toolkit a ships too (toolkits/a/.mcp.json:3), so one would replace the other",
        ]
    );
}

#[test]
fn an_agent_is_named_as_the_harness_lists_it_by_its_front_matter_or_else_its_file() {
    let tree = Memory::default()
        .file("toolkits/a/agents/first.md", "---\nname: helper\n---\n")
        .file("toolkits/a/agents/plain.md", "# no front matter\n")
        .file("toolkits/a/agents/deep/one.md", "---\nname: nested\n---\n")
        .file("toolkits/b/agents/second.md", "---\nname: helper\n---\n")
        .file("toolkits/b/agents/other.md", "---\nname: plain\n---\n")
        .file("toolkits/b/agents/deep/nested.md", "---\ntools: x\n---\n")
        .file("toolkits/b/agents/nested.md", "---\nname: apart\n---\n");
    let (toolkits, unread) = read(&tree);
    assert_eq!(path_line_and_reason(&unread), Vec::<String>::new());
    assert_eq!(
        path_line_and_reason(&one_owner(&toolkits)),
        [
            "toolkits/b/agents/deep/nested.md:1: toolkit b ships the agent name deep:nested, which toolkit a ships too (toolkits/a/agents/deep/one.md:2), so one would replace the other",
            "toolkits/b/agents/other.md:2: toolkit b ships the agent name plain, which toolkit a ships too (toolkits/a/agents/plain.md:1), so one would replace the other",
            "toolkits/b/agents/second.md:2: toolkit b ships the agent name helper, which toolkit a ships too (toolkits/a/agents/first.md:2), so one would replace the other",
        ]
    );
}

#[test]
fn a_skill_an_agent_and_a_server_of_one_name_are_three_names_not_one() {
    let toolkits = [
        toolkit(
            "a",
            vec![
                shipped(Kind::Skill, "x", "toolkits/a/skills/x/SKILL.md"),
                shipped(Kind::Agent, "x", "toolkits/a/agents/x.md"),
            ],
        ),
        toolkit(
            "b",
            vec![shipped(Kind::Server, "x", "toolkits/b/.mcp.json")],
        ),
    ];
    assert_eq!(one_owner(&toolkits), Vec::<Problem>::new());
}

#[test]
fn a_server_named_as_one_the_launch_adds_is_refused_naming_the_launch_as_its_other_owner() {
    assert_eq!(BuiltinServer::NAMES, ["team", "codegraph"]);
    let tree = Memory::default()
        .file("toolkits/a/.mcp.json", &servers(&["team", "fine"]))
        .file("toolkits/b/.mcp.json", &servers(&["codegraph"]));
    let (toolkits, unread) = read(&tree);
    assert_eq!(path_line_and_reason(&unread), Vec::<String>::new());
    assert_eq!(
        path_line_and_reason(&one_owner(&toolkits)),
        [
            "toolkits/a/.mcp.json:3: toolkit a ships a server named team, which the launch adds itself, so the launch's would replace it",
            "toolkits/b/.mcp.json:3: toolkit b ships a server named codegraph, which the launch adds itself, so the launch's would replace it",
        ]
    );
}

#[test]
fn a_toolkit_whose_mcp_json_or_skill_front_matter_does_not_read_is_refused_by_its_path() {
    let tree = Memory::default()
        .file("toolkits/a/.mcp.json", "{ not json")
        .file("toolkits/b/.mcp.json", "[]")
        .file("toolkits/c/.mcp.json", "{\"mcpServers\": []}")
        .file("toolkits/d/skills/one/SKILL.md", "# no front matter\n")
        .file(
            "toolkits/d/skills/two/SKILL.md",
            "---\ndescription: x\n---\n",
        )
        .file("toolkits/d/skills/three/SKILL.md", "---\nname: x\n")
        .file("toolkits/d/skills/four/SKILL.md", "---\nname:\n---\n")
        .file("toolkits/e/.mcp.json", "{}")
        .file(
            "toolkits/e/skills/ok/SKILL.md",
            "---\nname: \"quoted\"\n---\n",
        );
    let (toolkits, unread) = read(&tree);
    let found: Vec<String> = unread
        .iter()
        .map(|problem| format!("{}: {}", problem.path, problem.problem))
        .collect();
    assert_eq!(found.len(), 7, "{found:?}");
    assert!(found[0].starts_with(
        "toolkits/a/.mcp.json: toolkit a's .mcp.json does not read: it is not JSON: "
    ));
    assert_eq!(
        found[1..],
        [
            "toolkits/b/.mcp.json: toolkit b's .mcp.json does not read: it is not a JSON object",
            "toolkits/c/.mcp.json: toolkit c's .mcp.json does not read: its mcpServers is not an object",
            "toolkits/d/skills/four/SKILL.md: a skill of toolkit d does not read: its name: on line 2 is empty",
            "toolkits/d/skills/one/SKILL.md: a skill of toolkit d does not read: it has no front matter, a first line of ---",
            "toolkits/d/skills/three/SKILL.md: a skill of toolkit d does not read: its front matter is never closed by a line of ---",
            "toolkits/d/skills/two/SKILL.md: a skill of toolkit d does not read: its front matter has no name: line",
        ]
    );
    let e = toolkits
        .iter()
        .find(|toolkit| toolkit.name == "e")
        .expect("toolkit e");
    assert_eq!(
        e.shipped,
        [Shipped {
            kind: Kind::Skill,
            name: "quoted".to_owned(),
            path: "toolkits/e/skills/ok/SKILL.md".to_owned(),
            line: 2,
        }]
    );
}

#[test]
fn a_tree_whose_registry_lacks_the_rule_or_holds_no_toolkits_is_checked_for_nothing() {
    let tree = Memory::default().file("toolkits/a/.mcp.json", "{ not json");
    assert_eq!(toolkit_problems(&[], &tree), Vec::<Problem>::new());
    assert_eq!(
        toolkit_problems(rules_of_registry(), &Memory::default()),
        Vec::<Problem>::new()
    );
}
