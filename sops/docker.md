# SOP: Docker stacks

How the team runs the Docker stacks of a project's worktrees, and how it tells its own Docker objects from everyone else's.
`team-stack` is the one way an agent starts, reaches, stops and removes a stack; `~/agent-team/bin/team-stack --help` is its exact reference.
The code checkout's `bin/` is not on a worker's `PATH`, so an agent runs it by that path.
A project's stacks are the team's to manage only when the registry gives it a `stack` block (`team project --help=full` documents its keys).

## The account's Docker

The team's stacks run on whichever daemon the account's `docker` client reaches, and `team-stack`, `team-janitor` and `team-capacity` reach it through that client.
On a host with a team account (`sops/own-user.md`), that is the team account's own Docker.

- On Linux an account that may not administer the machine has a rootless daemon of its own, so it needs no place in the `docker` group, which is root's equal.
  `~/agent-team/bin/lib/rootless-docker install` sets it up with no `sudo` and is safe to run again; its header says what it does, and it says what Daniel runs where it cannot.
  `team-bootstrap` runs it when the doctor's `docker` line names it.
- An administrator's account keeps the machine's daemon.
- On macOS the account's Docker is Docker Desktop, opened once in the account's own desktop session.
- `team-doctor`'s `docker` line says when the daemon that answers is rootless, and gives the fix when none answers.
- A rootless daemon is slower for traffic out of a container than the machine's Docker; published ports are fast.
- Its service is the user's `docker.service`: `journalctl --user -u docker.service` reads its log and `systemctl --user restart docker.service` restarts it.
- The install gives that service a drop-in, `~/.config/systemd/user/docker.service.d/agent-team.conf`, which keeps the daemon in RootlessKit's network namespace.
  Without it, a host's `dockerd` older than 29.5 does not start under the archive's scripts: its `iptables` is refused with `Permission denied`.
- `tests/rootless-docker-drill` checks such a daemon for real: run it as the account, or let `.github/workflows/rootless-docker.yml` run it on a GitHub runner.

## The labels contract

Every Docker object the team makes says whose it is, in labels under `io.github.chanjdaniel.team.`:

| Key | Value | Set by |
| - | - | - |
| `owner` | `agent-team`, or empty: not the team's | `team-stack`; a planner's, builder's or reviewer's session environment, from its launch, for a project with a `stack` block; a gate run (Conventioner's `nm-test.sh`) only when `TEAM_TASK` is in its environment; the `prod-mongo` toolkit always |
| `task` | `T<n>`, or empty | `team-stack`, from the ledger; a session's environment, its task (never the ticket); a gate run passes `TEAM_TASK` through; the `prod-mongo` toolkit from `AGENT_TEAM_TASK`, when set |
| `kind` | `dev`, `e2e`, `gate` or `drill` | `team-stack` (`dev`, or `e2e` for an extra instance); a session's environment `dev`; a gate run always `gate`; the `prod-mongo` toolkit always `drill` |
| `toolkit` | `prod-mongo`, or empty | the `prod-mongo` toolkit, on every object it makes |
| `worktree` | the worktree's absolute path | `team-stack`; a session's environment, the worktree's root as the repository's record names it, which is what `team-stack` labels a new stack with; a gate run its repository root; the `prod-mongo` toolkit leaves it empty |
| `expires` | ISO 8601 UTC time after which the reaper and the sweep may remove a gate stack, or empty | a gate run: its start plus 2 hours; the `prod-mongo` toolkit: its start plus 1 hour; `team-stack` and a session's environment leave it empty |

- The labels are on every container, named volume and network of a stack, and fixed for the object's life: a named volume keeps the labels it was created with even when a later `up` passes others.
  So a stack of another task is removed before a new task's starts, never relabelled.
- Compose hashes labels into its config, so a call with other label values recreates containers and networks and can leave the stack half stopped: every call for an existing stack passes the labels read back from its containers, never recomputed ones.
- Images carry no ownership labels: the shared images are known by repository name, the `stack` block's `images`.
- The `prod-mongo` toolkit's throwaway MongoDB (`toolkits/prod-mongo/`, its restore drill) is a lone container, no Compose project's, named `prod-mongo-drill-<12 hex>`, labelled `owner=agent-team`, `kind=drill`, `toolkit=prod-mongo` and `expires`.
  Its migration rehearsal makes, under the same labels, a throwaway named `prod-mongo-rehearsal-<12 hex>`, an `--internal` network of that name, one container per run of a migration (`<that name>-dry-run-<n>` and `<that name>-run-<n>`) and the image `agent-team-rehearsal:<12 hex of the commit>`.
- Anonymous volumes carry no Compose labels, only Docker's own `com.docker.volume.anonymous`.
  Each Conventioner stack makes two: the frontend's `/app/node_modules` (about 210 MB) and MongoDB's `/data/configdb` (empty).

## The owner classes

`team-stack ls` sorts every object into one class, from its own labels and its Compose project (Docker's `com.docker.compose.project` label):

- **gate**: `kind=gate`, whatever its `owner` (a gate run from a shell with `team-stack env`'s exports is labelled `owner=agent-team` too); or, with no team label set to a value, a Compose project that Compose started inside the gate's worktrees, `~/.no-mistakes/worktrees/` (any of its containers' `com.docker.compose.project.working_dir` there or below it), or whose name matches a project's `legacy_gate` (gate runs from before the labels).
  So a stack started inside a gate worktree outside `nm-test.sh`, by hand or by the gate's test agent, with every team label empty, is the gate's: the sweep removes it once that worktree is gone, and the reaper once its newest object is over 2 hours old; an unlabelled stack anywhere else stays unowned.
- **team**: `owner=agent-team`, and not `kind=gate`; the `prod-mongo` toolkit's `kind=drill` objects are of this class.
- **unowned**: everything else, Daniel's primary stack and stacks started by hand included.
  A slot stack started with `th-compose.sh up` and no `TEAM_*` variables has every team label empty, so it is unowned.
  A planner's, builder's or reviewer's shells carry `TEAM_OWNER`, `TEAM_TASK`, `TEAM_KIND` and `TEAM_WORKTREE` from their launch (`team-worker`, for a project with a `stack` block, on any task but T0), so a wrapper call made by hand from one of them renders the labels `team-stack up` gave and recreates nothing; only a shell that lacks them, a process that clears them or a session launched before they were added makes an unlabelled stack.
  Such a stack in a worktree of an open task is that task's to take down, the one exception to "never touched" below.
- **anonymous**: an anonymous volume no container mounts; one a container mounts takes that container's class.
- Images: **team** when the repository is in a project's `images`, **legacy** when it matches a `legacy_images` pattern, else **unowned**.

Only team objects are ever started, stopped or removed by `team-stack`, but for one case: a worktree's own unlabelled stack, which is its open task's to take down ("Running a worktree's stack").
Gate objects are the gate's own and the reaper's backstop; every other unowned one is listed, never touched.

## The wrapper contract

The project's compose wrapper, the `stack` block's `compose`, is the one seam on the project's side: `team-stack` never computes a project name, a port or a label value the wrapper owns, and reads them back from the wrapper or from Docker.
Conventioner's `scripts/th-compose.sh` meets it, and `tests/fixtures/stack/compose.sh` is the smallest wrapper that does.
The wrapper:

- is run as `<worktree>/<compose> <compose arguments>` with `TH_DIR=<worktree>`, from the worktree, and resolves the worktree's own stack (Conventioner: the treehouse slot's project `conventioner-<slot>` and its fixed ports), unless the caller sets `COMPOSE_PROJECT_NAME` with `TH_PORTS=auto`, which names another project whose ports Docker assigns;
- passes every other argument to `docker compose` with its files, so `config --format json`, `up --no-start`, `up -d --wait`, `logs`, `stop` and `down` work through it;
- answers `ports` with `export COMPOSE_PROJECT_NAME=...` and one `export TH_<SERVICE>_PORT=...` line per running service, and exits 1 when the stack is not running;
- turns the environment variables `TEAM_OWNER`, `TEAM_TASK`, `TEAM_KIND`, `TEAM_WORKTREE` and `TEAM_EXPIRES` into the labels of every service, named volume and network, each empty when its variable is unset;
- creates each bind mount's host directory before `up` and runs every service that writes into a bind mount as the calling user, since Docker creates a missing source directory as root and a service running as root writes root-owned files into the worktree, which no session can remove without `sudo` (T3's `node_modules`, T21's and T24's gate worktrees).

The `stack` block's `seed` command, which `team-stack` runs from the worktree with `env`'s exports, finds the stack running and never starts one: when the stack is not up, it refuses and exits non-zero, so only `team-stack up` starts a stack, labelled and admitted.
It may run again on a stack that holds data, a half-seeded one included: `team-stack seed` runs it whenever asked, and `up` runs it again on a stack whose seed is owed, after a seed that failed or never finished ("The stack record").
Conventioner's seed command, `scripts/seed_fixture.sh`, does not meet this yet: run by hand after an `up` refused for room on 2026-11-01, it started slot 8's stack itself, with no team labels, which `team-stack` then refused to start or remove.

A caller clears its own stack identity (`COMPOSE_PROJECT_NAME`, `TH_PORTS` and every `TH_*_PORT`) before calling the wrapper and sets only what it means, so a shell that once exported another stack's never redirects a call.

## Running a worktree's stack

An agent starts, reaches, stops and removes its stack with `~/agent-team/bin/team-stack`, never with `docker compose up`, the wrapper's `up` or `docker run`.

- `~/agent-team/bin/team-stack up` starts the worktree's stack once the machine has room for it ("Admission"), labelled with its task, and seeds a new database, or one whose seed is owed ("The stack record").
- `eval "$(~/agent-team/bin/team-stack env)"` exports what reaches it: `COMPOSE_PROJECT_NAME`, a `TH_<SERVICE>_PORT` per service (the wrapper's `ports`) and the stack's five `TEAM_*` labels, so the seed, Playwright, `mongosh` and a hand-run wrapper call reach the same stack without changing its labels.
  When the stack's seed is not done, it first warns on stderr ("The stack record"), its stdout the same, so the `eval` still works and the warning shows in the caller's output.
- `~/agent-team/bin/team-stack seed` runs the project's seed command again, from the worktree, with those exports, and records how it ended.
- `~/agent-team/bin/team-stack stop` stops its containers and keeps its data; the next `up` starts them again and does not seed, unless its seed is owed.
- `~/agent-team/bin/team-stack down` saves its logs and removes it, leaving no container, volume (named or anonymous) or network of it, but for a network it leaves to the sweep while a heavy run holds the machine ("Network changes and the heavy-run lock").

Each acts on the worktree it is run in (or `--worktree <path>`), resolved the same way:

- **The worktree** must be a linked worktree: in a primary checkout, whose stack is Daniel's primary stack, every subcommand refuses.
- **The project** is the registered one whose primary checkout the worktree belongs to, and it must have a `stack` block.
- **The stack** is the one the wrapper resolves for the worktree, named by its `config --format json`: the containers, volumes and networks Docker labels with that Compose project.
  A stack with any object that is not of class team is refused by every subcommand, naming its class: removing it is Daniel's or the coordinator's call, but for the worktree's own unlabelled stack below.
- **The task**, for `up` only, is the open task whose ledger worktree (opened or added, not returned) is this one, however either is spelled; `--task T<n>` names one when the ledger gives the worktree to none, and must agree with it when it does.

A worktree's own stack that was started outside `team-stack` (a session without the `TEAM_*` variables, or Compose recreating containers with the labels dropped) is the open task's to take down, since nothing else would: the next `up` and `down` need no word from Daniel or the coordinator.
It is one only when all of these hold:

- the ledger gives the worktree to exactly one open task (a returned slot's stack is refused as any unowned one);
- the stack is the Compose project the wrapper names for the worktree, or for its instance;
- every container's `com.docker.compose.project.working_dir` names the worktree, so a stack another directory started is refused;
- at least one object has no team label, and each other is of class team with that task: an object of another owner or task, or of class gate, keeps the stack refused.

`down` and `up` then say on stderr that it was started outside `team-stack` and name how many of its objects lack the labels, and take it down as `down` does, its logs saved as `stack-logs/<task>-<project>-<service>.log` by `up`; `up` then starts a fresh stack, seeded, labelled with the task, so its data is lost.
`env`, `seed` and `stop` refuse it, naming `down` and `up` as the ways out.
`ls`, `sweep` and `reap` class and treat it as before.
`team-close` runs `down`, so a close takes the worktree's own unlabelled stack down with the rest of its stacks; an instance with no team label left on any object is not found, and stays.

Every stack starts fresh for its task:

- A team stack of another task in the worktree's slot is taken down first, exactly as `down` does, its logs saved as `stack-logs/<old task>-<project>-<service>.log`, so the new task gets an empty database and volumes carrying its own labels.
- A new stack gets `TEAM_OWNER=agent-team`, its task, `TEAM_KIND=dev`, the worktree's path and an empty `TEAM_EXPIRES`; an existing one of the same task is always called with the labels read back from its containers.
- The seed runs when the stack is new and none of its named volumes was there before, or when the stack's record says its seed is owed, and never with `up --no-seed`.

`down` saves the last 1 MiB of each `log_services` service's log to `<worktree>/<task_dir>/stack-logs/<project>-<service>.log`, for the builder while the task is open.
`team-close`'s archive leaves `stack-logs/` out (`archive_left_out` in `bin/lib/team.sh`), so the logs never reach the records and go when the worktree is returned.
It then runs `docker compose -p <project> down -v --remove-orphans` with the heavy-run lock held, or, while a heavy run holds it, removes the stack's containers and named volumes and leaves its networks ("Network changes and the heavy-run lock"), removes any anonymous volume the stack's containers mounted that is still there, and fails naming each object of the stack left, its left networks aside.
With no stack, `stop` and `down` say so and exit 0; `env` and `seed` refuse.

Exit codes: 0 done, 1 refused or failed (with the reason), 2 a malformed command line, 75 try again later (no room for the stack, or `team-capacity`'s lock still held, see "Admission"; or a heavy run still holding the heavy-run lock when a new stack's network was to be made).

## Network changes and the heavy-run lock

Making a stack's Docker network gives the host a new bridge with an IPv4 address, and removing it deletes that address.
Chromium takes any address that comes or goes on the host for a network change, and fails every request it has in flight with `net::ERR_NETWORK_CHANGED`, those to `127.0.0.1` included, so a stack brought up or taken down in one worktree failed an end-to-end run in another (T505's reproduction, about one address change in 15 failing a load; T501's run of 2026-11-20).
Since the host's `net.ipv6.conf.default.addr_gen_mode = 1` (2026-11-14), a container starting or stopping changes no address: its veth gets none, so `stop`, a stopped stack's `up` and the sweep's stop are harmless.

So each `team-stack` step that makes or removes a network holds the machine's heavy-run lock, `~/.local/state/agent-team/heavy.lock` (`bin/team-heavy`), for as long as it takes, and no other step takes it, but for what comes with one (the pull or build of a missing image that `up --no-start` makes first, the first room check of an `up` that did not have to wait for the admission lock, and its admission when that check finds room, and the rest of `up`'s takedown of another task's stack or of the worktree's own unlabelled one: its log saving, the release of its admission, and the removal of its anonymous volumes and its record):

- A heavy run holds the lock for its whole run: `team-heavy run`, which a builder's local end-to-end run goes through (its project's `changed_tests` says so), and Conventioner's gate, whose `nm-test.sh` holds it from just before its stack starts until its teardown is done.
  Under a heavy run (`TEAM_HEAVY_HELD` set) the run holds it already, so `team-stack` takes nothing.
- `up` of a stack whose network is to be made (a new stack, one of another task taken down first, one whose network Docker lacks) waits for the lock up to `wait_minutes` ("Admission"), saying once on stderr for whom, then exits 75 naming the holder.
  It waits before its admission, holding no admission lock, so no other `up` and no `reap --apply` waits behind it.
  With the lock a stack that is not running is admitted at once, the lock still held, when there is room and no other `up` or `reap --apply` holds the admission lock, so a heavy run queued for the lock behind it starts only after its network is made.
  An admission that has to wait, for room or for the admission lock (another `up`'s or `reap --apply`'s), lets the heavy-run lock go first, and, once admitted, takes it again at once; a heavy run that took it in between sends it back to the wait, its admission released, within the same `wait_minutes`.
  So no `up` waits for one of the two locks, or for room, while it holds the other, but for up to 5 seconds for the heavy-run lock while only a reader's shared lock holds it.
  With the lock it runs the wrapper's `up --no-start` (networks, volumes and containers made, none started), lets the lock go, and then runs `up -d --wait`, so the lock is never held through a stack's health checks.
  `up --no-start` also pulls or builds a service's image that is missing, so a stack whose image is missing holds the lock through that pull or build (Conventioner's wrapper builds, on any `up`, an image whose tag no image has yet, as after a dependency change), and a heavy run starting meanwhile waits for it.
- `down`, and every other takedown (an instance's, the reaper's and the sweep's of a stack), takes the lock when it is free, or within 5 seconds while only a reader's shared lock holds it, as `team-heavy` waits, and runs `compose down`; `up`'s takedown of another task's stack, or of the worktree's own unlabelled one, waits for the lock as `up` does before a network is made, and `up` keeps the lock from that takedown until the new stack's network is made, admitted as above, so a heavy run queued behind it does not start between the two; when the new stack has no network of its own to make, it lets the lock go before its admission.
  While a heavy run holds it, it removes the stack's containers (`docker rm --force --volumes`) and named volumes now and leaves its networks, saying so on stderr, and lists each in `~/.local/state/agent-team/stacks/networks-left.json` (`{project, name, at}`, written under `records.lock`), so `team-close` never waits on a heavy run.
- `team-stack sweep` removes each listed network once no container in any state uses it, with the lock held, one line each in its output and `sweep.log`, for example `2026-11-24T10:00:00Z removed network conventioner-3_conventioner_network of conventioner-3: no container uses it`; one gone, or that the stack's next `up` took up again, leaves the list; while a heavy run holds the lock it removes none and says nothing, and the next sweep tries again.
- `reap --apply` removes a network (the team network rule) only with the lock; while a heavy run holds it, it prints `left network <name> (<class>): <why>; a heavy run holds the heavy-run lock (<holder>), so a later reap --apply removes it once the run ends`, neither a removal nor a failure.
- While `team-stack` holds the lock, its holder line is `team-stack <subcommand> (pid <pid>, <Compose project>) since <time>` (`networks` for the sweep's and the reaper's network removals), which `team-heavy status` prints and which is not `team-heavy`'s own form, so `team-heavy stop` never takes its pid for a run's.

CI is spared all of this: a CI runner starts no stack while its Playwright runs, and none of its runs ever failed so (T322's count of 20 runs), so nothing changes there.

## The stack record

Each team stack has one record of what Docker cannot tell, `~/.local/state/agent-team/stacks/<Compose project>.json`: `{"schema": "team-stack/1", "seed": {...}, "admission": {...}, "last_busy": ..., "walk": ...}`, each key optional.
Running and stopped stay Docker's, and ownership stays in the labels.

- The seed's `state` is `pending`, `running`, `done`, `failed` or `skipped`, with `at`, when it took that state (UTC), and `commit`, the worktree's `HEAD` when the seed started (null when git cannot say, and for `pending` and `skipped`).
  A `running` seed also has `pid`, the `team-stack` running it, and a `failed` one `exit`, the seed command's status.
- `admission` is `{id, at}`, the admission the stack was started on ("Admission"), and when it was made.
- `walk` is the start of the walk the sweep last kept the stack up for ("Stopping idle stacks"), so it says so once per walk.
- A record with no `seed` (every file from before the record), a missing one for a stack that exists, and a file that is not a JSON object read as `unknown`, and are left alone, so a stack that holds Daniel's or a builder's data is never seeded on a guess.
- Only `team-stack` writes it, each write under an exclusive `flock` on `~/.local/state/agent-team/stacks/records.lock`, a temporary file moved into place, so the sweep's `last_busy` and an `up`'s seed never overwrite each other.

How the seed moves:

- An `up` of a new stack writes its record new before its `up -d --wait`: `pending`, or `skipped` with `--no-seed`.
  So an `up -d --wait` that fails, or an `up` killed before its seed, leaves the seed owed.
- The seed command starting (in `up` or `seed`) makes it `running`; exiting 0 makes it `done`, and non-zero `failed`, with the message "the seed command <seed> failed (exit <n>) for <name>; the next team-stack up or team-stack seed seeds it again".
- The seed is owed when it is `pending`, `failed`, or `running` with a `pid` that `ps -o args= -p <pid>` does not show as a `team-stack` (a pid since reused by another process included).
  An `up` without `--no-seed` of an existing stack whose seed is owed seeds it again and says why: "seeded again: its seed, owed since <at>, never ran", "... its seed failed at <at> (exit <n>)" or "... its seed, started at <at>, never finished".
  Two `up`s never seed one stack at once: each moves the record to `running` only while it is still the seed it read.
- An `up` leaves a seed a live `team-stack` is running ("not seeded: its seed is running in team-stack <pid>"), one that is `done` or `unknown` ("not seeded: its database was there"), and one that is `skipped`, which only `team-stack seed` seeds ("not seeded: it was started with --no-seed at <at> and never seeded; team-stack seed seeds it").
- `up --no-seed` never seeds, and on an owed stack says what is owed: "not seeded: --no-seed, though <the owed words>; team-stack seed seeds it".
- `stop`, the sweep's stop and `team-level`'s stop leave the seed as it is; `down`, the reaper's and the sweep's removal and `up`'s takedown of another task's stack remove it.

`env` warns when the seed is not done, one line on stderr before its exports: "team-stack: warning: <name> is not seeded: <the owed words, or 'it was started with --no-seed at <at> and never seeded'>; team-stack seed seeds it", or "...: its seed is running in team-stack <pid>"; `done` and `unknown` print nothing.

## Instances: more stacks of one worktree

An instance is an extra stack of the worktree, with its own database and ports, for end-to-end runs in parallel (Playwright shards) or a browser-driving agent that must not share the worktree's stack.

- `~/agent-team/bin/team-stack up --instance <name>` starts the Compose project `<stack>-<name>` (`conventioner-3-shard1` in slot 3), with `TEAM_KIND=e2e`, the worktree's task, and ports Docker assigns on `127.0.0.1` (`TH_PORTS=auto` with that `COMPOSE_PROJECT_NAME`); it is admitted to the budget like any stack, each instance reserving its own `mem_limit`s, and seeded as any new stack is.
- `env`, `seed`, `stop` and `down` take `--instance <name>` too, and every wrapper call for an instance passes its project and `TH_PORTS=auto`.
  `env --instance` also exports `TH_PORTS=auto`, so a hand-run wrapper call after its `eval` reaches the instance with the ports it started with, never the slot's fixed ones (which would recreate its containers).
- `down` without `--instance` takes down the worktree's instances first (team stacks whose project is `<stack>-<anything>` and whose `worktree` label is the worktree), then its own stack, so `team-close` removes them with it.
- A name is `[a-z0-9][a-z0-9_-]*`, Compose's rule for a project name; any other is exit 2.

N shards against N instances, each shard in a subshell of its own so its exports reach only its run, and each with its own output directories, which Playwright would otherwise clear and overwrite under the other shard:

```bash
team_stack=~/agent-team/bin/team-stack n=2 status=0
for i in $(seq "$n"); do "$team_stack" up --instance "shard$i" || exit; done
pids=()
for i in $(seq "$n"); do
  (eval "$("$team_stack" env --instance "shard$i")" && cd front-end &&
    PLAYWRIGHT_HTML_OUTPUT_DIR="playwright-report/shard$i" npx playwright test --shard="$i/$n" --output="test-results/shard$i") &
  pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
for i in $(seq "$n"); do "$team_stack" down --instance "shard$i"; done
exit "$status"
```

On `up`'s exit 75, `down --instance` the ones already up and report `paused` with `why` its reason line, as for any stack.
A browser-driving agent gets its own the same way: `~/agent-team/bin/team-stack up --instance browser`, then `eval "$(~/agent-team/bin/team-stack env --instance browser)"`, open `http://127.0.0.1:$TH_FRONTEND_PORT` (`127.0.0.1`, not `localhost`: on macOS another process's IPv6 listener can hold the same port), and `~/agent-team/bin/team-stack down --instance browser` when done.

## Admission

`team-stack up` starts a stack that is not running only when the machine has room for it, so the team's stacks never outgrow the level's budget (`sops/resources.md`, "Admission").

- It holds an exclusive lock, `~/.local/state/agent-team/stacks.lock`, from its first check until the wrapper's `up -d --wait` returns, so two racing `up` calls for the last room start exactly one stack.
- A stack already running is admitted without a check; a stopped one is counted as new.
- Both checks must hold, in this order:
  - **disk**: the free space of the file system holding Docker's root (`docker info`'s `DockerRootDir`, measured with `df`; on macOS the home directory's, below) at least `disk_floor_gb` GB, `team-stack`'s own;
  - **budget**: this checkout's `team-capacity admit --kind stack:<registered project> --task T<n>` admits it to the level's memory budget beside what the team's work reserves, given the sum of the stack's `mem_limit`s (`--seed-bytes`; a Conventioner stack is about 2.75 GiB) for a stack it has no estimate of yet: 0 admits, 75 refuses with its reason, anything else fails `up`.
    With `base_cores` set, the CPU allowance must hold the stack too, and none is admitted while the host limits the machine (`sops/resources.md`, "Admission").
  A disk short of room never asks `team-capacity`, so no admission is kept for a stack that does not start.
- The admission's id is `admit`'s first line, and `up` releases it (`team-capacity release <id>`) on every exit before the wrapper's `up -d --wait` has returned 0, a TERM included, so a stack that fails to start frees its room at once; only a KILL leaves it to its 10 minutes.
  Once the stack runs, the id is written to its record as `admission` ("The stack record"), so a seed that fails afterwards leaves it reserved for the running stack.
- `stop` (`team-level`'s stop of an idle stack included, which runs it) and `down` release the admission the record names, so a stack stopped or removed within its 10 minutes frees its room at once; so do the reaper's removal of a team stack, `up`'s takedown of another task's stack and the takedown of instances.
  `stop` then takes `admission` out of the record.
  A release that fails is one line on stderr, "team-stack: warning: could not release admission <id>: <reason>; it ends 10 minutes after it was made", and the stop or down goes on.
  The sweep's stop releases nothing, since it stops only a stack idle for `idle_minutes`, long past its admission's 10 minutes.
- With no room, `up` says once on stderr that it waits and why, re-checks every 30 seconds (letting go of the lock between checks) up to `wait_minutes` from that first refusal, and then exits 75 naming the failing check with its numbers, for example `team-stack: no room for conventioner-1: stack:conventioner at minor (30%): 8.9 GiB of 9.2 GiB reserved, a stack of conventioner needs 2.8 GiB; room comes when the team's work shrinks or the level rises`, or `team-stack: no room for conventioner-1: stack:conventioner: the team is at level none: nothing starts; room comes when Daniel raises the level`.
  An admission check that meets `team-capacity`'s `capacity.lock` still held after 2 minutes is waited on the same way, and that exit 75 then reads `team-stack: no room for conventioner-1: team-capacity: another admission still holds ~/.local/state/agent-team/capacity.lock after 2 minutes`.
  So is one that held that lock past its own 30 second bound, with that line of `team-capacity`'s in the same place.
  An agent that gets 75 reports `paused` with that line rather than fighting for room.
- Gate runs never call `team-stack`, so they are never held back; a running gate stack is reserved in the budget all the same, and their own turn-taking is Conventioner's end-to-end lock.
- Each wait that ends, admitted or not, a refusal with `wait_minutes` 0 included, adds one line to `~/.local/state/agent-team/stacks/waits.jsonl`: `{start, end, project, task, admitted, reasons}`, the reasons being the last refusal's; the janitor reads it.

A broken or changed `stack.json` is `teamd`'s to put back or ask about: `sops/repairs.md`.
The machine's settings live in `~/.config/agent-team/stack.json`, a JSON object whose keys are all optional:

| Key | Default | What it sets |
| - | - | - |
| `disk_floor_gb` | 30 | the GB left free on Docker's file system |
| `wait_minutes` | 15 | how long `up` waits for room; 0 does not wait |
| `idle_minutes` | 30 | how long a team stack may go without a busy session before the sweep stops it |
| `gate_idle_minutes` | 30 | how long the stored readings must show a running gate stack with no process in use before the sweep removes it |
| `heartbeat_sweep` | true | whether the heartbeat runs the sweep |
| `heartbeat_janitor` | false | whether the heartbeat runs the janitor |

A file that is not one JSON object, a key of the wrong type or an unknown key is refused with the reason (exit 1), so a typo never silently keeps a default.
`stack_cap` and `memory_floor_gib`, the cap on running Compose projects and the memory floor that admitted a stack before the level's budget did, are still accepted, and nothing reads them; `team-doctor`'s `stack memory` line warns while `stack.json` sets either.

On macOS, Docker runs in Docker Desktop's VM, whose disk image lives on the file system holding the home directory (`~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw`, on the same file system on Daniel's laptop, 2026-10-25), so that is the disk measured.
`team-doctor`'s `stack memory` line warns when, with nothing else running, full's memory budget is less than a registered project's stack's `mem_limit`s, so `team-capacity` would never admit it.

## Stopping idle stacks

`team-stack sweep` removes the stacks that are over and the gate stacks no gate run is using, and stops the team stacks nobody is using, so a finished gate run's or task's stack, or a crashed or finished worker's, does not hold memory for hours.
The heartbeat runs it every 5 minutes unless `stack.json` sets `heartbeat_sweep` to `false` ("The heartbeat's steps"); anyone may run it by hand.

First it removes the networks a takedown left while a heavy run held the heavy-run lock, once the lock is free ("Network changes and the heavy-run lock").
Then, whether or not a team stack runs and before it reads the session list, it removes each leftover stack, running or stopped:

- A gate stack whose worktree is gone, at once.
  Its worktrees are the directories its `worktree` labels name and, for a container with no such label, the one Compose started it in (`com.docker.compose.project.working_dir`), so a stack with every team label empty goes too.
  It is gone only when every one of them is.
- A gate stack past its `expires`.
- A team stack whose tasks are all closed or whose worktrees are all gone, by the reaper's one rule and one removal ("Removing what is left behind"), its logs saved.

It never takes a gate stack for its age alone (the reaper's 2 hours), and no image, volume or network that is part of no stack.
It holds the admission lock while it removes, so no `up` starts a stack under it; while an `up` or a `reap --apply` holds that lock it removes no leftover, and the next sweep does.
Before each removal it reads the stack again and leaves it when its class or the reason has changed.
A stack with no container and no volume left is networks only, which go only with the heavy-run lock, so it waits, saying nothing, while a heavy run holds that.
Each removal is one line, printed and added to `~/.local/state/agent-team/stacks/sweep.log`, which says why, for example `2026-11-11T10:00:00Z removed gate stack nmtest-1895520: its worktree /home/daniel/.no-mistakes/worktrees/01KQ3V2M8Z/Conventioner is gone, its test data removed` or `2026-11-11T10:00:00Z removed team stack conventioner-4: its task T5 is closed, its logs in <directory>`.

Then it removes each idle gate stack:

- It looks only at running gate stacks: every container of the Compose project of class gate, one running.
- It judges one by the stored readings of the machine (`~/.local/state/agent-team/capacity/readings.jsonl`, which the heartbeat's capacity step writes each run, right before its level and stacks steps), each of which says whether a process works in each running gate stack (`in_use`, "Readings" in `sops/resources.md`).
  A missing or unreadable file is no readings.
- A gate stack is idle since the earliest reading of the unbroken run of latest readings that each hold it with `in_use` false, each at most 10 minutes after the one before, so a reading that lacks it (Docker did not answer, the stack was stopped) or shows it in use restarts the count, and one the newest reading shows in use is never removed.
  A gap of more than 10 minutes with no reading (the heartbeat off, the machine asleep, a handoff) restarts the count too, so idleness is never counted across time nothing was read in.
- `in_use` sees only processes working in the gate run's worktree, so a gate step that runs none there (a long wait on GitHub's checks, say) reads as idle, and a step quiet for longer than `gate_idle_minutes` loses its stack while the run goes on.
  Whether the gate needs its stack after such a step is the gate's behaviour, which the team has not checked, so the 30 minutes are a guess at the gate's longest quiet step: lengthen `gate_idle_minutes` on a machine where a gate run loses its stack that way.
- When no reading is from the last 10 minutes, it removes nothing and says nothing, so a heartbeat that has not read the machine for a while never acts on old evidence.
- Idle for at least `gate_idle_minutes` ("Admission" has the settings), it is removed as the reaper removes a gate stack (`docker compose -p <project> down -v --remove-orphans`, then its anonymous volumes, no logs), and one line is printed and added to `~/.local/state/agent-team/stacks/sweep.log`, for example `2026-11-11T10:00:00Z removed gate stack nmtest-1895520: no process in use in it since 2026-11-11T09:30:00Z (gate_idle_minutes 30), its test data removed`.
- The daily reap's gate rule ("Removing what is left behind") still removes by age the gate stacks the sweep does not take, those whose worktree stands and that have no `expires`: a stopped one, or one the readings never saw idle.

Then it stops each idle team stack:

- It looks only at running team stacks: every container of the Compose project of class team, so gate and unowned stacks, and a project whose containers mix them with team ones, are never stopped; only containers count, so a team project holding an unowned volume is stopped, which keeps every object.
- A stack is busy while a live session (`claude agents --json`, interactive sessions included) with `status` `busy` has its `cwd` in the stack's `worktree` label or below it: the `cwd` or one of its parents names the same directory as the label, however either is spelled (a symlink, or another case on a case-insensitive filesystem), so a sibling path sharing the prefix (`shop-1-2` for `shop-1`) is not inside it.
- For a busy stack it writes the time to its record ("The stack record") as `last_busy`, keeping the rest, since the session list keeps no last-activity time.
- A stack is busy too while its task's walk counts, since a person clicking in Chrome makes no session busy (T191's stack was stopped during its walk): `team-ui T<n> --walk` has it on, and the latest of its start and its `walk-message` events is at most 4 hours old (`walk_holds` in `bin/lib/ledger.jq`).
  `team-thread wait` logs a `walk-message` for an interview walk, and `team-ui --capture --note-file` for a walk in the task's own thread; a message of Daniel's reaching neither does not reset the clock.
  The record then also holds the walk's start as `walk`, and for each walk one line is printed and added to `sweep.log`, for example `2026-10-25T10:00:00Z kept conventioner-2 of T7 in /home/daniel/.treehouse/Conventioner-d4c77a/2/Conventioner: its walk is on since 2026-10-25T09:40:00Z, which counts as busy`.
  Past the 4 hours the walk no longer counts, so the stack idles from its last sweep as any other, and `team-sweep`'s `walk-stale` finding names the walk for the coordinator to ask Daniel about.
- A stack that is not busy is idle since its `last_busy` or its running containers' latest start, whichever is later, so one never seen busy counts from its start and one started again after its last busy time counts from that start; a missing or unreadable record is never seen busy.
- Idle for more than `idle_minutes` ("Admission" has the settings), it is stopped with `docker compose -p <project> stop`, its data kept, and one line is printed and added to `~/.local/state/agent-team/stacks/sweep.log`, for example `2026-10-25T10:00:00Z stopped conventioner-2 of T7 in /home/daniel/.treehouse/Conventioner-d4c77a/2/Conventioner: last busy at 2026-10-25T09:20:00Z (idle_minutes 30), its data kept`.
  `~/agent-team/bin/team-stack up` starts it again with its data, without seeding unless its seed is owed.
- Docker not answering means there is nothing to sweep: it says so on stderr and exits 0, so the heartbeat logs nothing for it; a session list that cannot be read exits 1 and stops nothing; a stack's or a network's removal or a stop that fails is named on stderr, the other stacks are still swept, and it exits 1.
- Unowned stacks are never touched.
- `down` removes the stack's record with the stack.
- Instances (`--instance`) are team stacks labelled with their worktree, so they are swept the same way, but for the walk: no walk runs on one, so only a `dev` stack is held.

## Removing what is left behind

`team-stack reap` removes the Docker objects the team's work leaves behind, by the rules below and nothing else.
The janitor runs it daily with `--apply` ("The daily report and its alerts") once Daniel turns `heartbeat_janitor` on; anyone may run its dry run by hand at any time, since it only reads.
The sweep takes the leftover stacks of its first two rules within minutes ("Stopping idle stacks").

| What | Rule | Action |
| - | - | - |
| team stack: a Compose project all of whose containers, volumes and networks are of class team | its tasks are all closed in the ledger, or its worktrees are all gone | logs saved, then removed as `down` removes it |
| gate stack: one all of whose objects are of class gate | its worktree is gone; or past its `expires`; or, with no `expires`, its newest object created more than 2 hours ago | `docker compose -p <project> down -v --remove-orphans`, then its anonymous volumes as `down` removes them; no logs |
| shared image (a repository in a project's `images`) | no container uses it, created more than 7 days ago, and not among the 2 newest of its repository | `docker image rm <repository>:<tag>` |
| legacy image (matching `legacy_images`) | `--legacy` only, and no container uses it | `docker image rm <repository>:<tag>` |
| dangling image | no container uses it, created more than 24 hours ago | `docker image rm <id>` |
| unattached anonymous volume | no container mounts it, created more than 24 hours ago | `docker volume rm` |
| team-labelled named volume or network | no container uses it, and it is no part of a stack removed above | `docker volume rm`, `docker network rm` |
| everything else | never | listed as kept, with its size and age |

- The `prod-mongo` toolkit's objects (`toolkit=prod-mongo`) are the toolkit's own to remove.
  The reaper never removes a team container of no stack, and lists it nowhere, since it lists as kept only what is not the team's; it removes such a network once no container uses it (the team network rule), and an image is of its repository's class, as every image is.
  The toolkit removes its own: a drill's throwaway, and a rehearsal's containers, network and image, at the run's end, on an error and on SIGINT, SIGTERM and SIGHUP; a drill or rehearsal its server stops past its bound is removed by the server, by id; a rehearsal's build cache and the base image its build pulled stay, holding no data, since nothing here prunes; and each drill and rehearsal first removes, by id, every container, network and image labelled `toolkit=prod-mongo` whose `expires` has passed, naming each in its answer.
  A throwaway whose maker was killed with SIGKILL ends itself: its command is the image's entrypoint under `timeout 3600`, and `--rm` removes it then.
- It never runs `docker system prune`, `docker volume prune`, `docker image prune`, `docker network prune`, `docker builder prune` or `docker container prune`: every removal names its object, so this table is the whole of what it can do, and a test checks that `bin/team-stack` holds none of them.
- "No container uses it" counts containers in every state: a stopped container is on no network's list of containers, but its own settings still name its networks, and Docker would remove such a network under it.
- A team stack's logs, the last 1 MiB of each service's, go to its worktree's task directory as `stack-logs/<task>-<project>-<service>.log` for the project's `log_services` while the worktree is still a project's linked worktree, and otherwise to `~/.local/state/agent-team/stacks/logs/<project>-<local date>/`, for every service it has, since no `stack` block can be found for a worktree that is gone.
- A worktree is gone when its directory is not there under a directory this account can search, so another account's worktree is never taken for a removed one.
- A live gate run's worktree stands, and its stack is past `expires` only 2 hours after its start, longer than any gate run takes (its end-to-end lock waits at most 45 minutes), so neither the reaper nor the sweep races a live run.
- Without `--apply` (or with `--dry-run`, the default) it only reads, and prints `would remove <type> <name> (<class>, <size>): <why the rule matches>` for each action.
  With `--apply` it holds the admission lock (`~/.local/state/agent-team/stacks.lock`) while it reads and removes, so no `up` starts a stack under it, and prints `removed ...` for each removal, a team stack's line ending with where its logs went, or `already gone ...` for an object that went before its turn, or `left network ...` for a network while a heavy run holds the heavy-run lock ("Network changes and the heavy-run lock").
- Then it prints `kept <type> <name> (<class>, <size>, <age> old)` for every object no rule matched that is not the team's (stacks, containers of no stack, volumes, images, and networks but Docker's own `bridge`, `host` and `none`), Daniel's primary stack and its volumes always among them, and one summary line with the totals by rule.
  A stack's size is its volumes'; a network has none, and a container of no stack shows none, since Docker gives a container's size only to a slower `docker ps --size`.
- A tagged image is removed by `<repository>:<tag>`, a dangling one by its id, and a network by its id, since Docker lets two networks share a name; the 2 newest of a repository are its 2 newest images, every tag of either kept.
- A removal that fails is named on stderr with Docker's reason, the others still happen, and it exits 1; Docker not answering is exit 1 too.
- Before a stack's removal it reads the stack again and removes it only when every object is still of the class the rule matched.

## The daily report and its alerts

`~/agent-team/bin/team-janitor` runs `team-stack reap --apply`, then writes the day's report, `~/.local/state/agent-team/janitor/<local date>.md`, and prints it as one paragraph, alerts first.
The heartbeat runs it once a day once Daniel turns `heartbeat_janitor` on ("The heartbeat's steps"); `team-janitor --dry-run` previews a run at any time.

- The report's sections, in order: Alerts; Disk, the free and used space on the file system Docker keeps its data on (`docker info`'s `DockerRootDir`, and on macOS the home directory, where Docker Desktop keeps its disk image), as admission reads it; Docker's totals, `docker system df`'s by type; Stacks, every Compose project left after the reap, running or stopped, with its class, task, kind, age and memory; Removed, each removal with its size and rule, the ones that failed, and the reaper's summary; and Kept as not the team's, with size and age.
- A second run on the same day replaces the day's report.
- The alerts, by kind:

  | Kind | When |
  | - | - |
  | `disk` | under 15% or under 50 GB free on that file system; when the last disk record (`team-janitor disk`) is from the last 24 hours, its Rust build output is at least 10% of that file system's used space and its largest worktree is on that file system's device, `; Rust build output holds <size> of it, the most in <worktree> (<size>); team-janitor disk trims it past its cap` follows, the sizes in the alert's own units |
  | `oom` | a container killed for memory in the last 24 hours (`docker events --filter event=oom`) |
  | `waits` | admission waits (`stacks/waits.jsonl`) adding up to more than an hour in the last 24 hours, each counted for its part inside them |
  | `removal` | a removal the reaper could not make |

- The alerts go to the digest: each is a line of the report's Alerts section, such as `- disk: 40.0 GB free of 1.0 TB (3.9%) on the file system of /var/lib/docker, under 15% or 50 GB` or, with Rust build output past its cap filling the disk, `- disk: 41.0 GB free of 881.0 GB (4.7%) on the file system of /var/lib/docker, under 15% or 50 GB; Rust build output holds 160.2 GB of it, the most in /home/d/agent-team/.claude/worktrees/11 (52.0 GB); team-janitor disk trims it past its cap`, none is posted, and the assistant's posted digest lists the day's report's alerts under "Usage and warnings" (`sops/digest.md`).
- The run exits 1 when Docker does not answer, `docker events` failed, the reaper or a removal failed, a part of the report could not be read, or the report could not be written.
- An `oom` alert of `not checked: ...` (`docker events` failed) is in the report, and the run exits 1.
- Docker not answering is the report's one line and the summary's, and it exits 1.
- `--dry-run` runs the reaper's dry run, writes `<local date>-dry-run.md` (never the day's real report) with "Would remove" for "Removed".
- It writes no ledger event: every ledger line needs a task, and the report belongs to none.

## The heartbeat's steps

The heartbeat (`team-timers run`, every 5 minutes on the lease holder) runs the sweep unless it is turned off, and the janitor only once Daniel turns it on.

| Step | Key in `~/.config/agent-team/stack.json` | What it runs | When |
| - | - | - | - |
| `stacks` | `heartbeat_sweep` | `team-stack sweep` | every run, after the checkpoint and the level step |
| `janitor` | `heartbeat_janitor` | `team-janitor` | last, after the pack step, while no report of today's local date is there yet (a dry run's is none) |

- The sweep needs nothing turned on: a missing `stack.json`, or one without the key, leaves it on, and `{"heartbeat_sweep": false}` turns it off.
- To turn the janitor on, Daniel sets `heartbeat_janitor` to `true` in `stack.json`, keeping any other key there, for example `{"heartbeat_janitor": true}`; to turn it off, they set the key to `false` or remove it.
- The next run picks a change up: there is nothing to restart.
- Both run only where the checkpoint runs: on the lease holder, after the lease step (or the back step, after an outage), never on a fenced machine, while GitHub is unreachable, on a machine that does not hold the lease, or while another run holds the heartbeat's lock.
  The checkpoint is the first step after the lease step, so no slower step widens the window of records not yet on origin; the ledger, current, queue, services, coordinator, alert, quota, github, tmp, disk, threads, digest, finished, capacity, level, stacks, pack and janitor steps, and on macOS the suite step, follow it in that order.
- Each logs one line in `~/.local/state/agent-team/heartbeat.log` per line its command prints, and nothing while it is off.
  A step that fails, or whose `stack.json` is malformed, is logged as `<step>: failed: <reason>`; the steps after it still run, and the run exits 1, but for the current, queue, services, coordinator, github, threads, digest and suite steps, whose failure fails the step alone.
  That line, like every heartbeat line that reports a problem, goes to `heartbeat-failures.log` beside it too, which keeps 30 days, while the heartbeat log keeps its last 1000 to 2000 lines.
  The checkpoint is such a step too: one that fails, is stopped at its limit or exits 75 (the lease unconfirmed: GitHub unreachable, no `teamd` serving; or another checkpoint still running) leaves the sweep and the janitor to run as usual.
- A hung Docker never holds the heartbeat's lock past the lease's renewals: the sweep is stopped after 5 minutes and the janitor after 20, each with every command it started, and logged as `<step>: failed: timed out after <seconds> s`.
  The checkpoint before them is stopped after 5 minutes too, logged the same way, and a whole run after 72 minutes, with everything it started, logged as `run: failed: timed out after 4320 s`, so one hang never ends the renewals and checkpoints for good, and `teamd` starts no run while one is still going; on the holder the doctor's heartbeat line warns when the installed job is not the one the checkout defines (`team-timers enable` rewrites it).
  A janitor stopped so wrote no report, so the next run starts it again, and its reaper goes on where the last one stopped.
  The `capacity` step, which runs every run before them and is no setting's, gives `team-stack ls --json` 30 seconds for its reading of the machine's load (`team-capacity sample`), then takes the reading without Docker; each of its commands is stopped after 60 seconds.
  The `level` step after it, no setting's either, runs `team-level tick`, which holds every running team container to the team's CPU limit with `docker update --cpus` (`sops/resources.md`, "The limits"), and is stopped after 5 minutes.
  While Docker stays hung a run takes up to about 33 minutes (these steps' limits, each command killed 10 seconds after its stop), so the lease is still renewed well inside its hour, and a checkpoint, each run's first step, comes about every 33 minutes instead of every 5.
- A janitor run that fails (Docker not answering, a removal that failed) still writes the day's report, so the heartbeat runs it again only the next day; `~/agent-team/bin/team-janitor` by hand runs it again at once.
- The job runs with the `PATH` that `team-timers enable` captured (the `PATH` written into `teamd`'s service, its systemd unit on Linux and its LaunchAgent on macOS), and both steps need `docker` on it (the sweep `claude` too): on macOS Docker Desktop's `docker` is in `/usr/local/bin`.
  When Docker was installed after the heartbeat was enabled, or `docker` was not on the `PATH` of the shell that enabled it, run `team-timers enable` again, with Daniel's yes as every enable needs, from a shell where `command -v docker` answers; it rewrites the job with that `PATH`.
  Until then the sweep finds no Docker to sweep and logs nothing, and the janitor fails.

## Closing a task

`team-close` takes the stacks of a task down before it archives the task's directories, so a closed task leaves nothing running.

- For each worktree it is about to return whose project has a `stack` block, it runs `team-stack down --worktree <path>`, which saves the logs into the worktree's task directory; the archive leaves them out.
- That includes the worktree's own stack when it was started outside `team-stack` with no team labels: `down` takes it down as the open task's ("Running a worktree's stack"), so the close leaves it nothing, and a second close after a failed one finds no stack and goes on.
- A worktree kept with `--keep-worktree` is not asked to take its stack down, but its task is closed, so the next sweep removes a team stack there, its logs saved, and leaves an unowned one; a project without a `stack` block is never asked of Docker.
- A teardown that fails stops the close with `team-stack`'s reason, the task half closed: fix the cause and run `team-close T<n>` again.
- A project's own return command may tear its stack down as a second line (Conventioner's `th-return.sh` does).
  For a project with a `stack` block, whose stack `team-stack down` has just taken down, `team-close` runs it with `TEAM_STACK_DOWN=1` in its environment, so it can skip that second teardown: during a heavy run `team-stack down` leaves the stack's network for the sweep ("Network changes and the heavy-run lock"), and a return command's own `compose down` would remove it under that run's browser.
  Until `th-return.sh` reads `TEAM_STACK_DOWN`, a close during a heavy run can still remove that network.

## Rules for agents

Builders, planners and reviewers read these before they start a stack, as their role says:

- Start the worktree's stack only with `~/agent-team/bin/team-stack up`, never `docker compose up`, the wrapper's `up` or `docker run`, and reach it with `eval "$(~/agent-team/bin/team-stack env)"`.
  `command-guard`'s `docker-run` row holds the `docker run` part for a planner, builder or reviewer, and for a topic session: it refuses `docker run` and `docker create` (and `docker container run` and `create`), past docker's global options, and names the allowed way, `team-stack up` for the worktree's stack or the project's own script for a one-off server (Conventioner's `scripts/real-mongo-test.sh`), but to a topic session, whose settings deny `team-stack up` too, it names none.
- On `up`'s exit 75 (no room, or a heavy run still holding the machine before a new stack's network is made), report `paused` with `why` its reason line and wait, rather than fighting for room.
- Seed only with `~/agent-team/bin/team-stack seed` (or let `up` seed a new stack), never the project's seed script, and run nothing after an `up` that may exit 75 in the same call.
- `~/agent-team/bin/team-stack stop` a stack no longer needed, and `~/agent-team/bin/team-stack down` it when done.
- A hand-run wrapper `up`, `create` or `run` is still never the way, though a session's shells now carry the stack's labels: it skips the admission, the heavy-run lock and the seed record.
  A project switch goes before `team-stack up` (`DISABLE_USAGE_LIMITS=false ~/agent-team/bin/team-stack up`), and `team-stack up` again applies a changed compose file.
- Never prune, and never remove another task's or project's containers, volumes or networks; never test against Daniel's primary stack.

Every worker's settings (`settings/worker.json`), the coordinator's (`coordinator.settings.json`) and the assistant's (`assistant.settings.json`) deny Docker's prune commands, `docker <object> prune` for `system`, `volume`, `image`, `network`, `builder`, `container` and `buildx`, each in three spellings: `docker <object> prune*`, `docker * <object> prune*` (global options first) and `*/docker <object> prune*` (by path).
These are a speed bump, as every deny rule is; the guarantee is that no script the team runs prunes.

## Seeing what Docker holds

- `~/agent-team/bin/team-stack ls` lists every Compose project with its status, class, task, kind, worktree, age and memory.
- `~/agent-team/bin/team-stack ls --all` adds the volumes, images and networks, grouped by class with their totals; `--json` gives every object with its class.
- It only reads, so it is safe at any time, a gate run's end-to-end phase included.

## Testing

- The bats tests never reach the machine's Docker: `tests/helpers/docker.bash` installs a stub `docker` that answers from fixtures recorded on this machine (`tests/fixtures/docker/`) and logs every call.
- The stub also models the fixture project's stack (`tests/fixtures/stack/`), so `up`, `env`, `seed`, `stop` and `down` are tested through the wrapper contract rather than Conventioner.
- The stub also stands in for the machine's memory and disk: `TEAM_MEMINFO` names a file read in place of `/proc/meminfo`, a stub `df` answers from the test's numbers, and `TEAM_STACK_RECHECK_SECONDS` shortens the 30 seconds between admission checks.
- The sweep's tests stub `claude agents --json` (the sandbox's `claude` stub) with sessions in and around the worktree, write the stored readings its idle gate rule reads, and make or leave missing the worktree directories the fixtures' labels name, which its leftover rules read.
- The reaper's tests age the stub's objects with `docker_created` and refuse one removal with `docker_refuse`, and every test of `tests/team-stack.bats` and `tests/team-janitor.bats` fails when a Docker call it made pruned.
- The janitor's tests add `oom` events with `docker_event`, set the free disk through the stub `df`, and stub Discord's answers to its posts (the sandbox's `curl` stub).
- `tests/team-stack-network.bats` holds the sandbox's heavy-run lock with a process of its own, as a heavy run does, and reads from the stub's log of each compose call whether the lock was held then and by whom.
- `tests/team-stack-live.bats` runs against the real Docker only with `TEAM_LIVE_DOCKER=1`, since a test that creates a network can break a gate run's end to end; it starts and removes the fixture's one-service stack under a project name of its own, races two `up` calls for the last room in the budget (a stored reading leaving room for one), has the sweep stop an idle stack that `up` then brings back with its data, runs the worktree's stack and two instances at once on ports of their own, and has `reap --apply` remove a closed task's stack and an expired gate stack and keep an unowned one; the test seam `TEAM_STACK_REAP_PROJECTS` limits its reap and its sweep's leftover removals to its own projects, so neither reaps the machine.
