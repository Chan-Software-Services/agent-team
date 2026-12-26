---
kind: proof
covers: [{{covers}}]
task: {{task}}
verified: {{verified}}
---

# {{title}}

<!-- The title states the bound as one sentence, such as "A scan reads each byte at least once". -->
<!-- The frontmatter holds these four keys and no other: kind is proof, covers is a non-empty list in brackets of clean repository paths, task is T<n> and verified is YYYY-MM-DD. -->
<!-- covers lists the files whose change this proof must meet, and a directory ends in /: a change to a covered file, or to a file under a covered directory, makes review ask whether the proof still holds. -->
<!-- The five sections run Metric, Model, Bound, Measurement and Gap, in that order, each with a line that is not blank and not only a comment; a further ## section may follow Gap and no other may come between. -->
<!-- No line of the proof may start with "E2. " or "Reasoning:", or be "## Verdict", since the audit packet appends its own after the proof and the consult record puts that heading after the packet; team proof check refuses each. -->
<!-- A proof may also hold one `## Machine check` section after Gap, for a machine-checked proof whose formal source, the scripts that tie it to the real code and its planted false versions are in `docs/proofs/<slug>/`; which optimize tasks plan one is the planner's brief's rule (`templates/briefs/path/optimize/planner.md`). -->
<!-- That section holds the claim in plain words and the name of each formal statement that says it, what it does not cover, the tool with its version and its download and unpacked sizes, the exact commands with what they printed, and each file it models with its git blob at the check. -->
<!-- It also says that the tool is unpacked in the session's own temporary directory and deleted when the check ends, and only on Daniel's yes, which names the tool and its size. -->
<!-- With that section, covers lists each modelled file and `docs/proofs/<slug>/`. -->
<!-- The proof lives at docs/proofs/<slug>.md, and its audit by the consult skill is recorded against the blob at its path, so a changed proof needs a fresh audit. -->

## Metric

<!-- Name what is counted or timed, in what unit, and on what input, as one line a reader can reproduce. -->

## Model

<!-- State the cost model: what an operation costs, what is free, and what the work is assumed not to do. -->

## Bound

<!-- Argue the lower (or upper) bound from the model alone, never from a benchmark: a measured plateau is no proof. -->

## Measurement

<!-- Give the exact command that measures the metric, and the output it printed, so the audit can reproduce it. -->

## Gap

<!-- Say how far the measurement sits from the bound, as a ratio or a count, and what the gap is made of. -->
