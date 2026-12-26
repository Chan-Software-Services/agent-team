// The video's self-check, after DominikPeters/manim-skill, commit 13436f9b,
// "Copyright (c) 2025 Dominik Peters", MIT: its frames and contact sheet procedure, here with
// ffmpeg alone (NOTICE.md).
//
//   selfCheck(piece)   { problems, shots: [{ label, path }] }: renders the draft, then writes into
//                      work/check/ each scene's contact sheets, 16 frames at 2 a second in 4x4
//                      cells 320 wide, and its last frame at full size. A missing tool throws
//                      instead, so media check writes nothing; a scene class scenes.py lacks or a
//                      scene that fails to render is a problem.
import { existsSync, mkdirSync, readdirSync, rmSync } from "node:fs";
import { join } from "node:path";
import { paths } from "../../piece.mjs";
import { needTools, render, runTool, SceneFailure, sceneList } from "./render.mjs";

const perSecond = 2;
const perSheet = 16;
const seconds = (value) => String(Number(value.toFixed(1)));

export async function selfCheck(piece) {
  needTools(["manim", "ffmpeg", "ffprobe"]);
  const check = join(paths.work(piece), "check");
  rmSync(check, { recursive: true, force: true });
  mkdirSync(check, { recursive: true });
  const { problems } = sceneList(piece);
  if (problems.length > 0) return { problems, shots: [] };
  let rendered;
  try {
    rendered = await render(piece, { quality: "draft" });
  } catch (error) {
    if (!(error instanceof SceneFailure)) throw error;
    return { problems: [`scene ${error.scene} failed to render; Manim's whole log is ${error.log}, whose last line is "${error.tail.at(-1) ?? ""}"`], shots: [] };
  }

  const shots = [];
  for (const [i, scene] of rendered.scenes.entries()) {
    const stem = `${String(i + 1).padStart(2, "0")}-${scene.name}`;
    const clip = rendered.clips[i];
    await runTool("ffmpeg", ["-v", "error", "-i", clip, "-vf", `fps=${perSecond},scale=320:-1,tile=4x4`, join(check, `${stem}-sheet-%02d.png`)], `making scene ${scene.name}'s contact sheets`);
    const sheets = readdirSync(check)
      .filter((file) => file.startsWith(`${stem}-sheet-`))
      .sort();
    const length = scene.end - scene.start;
    const span = perSheet / perSecond;
    sheets.forEach((file, k) => {
      const range = `the scene's ${seconds(k * span)} s to ${seconds(Math.min((k + 1) * span, length))} s`;
      shots.push({ label: `${scene.name}, contact sheet ${k + 1} of ${sheets.length}, ${range} at ${perSecond} frames a second`, path: join(check, file) });
    });
    const last = join(check, `${stem}-last.png`);
    await runTool("ffmpeg", ["-v", "error", "-y", "-sseof", "-1", "-i", clip, "-update", "1", last], `taking scene ${scene.name}'s last frame`);
    if (sheets.length === 0 || !existsSync(last)) return { problems: [`ffmpeg made no contact sheet or last frame of scene ${scene.name} from ${clip}`], shots };
    shots.push({ label: `${scene.name}, last frame`, path: last });
  }
  return { problems: [], shots };
}
