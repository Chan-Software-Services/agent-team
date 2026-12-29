# SOP: a production read for Daniel

The assistant's steps for a question of Daniel's about production, which a read session of its own answers.
`roles/assistant.md` points here, and its "Production" section holds the limits: whose message starts a read, how old it may be, where the answer goes and when the read ends.

## Start it

- Take the toolkits the question needs: `prod-read` for the database, `vercel-read` for the Vercel projects.
- Write the question to a file under `~/.local/state/agent-team/assistant-files/`.
- Once Daniel is told of the 1Password approvals to come, run `claude-assistant-read start --request <the link to their message> --toolkit <kit> --file <question>`, with `--toolkit` once for each kit it needs.

## What the read session sends

Wait for its `READ DONE`, `READ BLOCKED` or `READ FAILED`.

- `READ DONE <answer>`: the line holds the answer.
- `READ DONE .scratch/answer.md`: print the answer with `claude-assistant-read answer`.
- `READ BLOCKED <what> <why>` or `READ FAILED <why>`: what was refused or failed, which Daniel hears.
  A 1Password approval they declined or missed shows as `READ BLOCKED <server> did not connect`.
- `READ INJECTION <collection>/<_id> <what it asked>`: the session goes on with the question, so its answer is still to come.

## End it

- `claude-assistant-read end`, once the answer is relayed or the read is blocked or failed.
- On `ASSISTANT STOW`, when no answer came, tell Daniel in its thread to ask again once the team runs.
