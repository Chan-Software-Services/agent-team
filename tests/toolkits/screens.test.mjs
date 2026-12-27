// The screens toolkit as team-worker --toolkit screens loads it: its plugin layout, its manifest and
// the skills-only property of its files, the screen-judge agent's front matter, inputs and answer
// block, the judge-screens skill's seven steps with their commands, and its README's sections.
// The answer block's five lines are written here as the reply check of a project's scripted walk
// reads them (Conventioner's `npm run tiles -- check`), which this repository cannot run.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "screens");
const read = (...parts) => readFileSync(join(toolkit, ...parts), "utf8");
const agent = () => read("agents", "screen-judge.md");
const frontmatterOf = (text) => text.match(/^---\n([\s\S]*?)\n---\n/)?.[1] ?? "";
const bodyOf = (text) => text.slice(`---\n${frontmatterOf(text)}\n---\n`.length);
const fieldOf = (frontmatter, name) => frontmatter.match(new RegExp(`^${name}: (.*)$`, "m"))?.[1];
const holds = (text, parts, where) => {
  for (const part of parts) assert.ok(text.includes(part), `${where} does not say "${part}"`);
};

// The block a judge writes for each finding.
const BLOCK = [
  "### <picture's id>",
  "- What: <what is wrong, in one sentence a person who does not read code follows>",
  "- Where: <the part of the picture>, box <x>,<y>,<width>,<height> in the picture's own pixels",
  "- Rule: <the rubric's sentence it breaks, or `looks wrong` when none does>",
  "- Severity: breaks (unreadable, hidden or unusable) | rough (plainly off) | small (a few pixels, one word)",
  "- Sure: high | medium | low",
].join("\n");

describe("the screens toolkit", () => {
  test("is a plugin named screens with one agent, one skill and its README, and nothing else", () => {
    const manifest = JSON.parse(read(".claude-plugin", "plugin.json"));
    assert.equal(manifest.name, "screens");
    assert.equal(manifest.version, "0.1.0");
    assert.equal(manifest.author?.name, "Daniel Chan");
    holds(manifest.description, ["the judge-screens skill", "screen-judge"], "the manifest's description");
    assert.ok(manifest.description.endsWith("No MCP server, hook or script."), "the manifest's description's last sentence");
    assert.deepEqual(readdirSync(toolkit).sort(), [".claude-plugin", "README.md", "agents", "skills"]);
    assert.deepEqual(readdirSync(join(toolkit, "agents")), ["screen-judge.md"]);
    assert.deepEqual(readdirSync(join(toolkit, "skills")), ["judge-screens"]);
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
    const prose = readdirSync(join(toolkit, "agents")).map((file) => {
      assert.match(file, /^[a-z0-9-]+\.md$/, `agents/${file}: ${why}`);
      return ["agents", file];
    });
    for (const dir of readdirSync(join(toolkit, "skills"))) {
      assert.match(dir, /^[a-z0-9-]+$/, `skills/${dir}: ${why}`);
      assert.deepEqual(readdirSync(join(toolkit, "skills", dir)), ["SKILL.md"], `skills/${dir}: ${why}`);
      prose.push(["skills", dir, "SKILL.md"]);
    }
    for (const parts of prose) {
      const file = parts.join("/");
      const text = read(...parts);
      assert.ok(text.startsWith("---\n"), `${file} does not open with a frontmatter: ${why}`);
      assert.match(frontmatterOf(text), /^[\x20-\x7E\n]+$/, `${file}'s frontmatter holds a byte that is no printable ASCII: ${why}`);
      for (const line of frontmatterOf(text).split("\n").filter((line) => !/^(\s|#|$)/.test(line))) {
        assert.match(line, /^(name|description|tools|model|omitClaudeMd|argument-hint):(\s|$)/, `${file}, "${line.slice(0, 40)}": ${why}`);
      }
    }
  });

  // Claude Code runs a command a skill's text writes with an exclamation mark.
  test("holds no exclamation mark and no em dash in any file", () => {
    const files = readdirSync(toolkit, { recursive: true, withFileTypes: true }).filter((entry) => entry.isFile());
    assert.ok(files.length >= 4, `the toolkit has ${files.length} files`);
    for (const entry of files) {
      const text = readFileSync(join(entry.parentPath, entry.name), "utf8");
      assert.doesNotMatch(text, /[!\u2014]/, entry.name);
    }
  });
});

describe("the screen-judge agent", () => {
  test("has Read alone, runs on opus, gets no CLAUDE.md and says who dispatches it", () => {
    const frontmatter = frontmatterOf(agent());
    assert.equal(fieldOf(frontmatter, "name"), "screen-judge");
    assert.equal(fieldOf(frontmatter, "tools"), "[Read]");
    assert.equal(fieldOf(frontmatter, "model"), "opus");
    assert.equal(fieldOf(frontmatter, "omitClaudeMd"), "true");
    holds(fieldOf(frontmatter, "description") ?? "", ["judge-screens"], "the description");
  });

  test("takes three lines as its inputs and reads no other file", () => {
    const body = bodyOf(agent());
    holds(body, ["`Rubric: <path>`", "`Pictures: <folder>`", "`Batch: <ids>`", "Read no other file"], "the agent");
  });

  // A judge told what to look for finds it whether or not it is there.
  test("names no project, no state of one and no known fault", () => {
    assert.doesNotMatch(agent(), /conventioner|agent-team|DESIGN\.md|AGENTS\.md|\bmarkets?\b|vendor|organi[sz]er|consent|discord/i);
  });

  test("takes a name cut with an ellipsis as the design, and a repeated fault as one block", () => {
    const body = bodyOf(agent());
    holds(body, ["ellipsis", "one line is the design", "one block", "the clearest picture", "other ids in `What`"], "the agent");
  });

  test("answers in the block the walk's check reads, and ends on the pictures it judged", () => {
    const body = bodyOf(agent());
    assert.ok(body.includes(`\n\`\`\`\n${BLOCK}\n\`\`\`\n`), "the agent does not show the block's five lines as check reads them");
    holds(body, ["End with one line naming every picture you read: `Judged: <id>, <id>, ...`."], "the agent");
  });
});

// The skill's steps, the spec's seven, in the order a pass takes them.
const STEPS = ["Start", "Rubric", "Judge", "Second look", "Merge", "Order", "Report"];
const skill = () => read("skills", "judge-screens", "SKILL.md");
const stepOf = (name) => {
  const heading = `\n## ${STEPS.indexOf(name) + 1}. ${name}\n`;
  const after = skill().split(heading)[1];
  assert.ok(after !== undefined, `the skill has no step "${heading.trim()}"`);
  return after.split(/\n## /)[0];
};
const inOrder = (text, parts, where) => {
  let from = 0;
  for (const part of parts) {
    const at = text.indexOf(part, from);
    assert.ok(at >= 0, `${where} does not say "${part}" at this point in its order`);
    from = at + part.length;
  }
};

describe("the judge-screens skill", () => {
  test("is named judge-screens, with a description a skill list shows whole", () => {
    const frontmatter = frontmatterOf(skill());
    assert.equal(fieldOf(frontmatter, "name"), "judge-screens");
    const description = fieldOf(frontmatter, "description") ?? "";
    assert.ok(description.length > 0 && description.length < 250, `the description has ${description.length} characters`);
    assert.ok(!description.includes(": "), "a colon and a space in an unquoted YAML value break the frontmatter");
  });

  test("has the seven steps in their order, and no other numbered one", () => {
    assert.deepEqual(skill().match(/^## \d+\. .*$/gm), STEPS.map((name, at) => `## ${at + 1}. ${name}`));
  });

  test("takes the stack down on every way out, and stops it while the judges read", () => {
    const intro = skill().split("\n## 1. ")[0];
    holds(intro, ["Every way out of this skill ends with `~/agent-team/bin/team-stack down`", "a failed step"], "the skill's opening");
    inOrder(stepOf("Start"), ["capture --out <task>/tiles", "~/agent-team/bin/team-stack stop"], "Start");
    holds(stepOf("Second look"), ["~/agent-team/bin/team-stack down"], "Second look");
  });

  test("starts and seeds the stack before the walk, and walks a cut-off walk again", () => {
    const start = stepOf("Start");
    inOrder(start, ["~/agent-team/bin/team-stack up", "~/agent-team/bin/team-stack seed", 'eval "$(~/agent-team/bin/team-stack env)"', "capture --out <task>/tiles"], "Start");
    holds(start, ["`manifest.json`", "delete it and walk again", "report `blocked`"], "Start");
  });

  // The pass's planner is relaunched when it dies half way.
  test("starts again at the first step whose file is missing", () => {
    const intro = skill().split("\n## 1. ")[0];
    inOrder(intro, ["first step whose file is missing", "tiles/manifest.json", "rubric.md", "tiles/findings.json", "report.md"], "the skill's opening");
  });

  test("writes the rubric from the design document's prose, all after its front matter", () => {
    holds(stepOf("Rubric"), ["DESIGN.md", "<task>/rubric.md", "front matter"], "Rubric");
  });

  // A judge is led by what it is told, so its prompt is the three lines and nothing else.
  test("gives each batch to a new judge in three lines, and checks the replies", () => {
    const judge = stepOf("Judge");
    inOrder(judge, ["batches --out <task>/tiles", "screens:screen-judge", "<task>/tiles/replies/<n>.md", "check --out <task>/tiles"], "Judge");
    // With every state missed, step 1 goes on and there is no picture to put into a batch.
    inOrder(judge, ["batches --out <task>/tiles", "When it exits 1", "report `blocked` with its sentence", "screens:screen-judge"], "Judge");
    assert.ok(judge.includes("\n```\nRubric: <task>/rubric.md\nPictures: <task>/tiles\nBatch: <ids>\n```\n"), "Judge does not show the prompt's three lines alone");
    holds(judge, ["nothing else", "unchanged", "two at once", "~/agent-team/bin/team-capacity jobs", "new judge once"], "Judge");
  });

  // The check of a project's walk accepts a reply whose last line leaves a picture out, and reports
  // that picture as not judged. The new judge's reply takes the first one's file.
  test("sends a batch with a picture not judged to a new judge too, and keeps the first findings", () => {
    const judge = stepOf("Judge");
    inOrder(judge, ["check --out <task>/tiles", "`not judged`", "<task>/tiles/findings-first.json", "new judge once"], "Judge");
    holds(judge, ["exits 3"], "Judge");
    holds(stepOf("Second look"), ["findings.json", "findings-first.json"], "Second look");
  });

  test("drops a finding for the five reasons and no other", () => {
    const look = stepOf("Second look");
    const reasons = look.split(/drop it when one of these holds.*\n\n/i)[1]?.split("\n\n")[0].split("\n").filter((line) => line.startsWith("- "));
    assert.equal(reasons?.length, 5, "Second look does not list five reasons to drop a finding");
    holds(reasons[0], ["not there"], "the first reason");
    holds(reasons[1], ["design document", "docs/design-system.md"], "the second reason");
    holds(reasons[2], ["test data"], "the third reason");
    holds(reasons[3], ["visual-triage.md", "`fine`", "`waiting`"], "the fourth reason");
    holds(reasons[4], ["~/agent-team/bin/team queue list", "open task"], "the fifth reason");
  });

  test("takes a finding too small to settle again at twice the size", () => {
    const look = stepOf("Second look");
    inOrder(look, ["capture --out <task>/retakes --only", "--scale 2", "mark --out <task>/retakes", '"not sure"'], "Second look");
    // A desktop picture grows by 8/3 at that scale, and `mark` takes whole pixels only.
    inOrder(look, ["Multiply the box", "round each of the four numbers down", "mark --out <task>/retakes"], "Second look");
  });

  test("merges one cause into one finding and orders them breaks, rough, small", () => {
    holds(stepOf("Merge"), ["one finding", "clearest picture", "across the batches"], "Merge");
    inOrder(stepOf("Order"), ["`breaks`", "`rough`", "`small`"], "Order");
  });

  test("reports what was not looked at before the findings, the files no state drew among it", () => {
    const report = stepOf("Report");
    inOrder(
      report,
      ["<task>/report.md", "commit", "not looked at", "`missed`", "`unreachedRoutes`", "`undrawnFiles`", "1440", "`below`", "numbered findings", "dropped", "tokens"],
      "Report",
    );
    holds(report, ["no state drew", "mark --out <task>/tiles", "<task>/findings/<n>.png", "recommends nothing"], "Report");
  });

  // A reader of the report takes a picture again after the pass has taken its stack down.
  test("gives each finding its doubt, and a command that takes its picture again with the stack down", () => {
    const findings = stepOf("Report").split(/\n\d+\. /).find((item) => item.startsWith("The numbered findings"));
    assert.ok(findings, "Report does not list the numbered findings");
    inOrder(
      findings,
      ['"not sure"', "~/agent-team/bin/team-stack up", 'eval "$(~/agent-team/bin/team-stack env)"', "capture --out <new folder> --only '^<state>$'", "~/agent-team/bin/team-stack down"],
      "Report's findings",
    );
    holds(findings, ["escaped"], "Report's findings");
  });

  // A state's name stands between single quotes in the command, and names hold apostrophes.
  test("writes a state's name so that a shell and the walk both read it", () => {
    const states = ["the manage-market dialog's history, an entry open", "the vendor's drawer"];
    const commands = [...skill().matchAll(/`<walk> (capture [^`]*--only '[^`]*)`/g)].map(([, command]) => command);
    assert.equal(commands.length, 2, "the skill writes a retake command in Second look and in Report");
    for (const where of ["Second look", "Report"]) holds(stepOf(where), ["write `.` for each apostrophe"], where);
    for (const command of commands) {
      const names = states.map((state) => state.replaceAll("'", "."));
      let at = 0;
      const line = command
        .replaceAll("<task>", "/task")
        .replaceAll("<new folder>", "/new")
        .replaceAll("<state>", () => names[at++]);
      const args = execFileSync("bash", ["-c", `printf '%s\\0' ${line}`], { encoding: "utf8" }).split("\0").slice(0, -1);
      assert.equal(args.filter((arg) => arg === "--only").length, 1, command);
      const only = new RegExp(args[args.indexOf("--only") + 1]);
      for (const state of states.slice(0, at)) assert.match(state, only, command);
    }
  });

  // The check of a project's walk refuses a reply in any other block, and the report reads its fields.
  test("describes the judge's block by the fields the agent writes", () => {
    const fields = BLOCK.match(/^- (\w+):/gm).map((line) => line.slice(2, -1));
    assert.deepEqual(fields, ["What", "Where", "Rule", "Severity", "Sure"]);
    holds(stepOf("Judge"), fields.map((field) => `\`${field}\``), "Judge");
  });
});

describe("the screens toolkit's README", () => {
  const readme = () => read("README.md");
  const sectionOf = (heading) => {
    const after = readme().split(`\n## ${heading}\n`)[1];
    assert.ok(after !== undefined, `there is no "${heading}" section`);
    return after.split(/\n## /)[0];
  };

  test("has the other toolkits' sections, in order", () => {
    const headings = [...readme().matchAll(/^## (.*)$/gm)].map(([, heading]) => heading);
    assert.deepEqual(headings, ["When the coordinator gives it", "What loads", "What it costs", "Tests"]);
  });

  test("says the coordinator gives it to a pass's planner, with no registry line, after a load check", () => {
    holds(
      sectionOf("When the coordinator gives it"),
      [
        "visual pass",
        "`--toolkit screens`",
        "a skills-only toolkit needs no line in a project's allow list",
        "`bin/team-worker`'s header",
        "`team-load-check --toolkit screens`",
        "`team-load-check --context --toolkit screens`",
      ],
      '"When the coordinator gives it"',
    );
  });

  test("says what loads, what it costs, how it is tested and where the blind run's result goes", () => {
    holds(sectionOf("What loads"), ["`skills/judge-screens/SKILL.md`", "`agents/screen-judge.md`", "No MCP server, hook or script."], '"What loads"');
    holds(sectionOf("What it costs"), ["tokens"], '"What it costs"');
    holds(sectionOf("Tests"), ["`tests/toolkits/screens.test.mjs`", "`claude plugin validate --strict toolkits/screens`", "\n### The blind run\n"], '"Tests"');
  });
});
