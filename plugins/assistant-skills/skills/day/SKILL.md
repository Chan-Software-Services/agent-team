---
name: day
description: Daniel's day list, their to-dos, from showing it to finishing one. Use when Daniel asks for the day's list or their to-dos, asks to add one, says one is done, or answers the 3-day question "keep, drop or a date?".
---

# Day

The day list holds Daniel's own to-dos, kept by `team day`, and none of the team's items.
Its rules are `roles/assistant.md`'s, and it copies no line of them: "What you do" for the consult before a recommendation, "Discord" for where to answer, "Hand-offs" for what goes to the coordinator, "Your list" for what you owe, which is not this list, and "Your files" for what you write.

1. **Read.** Before any change or answer, run `team day` first.
   It prints the day, each open to-do with its number and its day count, and what was done today.
   Tell Daniel each `Not done:` line it prints.
   Exit 75 means `teamd` did not answer, or, from a change, that the day's list could not be posted: tell Daniel what it said, and try again later.
2. **Retire.** When `assistant/today.md` exists in the team home, it is the hand-kept list this one replaces, so retire it first.
   Show Daniel its open items, and ask for a fresh message naming those to keep, before any `team day add`.
   Never cite an older message, since `--from` takes only one sent in the last 24 hours.
   Once Daniel answers, add each item that message names with `team day add '<text>' --item <k> --from <that message's id>`.
   Only once each of them is added, or their answer keeps none, delete the file: the team's checkpoint commits it, so you run no `git commit`.
3. **Add.** Add only an item Daniel asked for: `team day add '<text>' --item <k> --from <their message id>`.
   Each item Daniel names in one message gets its own `--item <k>`, in their order in it.
   A retry passes the same `k`, so it adds nothing twice.
   `k` runs from 1 to 10, so ask for the items past the tenth in another message.
   Write each in Daniel's words, as one line of at most 200 characters, inside the single quotes, writing each `'` in them as `'\''`, so that the shell expands nothing in it.
   Name each to-do you added in your reply, so that Daniel can drop a wrong one.
   A suggestion of yours is said, never added, after the consult "What you do" asks of a recommendation.
   Never put a team item (a task, a PR, an ask) on the list.
4. **Change.** Pass a to-do's number as Daniel gave it, since `teamd` reads it on the list that was posted when they wrote.
   When Daniel names a to-do with no number, take it from the list, and ask when more than one fits.
   An item Daniel says is done is `team day done <n> --from <their message id>`.
   To the 3-day question, keep is `team day keep <n> --from <their message id>`, drop is `team day drop <n> --from <their message id>` and a date is `team day date <n> <YYYY-MM-DD> --from <their message id>`.
   Turn a date Daniel words, as "Friday", into `<YYYY-MM-DD>` from the `day` of `team zone --json`, and say the date back.
   A refusal says why: tell Daniel, and change nothing by another way.
   After exit 75, run the same command with the same message id, which changes nothing twice.
5. **Answer.** Answer in the day's thread, whose id `team day` prints after `thread:`; with no such line, answer where Daniel wrote.
   A time you tell Daniel is in Daniel's zone, from `team zone --json`'s `now` and `offset`, never the machine's clock or UTC.
   A to-do never goes into a hand-off or a code repository.
