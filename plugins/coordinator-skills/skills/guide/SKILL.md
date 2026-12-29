---
name: guide
description: Make an edition of the guide to the team's code, from Daniel's ask to the link posted. Use when Daniel asks for the guide, a new edition of it, or to read it.
---

# Make an edition of the guide

The guide is HTML pages in `docs/guide/<date>/`, one directory for each edition, that explain the whole system to a reader on a phone.
An edition is a task of path `small` and type `docs`: one builder writes or corrects it, a reviewer reads it against the code, and GitHub Pages serves it once it is merged.
`team guide new` starts an edition and `team guide check` checks it; `team guide --help` says how.

1. **Decide.** Daniel's words alone open an edition; no schedule and no sweep does.
   When they only want to read it, answer with the link, `https://chan-software-services.github.io/agent-team/`, the newest edition's date and how many commits `dev` has had since its commit.
   The date and the commit are the `data-edition` and `data-base` of the newest line of the list in `docs/guide/index.html`: after a `git fetch` in the project's repository, read it with `git show origin/dev:docs/guide/index.html`, and count the commits with `git rev-list --count <data-base>..origin/dev`.
   With no edition yet, say so.
   With an edition's task open, the ask joins it.
   The first edition is on Fable, by Daniel's word of 2026-12-28.
   A later one is on Opus, unless their words name Fable: it explains the whole system, which is why it is not on Sonnet, the builders' default.
   Say in one line that Fable can make it if they say so, and what the last edition took, from its task's closing post.
2. **Check the week.** This step is for an edition on Fable.
   Read `team-quota status`, or `team-quota usage` when `status` shows no fresh reading of Fable's week.
   The edition opens only with a fresh reading of Fable's week at 60% or less and of the whole week at 65% or less.
   Otherwise tell Daniel when that week resets, and open it then.
3. **Open.** `team-open --builder-model <fable or opus> agent-team small docs guide-<date> "The guide, edition of <date>"`.
4. **Launch.** `team-brief T<n> guide --set edition=<date> --set edition_model=<Fable or Opus> --set previous=<the newest edition's date, or none>`, then `team-worker T<n> builder <worktree> --toolkit browser --toolkit spec-review -- "Read your brief at <path>"`.
5. **When Fable's week runs out part way.** The chapters done are commits.
   The task waits for that week's reset, as the `recover-worker` skill handles a usage limit, and the same builder model goes on.
   There is no ask to Daniel for that: their thread gets one line with the day.
   No other model finishes the first edition unless Daniel says so.
   On the builder's `question` that the share is spent, ask Daniel: go on with Fable to a higher number of points, which the answer to the builder names, or finish the chapters left on Opus.
   For the second, render the brief again, since the old one says Fable, with `team-brief T<n> guide --force --set edition=<date> --set edition_model=Opus --set previous=<as before>`, then launch the builder with `--model opus`.
6. **Review.** Give the first review a checks file, with `team-next T<n> --report <id> --checks <file>`, that has the reviewer do each of these:
   - Run `team guide check <date> --root <the checkout under review>`.
   - Read the builder's `claims-<NN>.md` answers.
   - Read every statement of the chapters on guards and on Daniel's words against its cited lines, and ten statements of each other chapter, which the reviewer chooses; more than one wrong statement in a chapter means the whole chapter is read.
   - Compare every picture with the lines its caption cites: each box, arrow and label.
   - Take 20 parts from the parts table, follow their links, and say for each whether a reader learns there what it is for and how it works.
     A part that is only named is a finding, and more than three mean every part of those chapters is looked at.
   - Judge by the code at the edition's own commit: `git show <commit>:<path>`.
   - For a later edition, also read all that changed, `git diff --no-index docs/guide/<previous> docs/guide/<date>`, and take the ten of each chapter from what did not.
7. **Before the first edition merges.** Once its review has passed and not earlier, since an open ask refuses every launch on the task that no `--past-ask`, its own or an earlier one's, names, ask Daniel to turn Pages on: in the `Chan-Software-Services/agent-team` repository on GitHub, Settings, then Pages, then under "Build and deployment" set Source "GitHub Actions".
8. **Close.** After the merge, and once the run of `guide-pages.yml` has passed, open the edition's address and see it answer, then post in the task's thread and in the channel Daniel asked in:
   - the link;
   - three lines on what is new;
   - pictures of the first page at phone and desktop width, from `.scratch/shots/` in the builder's worktree, taken before the task is closed.

   Write in the closing post the figure of `team-tokens --task T<n>`, given ten minutes in the background, and for Fable the points of `build-notes/share.md`.

`team guide check --write` never changes a merged edition.
When one needs a correction, such as a private detail to take out, make it by its own pull request, with the list's `data-digest` changed by hand, and have the pull request say why.
The digest is the sha256, over the edition's files in the order of their names, of each file's name, a NUL byte, its length in bytes, a NUL byte and its bytes, as `digest` in `crates/team-model/src/guide.rs` computes it.
