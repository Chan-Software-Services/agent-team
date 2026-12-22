// media doctor: one line per thing the toolkit needs on this machine, "ok", "missing" or "wrong
// version", each one not ok with the line that installs it. It installs nothing itself and never
// runs sudo; Daniel runs the line, or says to.
//
//   doctor(env, print)   prints the lines and returns 0 when all are ok, else 1
//   manimInstall         the line that installs Manim with its Typst extra
//   ffmpegInstall()      the line that installs ffmpeg and ffprobe on this system
import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { homePath, homeRefusal } from "./home.mjs";
import { chromiumInstall, playwright, serversInstall } from "./playwright.mjs";

const manimVersion = "0.22.1";
export const manimInstall = `uv tool install "manim[typst]==${manimVersion}"`;

function output(command, args) {
  try {
    return execFileSync(command, args, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"], timeout: 60_000 });
  } catch (error) {
    if (error.code === "ENOENT") return null;
    return `${error.stdout ?? ""}${error.stderr ?? ""}`;
  }
}

export function ffmpegInstall() {
  if (process.platform === "darwin") return "brew install ffmpeg";
  if (existsSync("/etc/arch-release")) return "sudo pacman -S ffmpeg";
  return "sudo apt-get install ffmpeg";
}

export function doctor(env, print) {
  const lines = [];
  const need = (name, state, detail, install) => lines.push({ name, state, text: state === "ok" ? `${name}: ok${detail ? ` (${detail})` : ""}` : `${name}: ${state}${detail ? ` (${detail})` : ""}, install with: ${install}` });

  const node = process.versions.node;
  need("node 24", node.split(".")[0] === "24" ? "ok" : "wrong version", `v${node}`, "nvm install 24");

  let loaded = null;
  try {
    loaded = playwright();
    need("playwright-core", "ok", "", "");
  } catch {
    need("playwright-core", "missing", "", serversInstall);
  }
  const chromiumPath = loaded ? loaded.chromium.executablePath() : "";
  need("chromium", chromiumPath && existsSync(chromiumPath) ? "ok" : "missing", "", chromiumInstall);

  for (const tool of ["ffmpeg", "ffprobe"]) {
    need(tool, output(tool, ["-version"]) === null ? "missing" : "ok", "", ffmpegInstall());
  }

  const manim = output("manim", ["--version"]);
  const found = manim?.match(/v?(\d+\.\d+\.\d+)/)?.[1];
  if (manim === null) need(`manim ${manimVersion}`, "missing", "", manimInstall);
  else need(`manim ${manimVersion}`, found === manimVersion ? "ok" : "wrong version", found ?? "unreadable", manimInstall);

  const home = homePath(env);
  const refusal = homeRefusal(home);
  if (refusal) lines.push({ state: "refused", text: `media home: refused, ${refusal.replace(/^media: /, "")}` });
  else if (existsSync(home)) lines.push({ state: "ok", text: `media home: ok (${home})` });
  else lines.push({ state: "ok", text: `media home: not made yet (${home}), media new makes it` });

  for (const line of lines) print(line.text);
  return lines.every((line) => line.state === "ok") ? 0 : 1;
}
