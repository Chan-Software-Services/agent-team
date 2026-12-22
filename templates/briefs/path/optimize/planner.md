## This is an optimize task

Daniel asked to make something faster or smaller, and the deliverable is a PR with a written proof of a bound on the metric, not only the change.
Daniel alone approves this plan, and the metric and the cost model are theirs to accept, so state them exactly and ask about any you had to guess.

- `{{task_dir}}/spec.md` has one `## Metric and cost model` section, which `team-tickets --check` requires.
  It holds a list item for each of: the metric (what is counted or timed, and in what unit), the cost model (the model the bound is proved under), the code the proof covers, and the proof doc's path as a code span under `docs/proofs/`, one file `docs/proofs/<slug>.md`.
- The plan draft keeps the `## Metric and cost model` and `## Proof` sections its template holds, and fills both.
- The last ticket measures the metric, writes the proof from `{{team_code}}/templates/proof.md`, audits it with the `consult` skill, and lists `docs/proofs/<slug>.md` in `scope.txt`.
- The proof is a written lower bound argued from the model, with the measurement achieved and the gap between them.
  A benchmark that plateaued is never a proof; a machine-checked proof is made only when Daniel asks for one, and then it is a ticket of its own.
