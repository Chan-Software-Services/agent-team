---
name: ui-check
description: Decides from the diff whether a UI change needs a look, then captures the states, sizes, keyboard stops and engines it touches and judges them against the design document. Use before delivering or approving a change to a UI.
---

# UI check

## Tier

Decide from the diff (`git diff --name-only origin/<base>...HEAD`), never from taste:

- **None**: no changed file renders.
  Components, views, pages, templates, style sheets, design tokens, the router's list of screens, layout primitives, assets shown on screen and logic whose result is shown render; tests, docs, back-end code and build or CI config do not.
  Write one line, `ui-check: none, no file that renders changed`, where the findings go, and stop.
- **Spot check**: each rendering change stays inside one component's box (copy, colour, an icon, a control's look), with no change to size, spacing, position, display, flex or grid, overflow, font size or line height, no element added to or taken out of the flow, and no shared primitive or token.
  One viewport tile per touched state at the first size (at most 3), the changed controls' interaction cells, no siblings.
  The keyboard pass only when the change touches focus order: a `tabindex`, a focusable added or removed, a dialog, menu or drawer opening or closing.
- **Walk and judge**: anything else, and whenever unsure: every cell of the touched states, and one tile of each direct sibling.

A ticket builder takes at most a spot check, of the states its own commits touch; walk and judge is for the builder who delivers and the reviewer.
A fix round, a rereview or a verify judges only the cells the fixes touched and their siblings.

Name each state first.
A touched state is a screen in one state that renders a changed file: a route, an open dialog, menu or drawer, a disabled, empty, loading or error state.
A direct sibling renders the same changed component, class or token in the same frame (page frame, row or list, dialog family): search the source for the changed names.
A token or primitive used on more than 4 screens: take the 3 most different (a dense table, a form, a row of cards), and list the rest as not judged.

## Matrix

A cell is one touched state at one size (a viewport tile), one changed control in one interaction (a frame tile, or a source verdict), or one touched state's keyboard pass.
The sizes are those the design document ships the screen at, the first the design width; with none named: `1440x900x1`, `768x1024x1,mobile,touch`, `375x812x1,mobile,touch`.
An engine tile is one touched state in Firefox or WebKit at one size, a cell of its own, named `<state>-<engine>-<width>x<height>.png` by the size the page lays out at (`1920x1080` for a tile taken at `1920x1080x0.75`):

- a screen that ships at a phone size: a Firefox tile and a WebKit tile at it, scale 1, mobile and touch (`375x812x1,mobile,touch` when no sizes are named);
- a screen that ships at no phone size: a Firefox tile at `<design width>x<height>x0.75` only, and WebKit's row `not judged: ships at no phone size`.

A walk and judge takes each touched state's engine tiles; a fix round, a rereview or a verify, those of the cells the fixes touched; a spot check and a sibling, none.

Order in a state: text checks, a tile at each size (the phone probe first at a touch size), back to the first size, the keyboard pass, the focus cells, the hover cells last (the pointer stays where `hover` left it).
Network states and the trace come last, each followed by a plain `emulate --viewport`.

## Budget

A tile costs `ceil(w/28) x ceil(h/28)` image tokens:

| Tile | Viewport | Image | Tokens |
| - | - | - | - |
| Touched state, at the design width (Conventioner: 1920x1080) | `chrome-devtools-axi emulate --viewport "1920x1080x1"` | 1920x1080 | 2,691 |
| Touched state, when the design document gives no width | `chrome-devtools-axi emulate --viewport "1440x900x1"` | 1440x900 | 1,716 |
| Sibling, laid out at the design width, captured at 0.75 scale | `chrome-devtools-axi emulate --viewport "1920x1080x0.75"` | 1440x810 | 1,508 |
| Phone, the design document's own, for a screen it says fits one | `chrome-devtools-axi emulate --viewport "390x844x1,mobile,touch"` | 390x844 | 434 |
| Tablet, when it names no sizes | `chrome-devtools-axi emulate --viewport "768x1024x1,mobile,touch"` | 768x1024 | 1,036 |
| Phone, when it names no sizes | `chrome-devtools-axi emulate --viewport "375x812x1,mobile,touch"` | 375x812 | 406 |

A frame tile costs the same at its size (204 tokens for 1889x59).
A sibling's question is breakage (squeezed, wrapped, cut off, overlapping), not pixels.
An engine tile costs a tile at its viewport: 434 tokens at `390x844x1,mobile,touch`, 1,508 at `1920x1080x0.75`.
A phone stays at scale 1: scale 3 costs 3.8k tokens.
`emulate --viewport` is the one way to size it (never `resize`).

The cap is 16,000 image tokens per run (5 touched tiles, or 3 touched, 4 sibling and 4 phone tiles).
Above it, cells give way in this order, the last first: siblings and Firefox's design-width tiles, sizes after the first and engine tiles at the phone size, disabled cells, hover cells; first-size tiles, focus cells and keyboard passes stay; within a group, engine tiles go before Chromium's.
Each cell left out is a `not judged: over the cap` row; what stays can still pass the cap, so say by how much.

## Capture

The run's directory, `<run>`, is `.scratch/task/ui-check/<role>-<short head>/`; make it and note `date -u +%FT%TZ`.
When the project's `CLAUDE.md` or `AGENTS.md` names a scripted walk that writes named states as viewport tiles at given sizes, the project's scripted walk captures the states it reaches; axi captures the rest, in this session's own browser (`CHROME_DEVTOOLS_AXI_SESSION`), on the worktree's own stack (`team-stack up`).

Sign in once, as the project's seeded test user:

- `chrome-devtools-axi open <sign-in url>` prints the form's snapshot, with refs such as `@g1:1_3`.
- `chrome-devtools-axi fill @<ref> "<text>"` per field, then `chrome-devtools-axi click @<ref>`; each makes earlier refs stale, so take each ref from the last output.
- `chrome-devtools-axi wait "<text>"` for a text the signed-in page shows.

Then only commands that print a line:

- Navigate: `chrome-devtools-axi eval "() => { location.assign('<path>'); return 'ok' }"`, then `wait`.
- Open a dialog, menu or drawer, or a disabled, empty or error state: `chrome-devtools-axi eval "() => { const e = document.querySelector('<selector>'); e.focus(); e.click(); return 'ok' }"`, then `wait`.
- `chrome-devtools-axi snapshot` only with no selector known: 1k to 4k tokens.
- A tile, the viewport only, named `<state>-<width>x<height>[-<n>].png`: `chrome-devtools-axi screenshot <run>/<state>-<width>x<height>.png`.
- A tall state, a window at a time, only as far as the change reaches: `chrome-devtools-axi eval "() => { scrollBy(0, innerHeight); return scrollY }"`, then the next tile, `-2`.
- One element at scale 1, for a few-pixel doubt, at its own size in the budget: `chrome-devtools-axi screenshot <run>/<state>-<element>.png --uid @<ref>`.

Firefox and WebKit, after a state's Chromium tiles: one call per engine tile, in a fresh headless browser with none of this session's emulation or sign-in; `<size>` is the string given to `emulate`, `<url>` is on `localhost` or `127.0.0.1`:

```
node "${CLAUDE_SKILL_DIR}/engine-tile.mjs" --engine <engine> --viewport "<size>" --out <run>/<state>-<engine>-<width>x<height>.png --goto <url> --wait "<text>"
```

- Steps run in order, `--goto` first and `--wait` last, for text only the loaded state shows (a row's name, a count), never a label the page also draws while it loads; between them `--click <selector>` (CSS, or `role=<role>[name="<name>"]` as the snapshot prints it; a password field is `input[type=password]`), `--type <text>` and `--press <key>` reach a dialog or a typed filter.
- A signed-in state signs in by steps of its own call, as the seeded test user; only that fixture password is typed through it, never a real account's:

  ```
  node "${CLAUDE_SKILL_DIR}/engine-tile.mjs" --engine <engine> --viewport "<size>" --out <run>/<state>-<engine>-<width>x<height>.png --goto <sign-in url> --click 'role=textbox[name="Email"]' --type "<email>" --click 'input[type=password]' --type "<password>" --click 'role=button[name="Sign in"]' --wait "<signed-in text>" --goto <url> --wait "<text>"
  ```

- Exit 1 is one `engine-tile: ` line and no tile: the row `not reached: <that line>`.
  Never install a browser; a line naming `proto install` or `servers/install` goes to Daniel in the "UI check" section.
  A WebKit line naming the `Secure` cookie makes each signed-in WebKit tile `not reached: <that line>`, tried once per run.
- Loading and error states stay Chromium's.

Interaction cells, per changed control, at the first size:
A frame tile is of the nearest ancestor holding the control and its neighbours (row, list item, form, toolbar, navigation or dialog; the row itself when it holds only the control, never the whole list), never the control alone, which cuts off an outside ring; `STALE_REF` means a fresh `snapshot`, then the step again:

- Hover (after a focus cell, `chrome-devtools-axi eval "() => { document.activeElement.blur(); return 'ok' }"` first, or the tile shows the ring): `chrome-devtools-axi snapshot`, `chrome-devtools-axi hover @<control>`, then `chrome-devtools-axi screenshot <run>/<state>-<control>-hover.png --uid @<frame>`; hover reprints the snapshot, so the frame's ref is in that output, new refs and all.
- Focus: `chrome-devtools-axi eval "() => { document.querySelector('<selector>').focus({ focusVisible: true }); return 'ok' }"`, then the frame tile `<state>-<control>-focus.png`.
- Active: no command holds a press; read the `:active` rule, or its absence, in the source: `source: <file:line>`.
- Disabled: only where the app disables the control, never by setting the attribute; the frame tile `<state>-<control>-disabled.png`.

Loading, empty and error states:

- Empty: through the app (a filter that matches nothing) with the open eval.
- Error: set the size with a plain `chrome-devtools-axi emulate --viewport "<size>"` and open the state again, then `chrome-devtools-axi emulate --viewport "<size>" --network Offline` at that size, the action that fetches (an in-app route change), then the tile.
- Loading: set the size with a plain `emulate`, then `chrome-devtools-axi emulate --viewport "<size>" --network "Slow 3G"` at that size, the navigate eval, then the tile with no `wait`; a loaded page is `not reached: loaded before the tile`.
- A dev server whose app never mounts under a throttled `location.assign` (a blank page): load the page, route inside the app to another screen by the project's own way, set the network, then route to the state's path.
- A state the stack cannot reach: `not reached: <why>`.

Every `emulate` names the viewport, as each call replaces the last one's settings; a plain `emulate --viewport "<size>"` clears network and CPU, and reloads the page when the size moves between a desktop one and a `mobile,touch` one, so an open drawer, dialog or typed filter is lost there: open it again.

The keyboard pass, once per touched state at the first size: `chrome-devtools-axi run < "${CLAUDE_SKILL_DIR}/keyboard-pass.js" | tee <run>/<state>-keys.txt`.
It presses Tab up to 100 times and prints each stop in order: role, name, size, place, `look:` what focus changes (`none`: no visible focus); an open modal is its scope, closed with Escape at the end.
Judge: `look: none`, a stop out of reading order, a control never reached, `hidden`, `outside`, `repeat`, an end other than `closed`, an Escape leaving the dialog open or focus off its opener.

## Cheaper checks first

- The scripted walk's report-only findings for the touched states, if it has them: hints where to look, never verdicts; a spot check with clean ones needs only its tile.
- The phone probe, before any phone tile: overflow in pixels and tap targets under 44px; a phone state asking only those, at 0 and 0, needs no tile.

  ```
  chrome-devtools-axi eval "() => { const small = [...document.querySelectorAll('a, button, input, select, textarea, [role=button]')].filter((e) => { const r = e.getBoundingClientRect(); return r.width && r.height && (r.width < 44 || r.height < 44) }).length; return { overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth, small } }"
  ```

- `chrome-devtools-axi console`, once the touched states are opened: errors and Chrome's issues.

## Judge

The project's design document wins over taste: its `CLAUDE.md` or `AGENTS.md` names it (Conventioner's is `docs/design-system.md`); read only the sections these checks need, by their headings.
On every tile, against its values:

- An engine tile is judged against Chromium's tile of the same state and size (Firefox's 0.75 scale tile against Chromium's design-width one: the same layout, drawn smaller), for breakage and drawn differences (a control or font drawn unlike Chromium's), not pixels; a finding names its engine.
- Every screen of one frame is one width, the frame placed alike on each.
- Content sits on the frame's inset, on one line with its neighbours (Conventioner: `--space-6`, in line with the rail).
- Type and spacing stay on its scales; chips and labels follow its case rule.
- A card ends at its content, and cards in a row line up.
- Nothing is cut off, overlapping, squeezed into a sliver or left as a wide empty band.
- At phone width nothing is wider than the window, and targets are at least 44px.

Then the front-end AI smells, on the tiles and the text of each touched state:

- Copy: Title Case where the design document says sentence case (it overrides Vercel's Title Case rule), "..." for "…", "successfully!" confirmations.
- Elements that earn no place: an eyebrow label, a side stripe on a card or row, a sparkle icon, decorative blur.
- Function and states: a placebo control that does nothing, a happy path only with no empty, loading or error state, a link to nowhere, invented data.

## Rule lists

Beside the design document, judge against two vendored lists, pinned and never fetched (`${CLAUDE_SKILL_DIR}/rules/README.md` names their commits); where one disagrees with the design document, the design document wins.

- Vercel's Web Interface Guidelines, read once per run:

  ```
  sed -n '/^## Rules/,/^## Output Format/{/^## Output Format/!p}' "${CLAUDE_SKILL_DIR}/rules/web-interface-guidelines/command.md"
  ```

- Impeccable's anti-patterns, by category, id and name; read a description only for a doubt:

  ```
  jq -r '.[] | "\(.category) \(.id): \(.name)"' "${CLAUDE_SKILL_DIR}/rules/impeccable/antipatterns.json"
  jq -r --arg id <id> '.[] | select(.id == $id) | .description' "${CLAUDE_SKILL_DIR}/rules/impeccable/antipatterns.json"
  ```

Check the rules on markup, styles and handlers in the touched files, each break as `file:line`; check the rules a page shows (focus, truncation, empty states, overflow, copy, the slop tells) on the tiles and the text checks, each break as its state.
A rule no touched file or state bears on is no finding and gets no row.
Name each broken rule as its list words it: Vercel's rule text, or Impeccable's id.

## Accessibility and load

On each touched state: `chrome-devtools-axi lighthouse --mode snapshot --output-dir <run>/lighthouse/<state>`.
Never read the report; read only the failing accessibility audits and their elements:

```
jq -r '.categories.accessibility.auditRefs[].id as $id | .audits[$id] | select(.score != null and .score < 1) | "\(.id): \(.title) [\([.details.items[]?.node.selector] | join(", "))]"' <run>/lighthouse/<state>/report.json
```

A throttled trace only when the change can affect load (a new route, a new or heavier asset, font or image, a new front-end dependency, data fetched on mount), and last, as the next `emulate --viewport` clears it:

- `chrome-devtools-axi emulate --viewport "<design width>" --network "Slow 4G" --cpu 4`
- `chrome-devtools-axi perf-start --no-auto-stop` reloads the page; `wait` for its text.
- `chrome-devtools-axi perf-stop` lists the insight sets, such as `NAVIGATION_0`.
- `chrome-devtools-axi perf-insight <set> LCPBreakdown`: a large load or render delay is where to look.

## Record

`<run>/findings.md`, beside the tiles:

- the tier and why; the design document and the sections read;
- one row per cell: state, size (`<engine> <size>` for an engine tile) or control and interaction, file (or `-`), touched or sibling, image tokens, verdict: `pass`, `finding <n>`, `source: <file:line>`, `not reached: <why>` or `not judged: <why>`;
- a Keyboard part per touched state: the pass's lines, each stop then `ok` or `finding <n>`;
- the findings, numbered, each with its tile or `file:line`, what is wrong and the rule or check it breaks;
- the cells not judged, and why;
- `Engines: Chromium judged; Firefox <n> judged, <m> not reached, <k> not judged; WebKit <n> judged, <m> not reached, <k> not judged` for a walk, a fix round, a rereview or a verify, counting the rows (`ships at no phone size` and `over the cap` are `not judged`); `Engines: Chromium judged; Firefox and WebKit not judged (<why>)` for a spot check or a run with no engine row judged or not reached;
- the start and end times (`date -u +%FT%TZ`): `<run>` made (write it to `<run>/start.txt` then, a long run forgets it), `findings.md` written;
- the failing audits, and the LCP breakdown when traced;
- the run's image tokens, the sum of the rows.

The archive keeps `findings.md`, never the tiles or reports.

## Stop

`chrome-devtools-axi stop` when done and after every trace: it ends the session's bridge and browser, so no throttling leaks on.

The matrix's phases (interaction states, sizes, keyboard, robustness) are adapted from OneRedOak's design-review agent (MIT).
The Lighthouse filtering and the LCP-breakdown steps are adapted from chrome-devtools-mcp 1.12.0's `a11y-debugging` and `debug-optimize-lcp` skills (Apache-2.0).
