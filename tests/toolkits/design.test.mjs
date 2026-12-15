// The design toolkit as team-worker --toolkit design loads it: its plugin layout and manifest, its one
// skill, Anthropic's frontend-design, vendored byte for byte at a pinned upstream commit with its
// licence, and the README that names the pin. The bytes are held by their git blob hashes, the way
// upstream names them, so a changed byte fails here.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { repoRoot } from "./helpers/mcp.mjs";

const toolkit = join(repoRoot, "toolkits", "design");
const skillDir = join(toolkit, "skills", "frontend-design");

const pinnedCommit = "41bbe19d1a1a7eaab5e7bb9050a417e5c6cffc8f";
const pinnedBlobs = {
  "SKILL.md": "a5333457c414d20d625f307df945842c0952ecc3",
  "LICENSE.txt": "f433b1a53f5b830a205fd2df78e2b34974656c7b",
};

// A file's git blob hash: sha1 of "blob <size>\0" and its bytes.
const blobHash = (bytes) => createHash("sha1").update(`blob ${bytes.length}\0`).update(bytes).digest("hex");

describe("the design toolkit", () => {
  test("is a plugin named design with one skill and its README, and nothing else", () => {
    const manifest = JSON.parse(readFileSync(join(toolkit, ".claude-plugin", "plugin.json"), "utf8"));
    assert.equal(manifest.name, "design");
    assert.equal(manifest.version, "0.1.0");
    assert.equal(manifest.author?.name, "Daniel Chan");
    assert.ok(manifest.description.endsWith("No MCP server, hook or script."), "the manifest's description's last sentence");
    assert.deepEqual(readdirSync(toolkit).sort(), [".claude-plugin", "README.md", "skills"]);
    assert.deepEqual(readdirSync(join(toolkit, ".claude-plugin")), ["plugin.json"]);
    assert.deepEqual(readdirSync(join(toolkit, "skills")), ["frontend-design"]);
    assert.deepEqual(readdirSync(skillDir).sort(), ["LICENSE.txt", "SKILL.md"]);
  });

  test("holds the only skill named frontend-design in any toolkit or the coordinator's plugin", () => {
    const named = [];
    for (const root of [join(repoRoot, "toolkits"), join(repoRoot, "plugins")]) {
      for (const plugin of readdirSync(root)) {
        const skills = join(root, plugin, "skills");
        if (!existsSync(skills)) continue;
        for (const dir of readdirSync(skills)) {
          const file = join(skills, dir, "SKILL.md");
          if (!existsSync(file)) continue;
          if (dir === "frontend-design" || /^name: frontend-design$/m.test(readFileSync(file, "utf8"))) named.push(`${plugin}/${dir}`);
        }
      }
    }
    assert.deepEqual(named, ["design/frontend-design"]);
  });

  test("keeps the skill and its licence as upstream ships them at the pinned commit", () => {
    for (const [file, blob] of Object.entries(pinnedBlobs)) {
      assert.equal(blobHash(readFileSync(join(skillDir, file))), blob, `${file} is not upstream's bytes at ${pinnedCommit}`);
    }
    assert.match(readFileSync(join(skillDir, "SKILL.md"), "utf8"), /^---\nname: frontend-design\n/);
  });

  test("has a README that names the pinned commit and both blob hashes", () => {
    const readme = readFileSync(join(toolkit, "README.md"), "utf8");
    for (const part of [pinnedCommit, ...Object.values(pinnedBlobs), "anthropics/skills", "Apache License 2.0"]) {
      assert.ok(readme.includes(part), `the README does not say "${part}"`);
    }
  });
});
