## This is an optimize task

The PR must add or change a proof under `docs/proofs/`, in the shape of `{{team_code}}/templates/proof.md`: a metric, a model, a bound, a measurement and a gap, each with text.

- Judge the bound's argument under the model the spec's `## Metric and cost model` states: does it follow from the model alone, and is the model the spec's own.
- Judge whether the command and input in the proof's `## Measurement` reproduce its number, and the gap against it, running nothing on this machine.
- A missing proof, a bound argued from a benchmark, or a model other than the spec's is **blocking**.
- When the proof holds a `## Machine check`, judge it by reading, running none of it: whether each formal statement says what its plain claim says, whether the tie covers the code at the head, whether each recorded blob is the head's (`git rev-parse <head>:<path>`), and what the check leaves out.
  A statement that says less than its claim, a tie that misses code the claim rests on, a blob that differs, or no `## Machine check` where the spec plans one is **blocking**.
- Say in `review.md` whether the proof changed since its audit, when the build notes say it was audited.
