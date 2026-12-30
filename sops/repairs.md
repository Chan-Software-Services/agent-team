# Repairs

What the team puts back on its own, by Daniel's lasting yes of 2026-12-28, and what stays theirs.

A repair goes back to a state that held before: it never sets a new value, it is checked, and it can be undone.
Daniel reads afterwards what broke and what was done.

## Machine settings: `teamd`

`teamd` reads `capacity.json` and `stack.json` in `~/.config/agent-team/` every five minutes, with the heartbeat off too, and keeps the last text that was valid, its good copy.
It puts a broken file back itself and posts what it did in `#coordinator`; no command does it, for anyone.
After Daniel answered a change with anything but a plain yes, it goes back to the settings before that change, until they settle it.
When it cannot (no good copy, a repair that failed, or two repairs in 24 hours), or when a valid file changed, it asks Daniel and writes nothing more.
Log their answer with `team answer`, unless `teamd` took it already, and do what it says at once.
Never close a question `teamd` asked about a setting with `team owe done`: after that, a file still broken gets no question, no repair and no line.
`teamd` takes the file as theirs on a plain yes to a change, or at its next change within an hour of the answer, and posts what it took; with neither, it asks again after the hour.

- The change was meant: a plain yes needs nothing more; when they said it in other words, ask them for a `yes` and log that message, not the first, since an answered question takes no second answer.
- They approved the change elsewhere, in an ask or for a script: `teamd` cannot know, so it asks all the same, and their `yes` settles it; tell them so when you make such a change.
- Go back: run the `cp` or `rm` line of the question.
- A new value: write exactly what they said.

## Services: the coordinator

First look for the flag `~/.local/state/agent-team/heartbeat-enabled` and read `~/agent-team/target/release/teamd service status`.
With no flag, Daniel turned the heartbeat off: start nothing.
(`team-timers status` cannot tell you: it calls the heartbeat not enabled also when `teamd` is down.)
With a service not installed, ask Daniel: an install is theirs, and both commands below refuse it.
Read the team home's `tasks/current.md` as well: a service with a `next` line there was started by you in the last day or two, or waits for Daniel's answer, so when it is stopped again do not start it: ask, if you have not.
`ensure` starts both services, so do not run it while one with such a line is stopped: for `teamd` alone, run `teamd service restart`.

- `team-timers health` names the `heartbeat` problem: `~/agent-team/target/release/teamd service restart`, check `team-timers status` shows a fresh run, then `team-checkpoint --force`.
- `team-timers health` says `services failing since ...` (`team-sweep` wakes you with it): `~/agent-team/target/release/teamd service ensure --no-install`, then `teamd service status`.

Before you start a service that was stopped, add its line, which needs neither service: `team-current add next - "<service>: ask Daniel before starting it again" --where "ledger <the UTC time>" --review-by <the date in 2 days>`.
When that date comes with the service up and nothing asked, `done` it.

Post one line in `#coordinator` with `team post`: what was down, what you ran, what `status` says now.
For a service that was stopped, add: "If you stopped it on purpose, stop it again within a day and I will ask before I start it. A merge of the team's own code starts it too."
Stop and ask Daniel with `team ask team` when the service has such a line and is stopped again, when your posts there show it was repaired twice in the last 24 hours for any cause, or when `status` is no better; add the line first if it has none.
Renew the line while they have not answered or want the service left stopped, and `done` it on their yes, before you start the service.
The question needs both services: when it fails, write it as your reply in your own session, which Daniel can open in Claude Code, and run `team ask team` again at each sweep finding until it goes through.
A worker runs neither command: it tells you.

## Stays Daniel's

A new value of a setting, an install, a release, anything on production, users' data, a secret, Daniel's accounts, devices and money, Claude Code's permission settings, the guards, Docker's daemon and anything else that needs `sudo`.
What is not named above as a repair is theirs too: ask.
