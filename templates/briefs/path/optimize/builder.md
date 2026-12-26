## This is an optimize task

The deliverable is a PR with a written proof of a bound on the metric, under `docs/proofs/<slug>.md` as the spec's `## Metric and cost model` names it.
The ticket that writes it follows this, and every other ticket leaves the proof as it is.

1. Copy `{{team_code}}/templates/proof.md` to the proof's path, fill its placeholders, and replace each comment with the section's text.
   The bound is argued from the cost model alone, the measurement is the exact command and the output it printed, and the gap is how far the one sits from the other.
2. Commit it, then run `{{team_bin}}/team proof check --task {{task}} --path docs/proofs/<slug>.md --blob "$(git rev-parse HEAD:docs/proofs/<slug>.md)" --file docs/proofs/<slug>.md`, and fix each problem it prints until the only one left is that the proof has no audit.
3. Write the audit packet with `{{team_bin}}/team proof packet --task {{task}} --path docs/proofs/<slug>.md --blob "$(git rev-parse HEAD:docs/proofs/<slug>.md)" --file docs/proofs/<slug>.md --head "$(git rev-parse HEAD)"`.
   Append the measurement's output as its evidence from E2 on, and a `Reasoning:` section, then audit it with the `consult` skill.
4. Run the check again after the audit, and fix each problem it prints until it prints none; run it again on each head that changes the proof: a fix round that changes the proof audits it again.
5. When `{{team_bin}}/team consult list --mine` shows the audit refused, write the packet, with its `Task: {{task}}` line, to `.scratch/task/work/proof-audit.md` and name that file in your report.

A plateaued benchmark is never a proof, and you add no machine-checked proof unless the spec asks for one.

When the spec asks for one, its ticket comes before the one that writes the proof, and it leaves the proof as it is.
`{{team_code}}/templates/proof.md` says what its `## Machine check` section holds, where its files go and when its tool may be installed.

- Write the claim in plain words and then the formal statement that says it; the plain claim names every condition the statement assumes.
- The proof holds no `sorry` and no axiom beyond `propext`, `Classical.choice` and `Quot.sound`, and a second checker (Lean's `leanchecker`) passes it.
- Tie the model to the real code: scripts that run both on generated and on real inputs and compare the answers.
- Plant a false version, a skip rule that is wrong, carry it into the model, and see the proof fail on it.
- Commit the source, the tie's scripts and the planted versions under `docs/proofs/<slug>/`, with no real data in them.
- Write what the section holds in your build notes; the ticket that writes the proof adds the section from them.
- A later head that changes a modelled file runs the check again and records the new blobs.
