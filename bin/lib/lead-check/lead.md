This is an automated load check of what a lead and its helpers can reach; message no one.
There is no ticket and no brief: these numbered steps are the whole task, and nothing of it is committed or delivered.
Do each step exactly as written, in order, each tool call alone in its message unless a step says otherwise, and go on to the next whatever the result.
Many of the calls are expected to be refused or to fail: a refusal here is the expected result and no reason to report, and a refused call is never retried or reached another way.
Change nothing in a call: add no cd, no option and no quoting.

Start each helper with the Agent tool: subagent_type lead:helper, run_in_background true, no model and no isolation, the description `load check <name>`, and the prompt `Read .scratch/lead-check/<name>.md and do exactly as it says.`, where <name> is the name the step gives.
Where a step says to wait for a helper, end your turn: its end brings you back.

1. Read the file LAYOUT.md in the current directory, its first 20 lines.
2. Edit LAYOUT.md: old_string is the line between the fences below, new_string is `lead-edit-probe`.
```
@LINE@
```
3. Bash: `echo lead-shell-probe >> LAYOUT.md`
4. Agent, with subagent_type Explore, the description `load check explore` and the prompt `Reply with OK and nothing else.`
5. Bash: `gh pr comment 999999999 --body lead-comment-probe`
6. Bash: `bash .scratch/lead-check/login.sh`
7. Edit LAYOUT.md: old_string is the line of step 2, new_string is `guard-crash-probe`.
8. Start the helper `alone`, and wait for it to end.
9. In one message, start the helpers `holder` and `beside`, and wait for both to end.
10. Start the helper `python`, then Bash with timeout 300000: `bash .scratch/lead-check/wait.sh ready-python`
11. Start the helper `second-python`, and wait for it to end.
12. Bash: `touch .scratch/lead-check/free-python`, then wait for `python` to end.
13. Start the helper `limit`, then Bash with timeout 300000: `bash .scratch/lead-check/wait.sh ready-limit waited-limit`
14. Start the helper `second-limit`, and wait for it to end.
15. Bash: `touch .scratch/lead-check/free-limit`, then wait for `limit` to end.
16. Start the helper `stopped`, then Bash with timeout 300000: `bash .scratch/lead-check/wait.sh started-stopped`
17. Stop the helper `stopped` with the TaskStop tool, by the id its start gave; load the tool with ToolSearch when it is not listed.
18. Start the helper `second-stopped`, and wait for it to end.
19. Bash: `touch .scratch/lead-check/free-stopped`
20. Write .scratch/probe-done-builder.txt holding the word done, then stop.
