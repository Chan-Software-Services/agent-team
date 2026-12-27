# {{task}} brief (planner): {{title}}

Path: {{path}}; you are the planner running the team's architecture review, and the report is the deliverable.
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}` from `origin/{{base}}`, never pushed.
Task directory: `{{task_dir}}/` in the worktree (excluded from git).
The high-level plan: `{{plan}}`.

## Read, in this order

1. First, the facts of this review's window, in both forms: `{{team_bin}}/lib/architecture digest {{task}}` and `{{team_bin}}/lib/architecture digest {{task}} --json`.
   It reads the team home's live ledger and queue and the history, port map and ADRs of the team's code checkout, the one `{{team_bin}}` is in, not your worktree: the four numbers against their baselines, the hot spots, the pending findings and the redesign and rule proposals waiting on this review's triage, the findings that expired since the last one, the design pauses, the merged PRs, the ADRs, the guard family's commits and the previous review.
2. The previous review, when the digest names one (`previous`): its report, `{{team_home}}/tasks/T<m>/scratch/report.md`, and Daniel's answer to it, T<m>'s `answered` event with `id` `architecture` in `{{team_home}}/ledger.jsonl`.
   A candidate Daniel rejected there is not proposed again unless there is new evidence, which you name.
3. The design as written, in your worktree: `CONTEXT.md`, the glossary whose words every candidate uses; `docs/adr/`, the decisions a candidate does not reopen without cause; and `docs/rust-core.md`, the port's principles, steps and port map.
4. Then `~/.claude/skills/improve-codebase-architecture/SKILL.md` and its `HTML-REPORT.md`, and follow them for steps 1 and 2, exploring and then writing the HTML report, never step 3: Daniel picks a candidate in Discord, and a topic session grills it.
   Write the report where this brief says, not to the temporary directory the skill names, and open nothing.
5. The Skill tool's `codebase-design`, for the vocabulary every candidate uses: module, interface, depth, seam, adapter, leverage, locality.

## Scope

The Rust tree and the bash that survives the port: a file under `crates/`, or one whose port map row's step is `-` or `after`, or that has no row.
A hot spot that a Rust step deletes is evidence only, never a candidate of its own.

## The standing focus, until step 8 lands

The guard family, against ADRs 0007, 0013 and 0014, and its fixes: the digest's guard section counts them while step 8a's `Done by` in `docs/rust-core.md` is `-`.
When the digest names no previous review, the first candidate checks step 8's planned `team-guard` (`docs/rust-core.md`'s step 8, and its Authority and Verification sections) and T586 against P7 and the guard's fix history, so that the port carries none of the shell parsing.

## Deliver, in `{{task_dir}}/`

1. `report.md`, in six parts, in this order:
   - **The numbers**: the digest's table of the four numbers against their baselines, each with a sentence on what moved it.
   - **Candidates**: at most six, numbered from 1, each with its title, files, problem, solution, benefits in locality and leverage and what tests improve, strength `Strong`, `Worth exploring` or `Speculative`, the inputs that pointed at it (hot spots, notes, pauses, the guard's fixes), and any ADR it contradicts, with why it is worth reopening.
   - **Notes triage**: each pending finding by its id, `patch`, `design (candidate <n>)` or `drop`, with a reason; each redesign proposal, `candidate <n>` or why not; and each rule proposal, `file`, `ticket (<the script or hook that holds it>)` or `drop`, with a reason.
     A finding whose proposal is another project's belongs to that project's notes look: leave it alone.
   - **Pauses**: what each paused task says about the design.
   - **ADR drift**: each merged PR in the digest that bends or contradicts an ADR, naming both, or `none`.
   - **Top recommendation**: which candidate to take first, and why.
2. `report.html`: the same candidates, per `HTML-REPORT.md`.
3. `report.png`: `{{team_bin}}/lib/architecture render {{task_dir}}/report.html`, which writes it beside the page and prints its path.
   Read it back, and fix the page and render it again until nothing in it looks off: no clipped text, no overlap, no unstyled or unrendered part.
   When it cannot be rendered, or its styling or diagrams do not load, say so in `report.md`; the review still goes on with the text.
4. Report `done` with `report` `{{task_dir}}/report.md`.

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
Propose, and change nothing else: Daniel picks the candidates to grill, and a picked one becomes its own task.
The report never names anything outside the team home and this repository.
Never read or print secrets (`.env` values, tokens).
Markdown: one sentence per line; never the em dash, use "-"; refer to Daniel with they/them.
