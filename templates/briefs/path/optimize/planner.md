## This is an optimize task

Daniel asked to make something faster or smaller, and the deliverable is a PR with a written proof of a bound on the metric, not only the change.
Daniel alone approves this plan, and the metric and the cost model are theirs to accept, so state them exactly and ask about any you had to guess.

- `{{task_dir}}/spec.md` has one `## Metric and cost model` section, which `team-tickets --check` requires.
  It holds a list item for each of: the metric (what is counted or timed, and in what unit), the cost model (the model the bound is proved under), the code the proof covers, and the proof doc's path as a code span under `docs/proofs/`, one file `docs/proofs/<slug>.md`.
- The plan draft keeps the `## Metric and cost model` and `## Proof` sections its template holds, and fills both.
- The last ticket measures the metric, writes the proof from `{{team_code}}/templates/proof.md`, audits it with the `consult` skill, and lists `docs/proofs/<slug>.md` in `scope.txt`.
- The proof is a written lower bound argued from the model, with the measurement achieved and the gap between them.
  A benchmark that plateaued is never a proof.
- When the change skips data before it is read (a filter, an index or a kept answer), the plan has a machine-checked proof beside the written one, as a ticket of its own, since a wrong skip rule changes an answer with nothing to show it.
  Any other optimize task has none unless Daniel asks for one.
  - Its ticket is blocked by the tickets that change the code it models and blocks the last one, and no other ticket depends on it, so Daniel can strike it.
    `{{team_code}}/templates/proof.md` says what it adds to the proof, and `scope.txt` lists `docs/proofs/<slug>/`, where its source goes.
  - The plan's `## Proof` section names it, what it costs (in the one trial about 50 minutes of build and 1,300 lines) and the install its tool needs, by name with its download and unpacked sizes (Lean: 661 MB down, 3.3 GB unpacked), which the plan ask puts to Daniel.
