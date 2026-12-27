use std::collections::BTreeMap;

use serde_json::Value;

use super::{Problem, Tree};
use crate::builtin_servers::BuiltinServer;
use crate::rules::Rule;

pub const DIRECTORY: &str = "toolkits";

pub const ONE_OWNER: &str = "toolkits.one-owner";

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Kind {
    Skill,
    Agent,
    Server,
}

impl Kind {
    fn word(self) -> &'static str {
        match self {
            Self::Skill => "skill",
            Self::Agent => "agent",
            Self::Server => "server",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shipped {
    pub kind: Kind,
    pub name: String,
    pub path: String,
    pub line: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Toolkit {
    pub name: String,
    pub shipped: Vec<Shipped>,
}

fn problem(path: &str, line: usize, text: String) -> Problem {
    Problem {
        path: path.to_owned(),
        line,
        rule: ONE_OWNER.to_owned(),
        problem: text,
    }
}

#[must_use]
pub fn one_owner(toolkits: &[Toolkit]) -> Vec<Problem> {
    let mut found = Vec::new();
    let mut first: BTreeMap<(Kind, &str), (&str, &Shipped)> = BTreeMap::new();
    for toolkit in toolkits {
        for shipped in &toolkit.shipped {
            if shipped.kind == Kind::Server && BuiltinServer::NAMES.contains(&shipped.name.as_str())
            {
                found.push(problem(
                    &shipped.path,
                    shipped.line,
                    format!(
                        "toolkit {} ships a server named {}, which the launch adds itself, so the launch's would replace it",
                        toolkit.name, shipped.name
                    ),
                ));
            }
            match first.get(&(shipped.kind, shipped.name.as_str())) {
                Some((owner, held)) => found.push(problem(
                    &shipped.path,
                    shipped.line,
                    format!(
                        "toolkit {} ships the {} name {}, which toolkit {} ships too ({}:{}), so one would replace the other",
                        toolkit.name,
                        shipped.kind.word(),
                        shipped.name,
                        owner,
                        held.path,
                        held.line
                    ),
                )),
                None => {
                    first.insert((shipped.kind, &shipped.name), (&toolkit.name, shipped));
                }
            }
        }
    }
    found
}

fn front_matter_name(text: &str) -> Result<(String, usize), String> {
    let mut lines = text.lines().enumerate();
    if lines.next().map(|(_, line)| line.trim_end()) != Some("---") {
        return Err("it has no front matter, a first line of ---".to_owned());
    }
    let mut name = None;
    for (index, line) in lines {
        if line.trim_end() == "---" {
            return name.ok_or_else(|| "its front matter has no name: line".to_owned());
        }
        if name.is_none()
            && let Some(value) = line.strip_prefix("name:")
        {
            let value = value.trim().trim_matches(['"', '\'']).trim();
            if value.is_empty() {
                return Err(format!("its name: on line {} is empty", index + 1));
            }
            name = Some((value.to_owned(), index + 1));
        }
    }
    Err("its front matter is never closed by a line of ---".to_owned())
}

fn line_of_key(text: &str, key: &str) -> usize {
    let quoted = format!("\"{key}\"");
    text.lines()
        .position(|line| line.contains(&quoted))
        .map_or(1, |index| index + 1)
}

fn servers_of(text: &str) -> Result<Vec<(String, usize)>, String> {
    let value: Value =
        serde_json::from_str(text).map_err(|error| format!("it is not JSON: {error}"))?;
    let Some(root) = value.as_object() else {
        return Err("it is not a JSON object".to_owned());
    };
    match root.get("mcpServers") {
        None => Ok(Vec::new()),
        Some(Value::Object(servers)) => Ok(servers
            .keys()
            .map(|name| (name.clone(), line_of_key(text, name)))
            .collect()),
        Some(_) => Err("its mcpServers is not an object".to_owned()),
    }
}

fn read_toolkit(
    name: &str,
    files: &[String],
    tree: &dyn Tree,
    found: &mut Vec<Problem>,
) -> Toolkit {
    let base = format!("{DIRECTORY}/{name}/");
    let mut shipped = Vec::new();
    for path in files
        .iter()
        .filter_map(|path| path.strip_prefix(&base).map(|rest| (path, rest)))
    {
        let (path, rest) = path;
        let parts: Vec<&str> = rest.split('/').collect();
        let text = || tree.text(path);
        match parts.as_slice() {
            [".mcp.json"] => match text()
                .ok_or_else(|| "it cannot be read".to_owned())
                .and_then(|text| servers_of(&text))
            {
                Ok(servers) => shipped.extend(servers.into_iter().map(|(server, line)| Shipped {
                    kind: Kind::Server,
                    name: server,
                    path: path.clone(),
                    line,
                })),
                Err(why) => found.push(problem(
                    path,
                    1,
                    format!("toolkit {name}'s .mcp.json does not read: {why}"),
                )),
            },
            ["skills", _, "SKILL.md"] => match text()
                .ok_or_else(|| "it cannot be read".to_owned())
                .and_then(|text| front_matter_name(&text))
            {
                Ok((skill, line)) => shipped.push(Shipped {
                    kind: Kind::Skill,
                    name: skill,
                    path: path.clone(),
                    line,
                }),
                Err(why) => found.push(problem(
                    path,
                    1,
                    format!("a skill of toolkit {name} does not read: {why}"),
                )),
            },
            ["agents", folders @ .., file] if let Some(stem) = file.strip_suffix(".md") => {
                match text().ok_or_else(|| "it cannot be read".to_owned()) {
                    Ok(text) => {
                        let (listed, line) =
                            front_matter_name(&text).unwrap_or_else(|_| (stem.to_owned(), 1));
                        let mut segments = folders.to_vec();
                        segments.push(&listed);
                        shipped.push(Shipped {
                            kind: Kind::Agent,
                            name: segments.join(":"),
                            path: path.clone(),
                            line,
                        });
                    }
                    Err(why) => found.push(problem(
                        path,
                        1,
                        format!("an agent of toolkit {name} does not read: {why}"),
                    )),
                }
            }
            _ => {}
        }
    }
    Toolkit {
        name: name.to_owned(),
        shipped,
    }
}

#[must_use]
pub fn read(tree: &dyn Tree) -> (Vec<Toolkit>, Vec<Problem>) {
    let files = tree.files();
    let mut names: Vec<&str> = files
        .iter()
        .filter_map(|path| path.strip_prefix("toolkits/")?.split_once('/'))
        .map(|(name, _)| name)
        .collect();
    names.sort_unstable();
    names.dedup();
    let mut found = Vec::new();
    let toolkits = names
        .into_iter()
        .map(|name| read_toolkit(name, &files, tree, &mut found))
        .collect();
    (toolkits, found)
}

#[must_use]
pub fn problems(rules: &[Rule], tree: &dyn Tree) -> Vec<Problem> {
    if !rules.iter().any(|rule| rule.id == ONE_OWNER) {
        return Vec::new();
    }
    let (toolkits, mut found) = read(tree);
    found.extend(one_owner(&toolkits));
    found
}
