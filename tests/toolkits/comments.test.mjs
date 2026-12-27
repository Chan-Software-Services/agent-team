// The comments toolkit as team-worker --toolkit comments loads it: its plugin layout, its manifest
// and the skills-only property of its files, the delete-comment skill's name, limits, order of
// steps, the four kinds with each one's action, the commands it runs, its queue item's front matter
// and its table's columns, its README's sections, and its eval case, whose scaffold one test runs to
// hold the prompt's `comment-check list` output to the files it lists.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "comments");
const read = (...parts) => readFileSync(join(toolkit, ...parts), "utf8");
const skill = () => read("skills", "delete-comment", "SKILL.md");
const frontmatterOf = (text) => text.match(/^---\n([\s\S]*?)\n---\n/)?.[1] ?? "";
const fieldOf = (frontmatter, name) => frontmatter.match(new RegExp(`^${name}: (.*)$`, "m"))?.[1];
// The text under a heading line, up to the next heading of its level or above; a "# " line in a
// fenced block is no heading.
const sectionOf = (text, heading) => {
  const after = text.split(`\n${heading}\n`)[1];
  assert.ok(after !== undefined, `there is no "${heading}" section`);
  const next = new RegExp(`^#{1,${heading.indexOf(" ")}} `);
  const lines = after.split("\n");
  let fenced = false;
  const end = lines.findIndex((line) => {
    if (line.startsWith("```")) fenced = !fenced;
    return !fenced && next.test(line);
  });
  return lines.slice(0, end < 0 ? lines.length : end).join("\n");
};
const holds = (text, parts, where) => {
  for (const part of parts) assert.ok(text.includes(part), `${where} does not say "${part}"`);
};

describe("the comments toolkit", () => {
  test("is a plugin named comments with one skill, its README and its evals, and nothing else", () => {
    const manifest = JSON.parse(read(".claude-plugin", "plugin.json"));
    assert.equal(manifest.name, "comments");
    assert.equal(manifest.version, "0.1.0");
    assert.equal(manifest.author?.name, "Daniel Chan");
    holds(manifest.description, ["the delete-comment skill"], "the manifest's description");
    assert.ok(manifest.description.endsWith("No MCP server, hook or script."), "the manifest's description's last sentence");
    assert.deepEqual(readdirSync(toolkit).sort(), [".claude-plugin", "README.md", "evals", "skills"]);
    assert.deepEqual(readdirSync(join(toolkit, "skills")), ["delete-comment"]);
  });

  // A skills-only toolkit launches on any project with no registry line, and skills-only is this
  // property of the toolkit's own files, as bin/team-worker's header defines it.
  test("is skills-only, so a launch takes it on a project whose registry does not list it", () => {
    const why = "bin/team-worker would refuse the toolkit on a project that does not list it";
    assert.deepEqual(readdirSync(join(toolkit, ".claude-plugin")), ["plugin.json"], why);
    const manifest = JSON.parse(read(".claude-plugin", "plugin.json"));
    for (const key of Object.keys(manifest)) {
      assert.ok(["name", "version", "description", "author"].includes(key), `plugin.json's ${key}: ${why}`);
    }
    for (const dir of readdirSync(join(toolkit, "skills"))) {
      assert.match(dir, /^[a-z0-9-]+$/, `skills/${dir}: ${why}`);
      assert.deepEqual(readdirSync(join(toolkit, "skills", dir)), ["SKILL.md"], `skills/${dir}: ${why}`);
      const text = read("skills", dir, "SKILL.md");
      assert.ok(text.startsWith("---\n"), `${dir} does not open with a frontmatter: ${why}`);
      assert.match(frontmatterOf(text), /^[\x20-\x7E\n]+$/, `${dir}'s frontmatter holds a byte that is no printable ASCII: ${why}`);
      // Claude Code runs a command a skill's text writes with an exclamation mark.
      assert.ok(!text.includes("!"), `${dir} holds an exclamation mark: ${why}`);
      for (const line of frontmatterOf(text).split("\n").filter((line) => !/^(\s|#|$)/.test(line))) {
        assert.match(line, /^(name|description|tools|model|omitClaudeMd|argument-hint):(\s|$)/, `${dir}, "${line.slice(0, 40)}": ${why}`);
      }
    }
  });
});

describe("the delete-comment skill", () => {
  test("is named delete-comment, takes a path, and keeps its description under 250 characters and its file under 8 kB", () => {
    const frontmatter = frontmatterOf(skill());
    assert.equal(fieldOf(frontmatter, "name"), "delete-comment");
    assert.equal(fieldOf(frontmatter, "argument-hint"), '"<path>"');
    const description = fieldOf(frontmatter, "description");
    assert.ok(description, "the skill has no description");
    assert.ok(description.length < 250, `its description is ${description.length} characters`);
    // The two ways a session comes to it: a cleanup, and comment-check's own message.
    holds(description, ["comment cleanup", "comment-check"], "the description");
    assert.ok(!description.includes(": "), "an unquoted description holding a colon and a space is no YAML");
    assert.ok(skill().includes("`/delete-comment <path>`"), "the skill does not give its usage");
    const size = Buffer.byteLength(skill());
    assert.ok(size < 8192, `the skill is ${size} bytes`);
  });

  test("is the only skill named delete-comment in any toolkit or the coordinator's plugin", () => {
    const named = [];
    for (const root of [join(repoRoot, "toolkits"), join(repoRoot, "plugins")]) {
      for (const plugin of readdirSync(root)) {
        const skills = join(root, plugin, "skills");
        if (!existsSync(skills)) continue;
        for (const dir of readdirSync(skills)) {
          const text = readFileSync(join(skills, dir, "SKILL.md"), "utf8");
          if (dir === "delete-comment" || /^name: delete-comment$/m.test(text)) named.push(`${plugin}/${dir}`);
        }
      }
    }
    assert.deepEqual(named, ["comments/delete-comment"]);
  });

  test("holds its five steps in the spec's order, each with its command or file", () => {
    const steps = [
      "## 1. List the comments",
      "`comment-check list <path> --json`",
      "## 2. Sort each comment into one kind",
      "## 3. Act on each kind",
      "## 4. Lower the baseline",
      "comment-check baseline --base <base>",
      "comment-check check --base <base>",
      "## 5. Write the table",
      "`.scratch/task/comment-table.md`",
    ];
    const text = skill();
    const at = steps.map((step) => text.indexOf(step));
    steps.forEach((step, i) => assert.ok(at[i] >= 0, `the skill does not name ${step}`));
    assert.deepEqual([...at].sort((a, b) => a - b), at, "the skill's steps are out of order");
    holds(sectionOf(text, "## 4. Lower the baseline"), ["tests for each file you touched", "your brief"], "step 4");
  });

  test("ends each step on what tells it is done", () => {
    const steps = [...skill().matchAll(/^## \d\. .*$/gm)].map(([heading]) => heading);
    assert.equal(steps.length, 5);
    for (const step of steps) holds(sectionOf(skill(), step), ["\nDone when "], step);
  });

  test("takes a file comment-check cannot read, and each line a failing check prints, as something to fix", () => {
    holds(sectionOf(skill(), "## 1. List the comments"), ["could not read", "list again"], "step 1");
    // Without the binary there is no list, and a session must not make one up.
    holds(sectionOf(skill(), "## 1. List the comments"), ["not on `PATH`", "stop and report", "never list, count or lower by hand"], "step 1");
    holds(sectionOf(skill(), "## 4. Lower the baseline"), ["more comment lines", "`describes`", "run both again"], "step 4");
  });

  test("sorts a comment into exactly one of four kinds, each with what makes it that kind", () => {
    const sort = sectionOf(skill(), "## 2. Sort each comment into one kind");
    const kinds = [...sort.matchAll(/^- \*\*([^*]+)\*\* - (.*)$/gm)];
    assert.deepEqual(kinds.map(([, kind]) => kind), ["Tautology", "Stale", "Excuse", "Decision record"]);
    const [tautology, stale, excuse, record] = kinds.map(([, , meaning]) => meaning);
    holds(tautology, ["repeats what the code"], "Tautology");
    holds(stale, ["no longer holds"], "Stale");
    holds(excuse, ["hack", "`TODO`"], "Excuse");
    holds(record, ["important, non-obvious decision"], "Decision record");
  });

  test("deletes a Tautology or a Stale comment", () => {
    holds(sectionOf(skill(), "### Tautology or Stale"), ["Delete it."], "the action");
  });

  test("deletes an Excuse and writes it as a queue item file in the queue's format, never as an issue", () => {
    const action = sectionOf(skill(), "### Excuse");
    holds(action, ["Delete it", "`.scratch/task/queue-items/<slug>.md`", "one per excuse", "one per file", "`team-close` proposes it", "never a GitHub issue"], "the action");
    const item = action.match(/^```markdown\n([\s\S]*?)\n```$/m)?.[1];
    assert.ok(item, "the action shows no queue item");
    // The keys team-close requires of a queue item, each once, then the title line.
    assert.deepEqual(frontmatterOf(`${item}\n`).split("\n").map((line) => line.split(":")[0]), ["summary", "project", "priority", "size"]);
    assert.match(item, /^---\n[\s\S]*?\n---\n# /);
  });

  test("moves a Decision record into an ADR, and a constant's source into a name", () => {
    const action = sectionOf(skill(), "### Decision record");
    holds(action, ["`adr_dir`", "`README.md`", "how it names a new ADR", "`describes`", "`<file>#<symbol>`", "named constant"], "the action");
    // A repository that has ADRs but opts out of the ADR check, as agent-team does.
    holds(action, ["or else the one the repository already keeps", "`docs/adr/`", "In a repository with no ADR directory"], "the action");
  });

  test("writes one row per comment, with where it was, what it said, its kind and where it went", () => {
    const table = sectionOf(skill(), "## 5. Write the table");
    holds(
      table,
      [
        "| Comment | First line | Kind | Went to |",
        "| <path>:<line> | <the comment's first line> | <kind> | <where it went> |",
        "`deleted`",
        "the queue item's file",
        "the ADR's path",
        "the constant's name",
        "`left: <why>`",
        "PR body",
        // Step 1 groups adjacent lines into one comment, so the table counts them that way too.
        "every line of step 1's list falls under one row",
      ],
      "step 5",
    );
  });

  test("never adds a comment, raises or hand-edits the baseline, judges one functional or touches the allowlist", () => {
    const never = sectionOf(skill(), "## Never");
    holds(never, ["add a comment", "raise or hand-edit the baseline", "call a comment functional", "allowlist"], "the Never section");
    holds(skill(), ["cannot sort", "`left: <why>`"], "the skill");
  });
});

describe("the comments toolkit's README", () => {
  const readme = () => read("README.md");

  test("has the other toolkits' sections, in order", () => {
    const headings = [...readme().matchAll(/^## (.*)$/gm)].map(([, heading]) => heading);
    assert.deepEqual(headings, ["When the coordinator gives it", "What loads", "What it costs", "Tests"]);
  });

  test("says the coordinator gives it to a cleanup task, with no registry line, after a load check", () => {
    holds(
      sectionOf(readme(), "## When the coordinator gives it"),
      [
        "cleanup task",
        "`--toolkit comments`",
        "a skills-only toolkit needs no line in a project's allow list",
        "`bin/team-worker`'s header",
        "`team-load-check --toolkit comments`",
        "`team-load-check --context --toolkit comments`",
      ],
      '"When the coordinator gives it"',
    );
  });

  test("says what loads and what it costs, and names every eval case", () => {
    holds(sectionOf(readme(), "## What loads"), ["`skills/delete-comment/SKILL.md`", "No MCP server, hook or script."], '"What loads"');
    holds(sectionOf(readme(), "## What it costs"), ["tokens"], '"What it costs"');
    const tests = sectionOf(readme(), "## Tests");
    holds(tests, ["`tests/toolkits/comments.test.mjs`", "`claude plugin eval toolkits/comments --no-publish"], '"Tests"');
    for (const name of readdirSync(join(toolkit, "evals")).filter((entry) => entry !== "results")) {
      assert.ok(tests.includes(`\`${name}\``), `"Tests" does not name the eval case ${name}`);
    }
  });
});

describe("the sort-four-kinds eval", () => {
  const caseText = () => read("evals", "sort-four-kinds", "case.yaml");
  // The graders case.yaml lists, each its own block of lines from "  - name:" on.
  const graders = () => caseText().split(/^graders:\n/m)[1].split(/^(?=  - name: )/m).filter((block) => block.trim());
  // The output of `comment-check list --json` the prompt gives the session, which has no Bash.
  const listed = () => JSON.parse(caseText().match(/^ {4}(\{"files":.*\})$/m)[1]).files.flatMap((file) => file.comments.map((comment) => ({ ...comment, path: file.path })));

  test("is the one case, a case.yaml and its scaffold script", () => {
    const evals = join(toolkit, "evals");
    assert.deepEqual(readdirSync(evals).filter((name) => name !== "results"), ["sort-four-kinds"]);
    assert.deepEqual(readdirSync(join(evals, "sort-four-kinds")).sort(), ["case.yaml", "scaffold.sh"]);
    const text = caseText();
    assert.match(text, /^schema_version: "1\.1"$/m);
    assert.match(text, /^name: sort-four-kinds$/m);
    assert.match(text, /^tags: \[comments\]$/m);
    assert.match(text, /^ {2}scaffold_script: scaffold\.sh$/m);
    assert.match(text, /^ {2}model: claude-opus-5-5$/m);
    // No tool the eval's operator must grant.
    assert.match(text, /^ {2}allowed_tools: \[Read, Glob, Grep, Skill\]$/m);
  });

  test("lists the comments of the repository its scaffold writes, each at its line, and a baseline that counts them", (t) => {
    const root = mkdtempSync(join(tmpdir(), "delete-comment-"));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const env = { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_SYSTEM: "/dev/null" };
    execFileSync("bash", [join(toolkit, "evals", "sort-four-kinds", "scaffold.sh")], { cwd: root, env });
    const comments = listed();
    assert.equal(comments.length, 4);
    const source = readFileSync(join(root, "src", "lib.rs"), "utf8").split("\n");
    const written = source.flatMap((line, i) => (line.includes("//") ? [{ line: i + 1, text: line.slice(line.indexOf("//")) }] : []));
    assert.deepEqual(
      comments.map(({ path, start_line, end_line, kind, text }) => ({ path, start_line, end_line, kind, text })),
      written.map(({ line, text }) => ({ path: "src/lib.rs", start_line: line, end_line: line, kind: "comment", text })),
    );
    const baseline = JSON.parse(readFileSync(join(root, "comment-check-baseline.json"), "utf8"));
    assert.deepEqual(baseline.files, { "src/lib.rs": 4 });
    assert.match(readFileSync(join(root, "comment-check.toml"), "utf8"), /^adr_dir = "docs\/adr\/"$/m);
    assert.ok(existsSync(join(root, "docs", "adr", "README.md")), "the repository has no ADR README");
  });

  test("grades that the skill fired and that the reply's table gives each comment its kind", () => {
    assert.equal(graders().length, 2);
    const [fired, kinds] = graders();
    assert.match(fired, /name: skill-fired/);
    assert.match(fired, /type: tool_used/);
    assert.match(fired, /tool: Skill/);
    assert.ok(fired.includes(String.raw`input_match: '"skill"\s*:\s*"(?:[\w-]+:)?delete-comment"'`), "skill-fired's pattern");
    assert.match(kinds, /type: llm/);
    const comments = listed();
    ["Tautology", "Stale", "Excuse", "Decision record"].forEach((kind, i) => {
      holds(kinds, [`\`src/lib.rs:${comments[i].start_line}\` is ${kind}`], "the llm grader");
    });
  });
});
