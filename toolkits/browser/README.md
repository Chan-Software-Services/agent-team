# browser

The `chrome-devtools-axi` banner for a worker whose task drives a browser, and the `ui-check` skill, which decides whether a UI change needs a look, then captures the states it touches, at the sizes the design document ships them, with their interaction cells and keyboard stops, and their siblings, and judges them against the project's design document.
`chrome-devtools-axi` is already on the machine (`bin/lib/tools.lock`), with the pinned `chrome-devtools-mcp` in `servers/` behind it (`CHROME_DEVTOOLS_AXI_MCP_PATH` in the worker settings); the banner is what tells a session it is there and how to start.

## Each worker's own session

Every worker's `chrome-devtools-axi` commands run in an axi session named for its own session name, such as `T71-builder`, or `T71-builder-03` for ticket 03's builder (`CHROME_DEVTOOLS_AXI_SESSION` in the worker settings, `@SESSION@`, which `team-worker` fills in), with no prefix on each command.
Each session has a bridge and a Chrome of its own, so two UI workers on one machine, two ticket builders of one task among them, never share a browser.
The bridge outlives the commands that start it: `chrome-devtools-axi stop` ends the session's bridge and its Chrome, which a worker runs once it is done with the browser.
The coordinator's settings name no session, so its own commands run in axi's default one.
On a Mac whose confinement switch is on, a topic's, planner's or reviewer's Chrome runs with `--no-sandbox`, since a process inside the session's Seatbelt profile cannot enter a sandbox of its own: a page that breaks out of it is held as any of the session's commands is, by that profile's write set, with no app opened and no Apple Event, and nothing holds its reads or its network.
A builder's confined Chrome would not start there, in its remove-only profile.

## The assistant's own session

The assistant's `chrome-devtools-axi` commands run in an axi session of its own, `assistant` (`CHROME_DEVTOOLS_AXI_SESSION` in `assistant.settings.json`), or `T0-assistant` in the load check's assistant, so a probe never touches the live one's browser.
That session has a bridge and a Chrome of its own, on axi's default isolated profile, fresh at each bridge start, so it carries no sign-in of Daniel's.
Where `chrome-devtools-axi` finds no browser by itself, on Linux without Google Chrome at `/opt/google/chrome/chrome`, those settings name the machine's in `CHROME_DEVTOOLS_AXI_EXECUTABLE_PATH`, as a worker's do (`axi_browser` in `bin/lib/chrome.sh`).
Its settings print the banner themselves, by `bin/hooks/axi-banner chrome-devtools-axi` after its start digest, and it does not load this toolkit: the one skill here, `ui-check`, judges a diff in a task's worktree, which the assistant has none of.
Its settings deny the Agent Chrome's port and `CHROME_DEVTOOLS_AXI_BROWSER_URL`, as the workers' do.
Its command guard (`bin/hooks/command-guard`) passes a `chrome-devtools-axi` call only in the plain forms the `assistant-browser` row lists (`bin/lib/command_rules.py`'s header), and refuses every other one it sees, its message naming those forms: `open` and `newpage` take one `http://` or `https://` address, and `run`, `upload`, `setup` and `update` are in no form.
A subcommand that writes a file, `screenshot` for one, takes it only as a name straight under `~/.local/state/agent-team/assistant-files/`, where the assistant keeps what it attaches.
A call naming an axi variable passes only as `CHROME_DEVTOOLS_AXI_HEADED=1` right before the command, which gives a visible window, or as `printenv` and the one name.
What the guard does not see is in that header's "Not seen" list.

## When the coordinator gives it

To the builder and the reviewer of a task that changes a UI, who open the page to check the change, as Daniel's rule on pixel perfection asks: `team-worker T<n> builder <worktree> --toolkit browser -- ...`, and the same for the reviewer.
A project whose tasks mostly change a UI lists it in its `toolkits` in `projects.toml` (Conventioner does), so a worker that asks with `NEED toolkit browser` is relaunched with it at once.
A planner, a task with no UI, and ops never get it.
`roles/builder.md` and `roles/reviewer.md` here give the `ui-check` duty, which `team-worker` appends to the system prompt of a builder or reviewer that loads the toolkit, so a session without it never reads the line: a ticket builder spot-checks its ticket's states, the builder who delivers runs it on the whole change and puts a "UI check" section in the PR body, a fix round rechecks what the fix touched and its siblings, and the reviewer runs it on the head under review and writes each finding into `review.md` with its tile.
A delivering builder's brief for such a session (`team-brief`'s `captures`, from `--toolkit browser` or the task's latest builder launch) also asks for before and after captures of the changed screens in that section, kept in the worktree's `.scratch/shots/` and attached with `gh pr create` or `gh pr edit --attach`, so Daniel can judge the change from a phone, and a rereview's asks the reviewer to read them against the head.

## How a UI is built

This toolkit checks a UI and teaches nothing about building one: `sops/frontend-patterns.md` holds the rules that hold beyond one project for a dev-only component library, a combobox, a large list, a dialog, a realistic fixture and bundle growth.
A planner never gets this toolkit, so the planner and builder roles name that document for a UI task.

## What loads

- The hook `hooks/hooks.json`: at session start, `bin/hooks/axi-banner chrome-devtools-axi`, reached from the toolkit as `${CLAUDE_PLUGIN_ROOT}/../../bin/hooks/axi-banner`, since `--plugin-dir` loads the toolkit in place in the code checkout.
  It prints the banner once: nothing while the user settings still print it in every session, and the banner once Daniel's guard makes those print it only outside the team (`bin/hooks/axi-banner`'s header).
- The skill `skills/ui-check/SKILL.md`: its description in the session's starting context, its body only when the session invokes it.
  It first decides from the diff whether the change needs a look: none (no file that renders changed), a spot check (a change inside one component's box: one tile per touched state at the first size, the changed controls' interaction cells and no siblings), or walk and judge (the touched states and their direct siblings, found by searching the source for the changed names).
  A walk's cells are each touched state at each size, each changed control's hover, focus and disabled frame tiles (a frame tile is of the control's nearest container, so an outside focus ring is not cut off; active is read from the source, since no command holds a press), the loading, empty and error states (error and loading through `emulate --network`), and one keyboard pass per state; the skill's text gives the sizes, which it takes from the design document, and the cap's order of cuts.
  The keyboard pass is `skills/ui-check/keyboard-pass.js`, which `chrome-devtools-axi run` feeds with real Tab presses: up to 100 stops, each printed in order with its role, name, size, place and what focus changes (`look: none` for no visible focus), an open modal as its scope and Escape at the end; it flags a stop that is hidden, outside the modal or a repeat, and ends `closed`, `open`, `lost` or `error:`.
  The record names each cell the cap leaves out as `not judged: over the cap`.
  It captures each state with the project's scripted walk when the project's `CLAUDE.md` or `AGENTS.md` names one, and otherwise with `chrome-devtools-axi` in the session's own axi session, using commands that print a line rather than an accessibility snapshot: viewport tiles at the design width, a sibling's at 0.75 scale and a phone's at scale 1, never a full-page capture, within a cap of 16,000 image tokens per run, the cells left out named as not judged.
  It judges every tile against a rubric drawn from the project's design document, and writes `findings.md` beside its tiles in `.scratch/task/ui-check/<role>-<short head>/`, with a row for each cell, the engines line (Chromium judged, and each of Firefox and WebKit counted judged, not reached and not judged; or `Firefox and WebKit not judged (<why>)` for a spot check), the run's start and end times and its image tokens; a task's archive keeps `findings.md` and leaves out the tiles and the Lighthouse reports (`archive_left_out` in `bin/lib/team.sh`).
  Before any image it runs the cheaper text checks: the phone probe (horizontal overflow and small targets as numbers), `console`, and Lighthouse's accessibility audit in snapshot mode with only the failing audits read through `jq`; a throttled trace with its LCP breakdown runs only when the change can affect page load, and `stop` ends the session's browser.
  It also judges against two rule lists it inlines from `skills/ui-check/rules/`: Vercel's Web Interface Guidelines and Impeccable's anti-pattern list, each vendored byte for byte at a pinned commit with its licence (`rules/README.md` has the pins, the SHA-256 of each file and how to bump them).
  It also looks for the front-end AI smells: Title Case where the design document says sentence case (the design document overrides Vercel's Title Case rule), "..." for an ellipsis, "successfully!" copy, eyebrow labels, side stripes, sparkle icons and decorative blur, and the function-and-states tells (placebo controls, a happy path only, links to nowhere, invented data).
  The walk checks each rule against the files the change touched and the page's states, and writes each finding as `file:line` or the page state plus the rule it breaks; the skill reads the lists from its own directory and fetches nothing at run time.
  Its Lighthouse filtering and LCP-breakdown steps are adapted from chrome-devtools-mcp 1.12.0's `a11y-debugging` and `debug-optimize-lcp` skills (Apache-2.0), and the phases of its matrix from OneRedOak's design-review agent.
- The command `skills/ui-check/engine-tile.mjs`, which the skill runs with `node` for a Firefox or WebKit tile of a state beside Chromium's, since `chrome-devtools-axi` drives only Chrome.
  It opens the state in a fresh headless Firefox or WebKit at a viewport given in `chrome-devtools-axi emulate`'s own form, runs the steps on its command line (`--goto` a localhost URL, `--click`, `--type`, `--press`, `--wait` for a text, the last step a `--wait`), and writes one viewport tile, or prints one `engine-tile: ` line saying why it could not: a build not on the machine, a step that failed, or, for WebKit on an http dev stack, the `Secure` sign-in cookie the browser refused to keep.
  It runs on the `playwright-core` that `servers/` pins and the Firefox and WebKit builds the frontend toolkit's `proto install` put on the machine, importing that toolkit's driver, localhost guard and WebKit library check and changing none of them; it never installs a browser.
  Run `servers/install` in the checkout that holds it first; `--help` prints its usage.
- No MCP server (no `.mcp.json`).

## Screenshots outside the task directory

`ui-check`'s tiles live in the task directory, and go with it.
A worker that keeps screenshots of its own in the worktree's `.scratch/shots/`, outside the task directory, leaves them to `team-close`, which removes that folder from each worktree it returns and leaves a kept worktree's.
`team-doctor`'s `captures` line warns about a non-empty one in a slot no open task holds, with the `rm -rf` that removes it.

## What a run costs

Estimates from the skill's budget table and the trial's output sizes; each run records its own image tokens in its `findings.md`.

| Change | Tiles | Image tokens | Run total |
| - | - | - | - |
| No file that renders | 0 | 0 | 0 (the skill is not invoked; the session writes one line) |
| Spot check, one desktop state, with a changed control's hover and focus frame tiles | 3 | 3.1k | about 14.5k |
| Typical walk: 2 touched states at the desktop and phone sizes, 2 siblings on desktop, 4 frame tiles, 2 keyboard passes and a Firefox and a WebKit tile of each state at the phone size | 14 | 11.8k | about 27k |
| At the cap | up to the cap | 16k | about 31k |

The run total adds the skill's body (about 4.1k tokens), the two rule lists it reads (Vercel's rules section, about 1.8k, and Impeccable's listing of 63 ids and names, about 0.8k), the design document's sections the rubric reads (about 2k), axi's one-line outputs and the one sign-in snapshot (about 2k), Lighthouse's failing audits (about 0.5k per touched state), a keyboard pass's printed stops (about 0.8k for 20) and about 150 written tokens per verdict.
A typical UI change runs it twice, for the builder who delivers and for the reviewer, so about 54k tokens; a ticket builder's spot check and a rereview's partial run add about 15k each.

An engine tile costs a tile at its viewport (434 tokens at 390x844, 1,508 at 1920x1080 and 0.75 scale), so each touched state adds 868 image tokens (Firefox's and WebKit's tile at the phone size) on a screen that ships at a phone size and 1,508 (Firefox's tile at the design width) on one that ships at none, and the typical walk's two touched public-page states go from 10.1k to about 11.8k image tokens, nothing cut, and about 27k in all with the four engine calls' lines and rows.
Each engine call is a fresh headless browser, 0.2 to 1.2 s to launch in the planning probe, and a failing one waits out its step's limit (10 s for a click, 15 s for a wait), its steps stopped at 90 s and its browser given 15 s at most to close.

Measured on 2026-12-16 on Conventioner's seeded Vendors page (50 of 184 rows, the walk market) with the skill as this branch holds it, each run in a fresh `general-purpose` subagent given only the run's instructions:

| Run | Wall time | Total tokens | Tool uses | Image tokens | Tiles | Keyboard stops | Findings |
| - | - | - | - | - | - | - | - |
| Spot check: the vendor row's colour, hover and focus (one 1920x1080 tile, two frame tiles) | 1 min 33 s | 56,441 | 25 | 2,991 | 3 | none (focus order untouched) | 2, both low |
| Full matrix, the cap lifted: list, drawer, dialog, empty, loading and error at 1920x1080, 1440x900 and 390x844, siblings, interaction cells | 18 min 24 s | 53,395 | 128 | 35,208 (16,486 inside the 16,000 cap, which the first-size and focus cells alone pass) | 29 | 92 (list 82, drawer 6, dialog 4), all `closed` | 3 |

How they were measured: the wall time, total tokens and tool uses are the figures the Agent tool reported when each subagent finished (its wall time, where the runs' own `findings.md` start and end times give 1 min 17 s and 18 min 2 s), and the image tokens, tiles, stops and findings are counted from the run's `findings.md` and its tiles.
The tokens are the Agent tool's figure, and the full run's, with over five times the tool uses, is not above the spot check's, so they say nothing of what a run spends and the run's token cost was not measured; the time and image tokens are the cost of the matrix as measured.
The estimates above stand for a change that is judged inside the cap; the measured full run is a worst case with the cap lifted.
The subagent's Skill tool loaded the base checkout's older copy of the skill, which has no matrix, and the subagent followed the worktree's copy by path (the plugin loads from the base checkout until this branch merges), and since it read the skill by path and not through the Skill tool, which fills `CLAUDE_SKILL_DIR`, it wrote the paths out.
The host's idle sweep stopped the Conventioner stack mid-run once; `team-stack up` restarted it with its data.

Measured on 2026-12-17 on Conventioner's seeded stack with the engine tiles (this branch's skill, `engine-tile.mjs` in Firefox 159.0 and WebKit 27.2), two walks in the builder's own session:

| Run | Screen | Wall time | Image tokens | Tiles | Engines |
| - | - | - | - | - | - |
| 1 | The sign-in page (1920x1080, 390x844) and the walk market's Vendors page, signed in (1920x1080, 1440x900, 390x844), each with a Firefox and a WebKit tile at 390x844 | 3 min 55 s | 9,268 | 8, and WebKit's Vendors tile not reached | Chromium judged; Firefox 2 judged, 0 not reached, 0 not judged; WebKit 1 judged, 1 not reached, 0 not judged |
| 2 | Market Setup's plan of a draft, an organizer-only screen (1920x1080, 1440x900), with a Firefox tile at `1920x1080x0.75` | 2 min 12 s | 5,915 | 3, and WebKit's row not judged | Chromium judged; Firefox 1 judged, 0 not reached, 0 not judged; WebKit 0 judged, 0 not reached, 1 not judged |

How they were measured: the wall times are `findings.md`'s start and end (the two runs overlapped for 2 minutes, 4 min 11 s in all), the image tokens are the sum of its rows, and the runs took the engine cells, the phone probe and the text checks only: no keyboard pass, Lighthouse, interaction or sibling cell, so they say what the engine tiles cost and not a full walk's.
An engine call took about 2 s for a public page and 3 s with its own sign-in in Firefox and WebKit alike (a fresh headless browser each), and WebKit's refused sign-in took 16 s, its `--wait` limit of 15 s, ending with the `Secure` cookie line: signed in, a WebKit tile of Conventioner's http dev stack is not reached, so a walk pays that wait once per run (the skill tries it once), and a pair of engine tiles per phone state costs 868 image tokens as the table above says.
The first call on the Vendors page took a tile of its loading state, because its last `--wait` named a label the page draws before its rows; the skill's `--wait` line now says to wait for text only the loaded state shows.

## Tests

`tests/toolkits/browser.test.mjs` checks the plugin's layout (its manifest, its one hook, no `.mcp.json` and one skill, `ui-check`, the only skill of that name in any toolkit or the coordinator's plugin) and runs the hook's command as Claude Code would, with `CLAUDE_PLUGIN_ROOT` set and a stub `chrome-devtools-axi`, under user settings that still print the banner and under the guarded ones.
It holds the skill's description under 250 characters and its file under 18 kB, and runs every `chrome-devtools-axi` command and flag the skill names, its evals and its Lighthouse `jq` filter as written, on the client `servers/` pins (`servers/node_modules/.bin/chrome-devtools-axi`), in a named session of its own and a temporary HOME, headless on the machine's Chrome, against a fixture site served on localhost: it fails when the skill names a command or flag it has not run.
It holds each vendored rule file to its recorded SHA-256, the rules README to naming each source's repository, commit, hash and licence, and the skill to naming each smell above in its Judge section and each rule list (`command.md`, `antipatterns.json`) by `${CLAUDE_SKILL_DIR}` with no fetch of its own; it runs the skill's `sed` and `jq` lines on the vendored files as written.
It checks what they produce: each viewport's tile size, an element tile, the phone probe's counts, the fixture's accessibility fault among the failing audits, the trace's LCP breakdown, `console` and `stop`; and that each token figure in the skill's budget table is `ceil(w/28) x ceil(h/28)` of the image beside it, with a tile captured at each of its six rows' sizes.
It also runs the matrix: a frame tile after `hover` has the frame's size and the hover colour at the control's place, the focus eval leaves the control matching `:focus-visible`, an `emulate` naming `Offline` keeps its width and the next plain one brings the page back online, a trace keeps the design width, and `keyboard-pass.js` runs through `run` on the fixture's main page and its open dialog (each stop and the `escape:` line), and on a 120-link page (`stops: 100, open`), a fake modal (`outside`), a closed `aria-hidden` drawer that keeps its box (no modal, and `escape: closed` once opened and shut again) holding an image-only link (named by its `alt`), a shadow-root button, a ring drawn by a box around the button (`up1:box-shadow`) and a focus handler that leaves the page (`error:` after the stops taken).
It also opens a page with that client in a planner's session as a Mac confines it, on stand-ins for the Mac: with the confinement on, its Chrome starts with no sandbox of its own, and with it off, in its own.
`tests/toolkits/browser-engines.test.mjs` runs `engine-tile.mjs` as the skill names it, in the machine's Firefox and WebKit against a fixture site on 127.0.0.1, and checks the tile's size at a phone's viewport and at a 0.75 scale one, the dialog and the filter reached by steps, Firefox's sign-in and WebKit's `Secure` cookie line, a navigation off localhost blocked, each usage refusal before any browser starts, a click that matches nothing, a text that never shows, an unknown key and a refused page load, a missing build, the call limit with no browser process left, a SIGINT, SIGTERM or SIGHUP (a second SIGTERM, a SIGTERM as the browser starts and a SIGINT before its launch returns included) with no browser process left and nothing left in `TMPDIR`, a redirect off localhost failing its step, a stale tile removed and a typed text kept out of a failure line; an engine the machine lacks skips its tests with the reason, and fails them under `CI=true`.
`tests/axi-banner.bats` tests the hook itself, and `tests/team-worker.bats` that `--toolkit browser` adds the plugin directory and no MCP server, and that a launched builder's and reviewer's settings name their session `T<n>-<role>`, and each ticket builder's `T<n>-builder-NN`.
`tests/repo.bats` holds the worker settings' session name to `@SESSION@`, the assistant's to `assistant` and the coordinator's settings to none, the assistant's start hooks to its digest and then the banner, the `chrome-devtools-axi` that `servers/` pins to the version `bin/lib/tools.lock` pins, and this toolkit's builder and reviewer role files to naming `ui-check` and where its record goes.
