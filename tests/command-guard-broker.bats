#!/usr/bin/env bats
# hooks/command-guard's broker row (bin/lib/broker_rules.py): for a topic, planner or reviewer
# session, whose shell the kernel write-confines, a call asking a broker outside that confinement to
# write the host (systemd-run, systemctl's starts and unit-file writes, a D-Bus call naming
# systemd1, a docker run, create or compose run mounting a host path, a docker volume create binding
# one or naming a device, a docker cp to one) is refused with no allowed way, run directly, behind a
# wrapper or in a string a shell runs, and so is every call of a lead's session (a builder with
# AGENT_TEAM_SETUP=lead), its helpers' among them; any other builder, ops, the assistant and a gate
# agent are not the row's; and docker ps, logs, exec and inspect, a named or anonymous volume, a
# plain volume create, a copy into a container and systemctl's reads pass.

load helpers/common
load helpers/warm-rules

setup() {
  sandbox
  # A lead's own session may run this file.
  unset AGENT_TEAM_SETUP
  warm_rules
}

teardown() {
  warm_rules_end
}

ROLES=(topic planner reviewer)
BROKER="a broker outside this session's confinement would write the host for it"
DOCKER_RUN="a container started by hand outlives the session with its volumes, and the reaper never removes it (docker run or docker create)"

# The hook on a Bash call of <command>, as Claude Code sends it: guard <status> <command>
guard() {
  run_bin "$1" --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$2" \
    '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: "Bash", tool_input: {command: $c}}')"
}

# Each form of a simple <command> (holding no single quote) the hook must read alike: itself, in a
# shell's -c string, eval's string, a heredoc a shell reads, and behind sudo, env, nohup and
# timeout, as FORMS: wrapped <command>
wrapped() {
  FORMS=("$1" "bash -c '$1'" "eval '$1'" $'bash <<\'EOF\'\n'"$1"$'\nEOF' "sudo $1" "env A=1 $1" "nohup $1"
    "timeout 60 $1" "cd /tmp && $1")
}

# For each of the three roles, the hook refuses each <command>, in each of its wrapped forms, as a
# broker's write of <form>, naming no allowed way: refuses <form> <command>...
refuses() {
  local form=$1 role command each
  shift
  for role in "${ROLES[@]}"; do
    for command; do
      wrapped "$command"
      for each in "${FORMS[@]}"; do
        AGENT_TEAM_ROLE=$role guard -2 "$each"
        [[ ${stderr%%$'\n'*} == "Blocked by command-guard: $BROKER ($form); a guardrail, so report it as BLOCKED and do not reach it another way." ]] ||
          { printf 'not refused as %s with: %s\ncommand: %s\nstderr: %s\n' "$role" "$form" "$each" "$stderr" >&2; return 1; }
        [[ $stderr == *"refused at rules:broker-write."* ]] ||
          { printf 'not the broker row for %s: %s\nstderr: %s\n' "$role" "$each" "$stderr" >&2; return 1; }
      done
    done
  done
}

# For each of the three roles, the hook passes each <command>: passes <command>...
passes() {
  local role command
  for role in "${ROLES[@]}"; do
    for command; do
      AGENT_TEAM_ROLE=$role guard -0 "$command"
      [[ -z $stderr ]] || { printf 'stderr for %s, %s: %s\n' "$role" "$command" "$stderr" >&2; return 1; }
    done
  done
}

@test "systemd-run is refused, with any words, by a path or a quoted name" {
  refuses "systemd-run" "systemd-run --user --scope touch /etc/x" "systemd-run -p ReadWritePaths=/ bash" \
    "/usr/bin/systemd-run --user true" '"systemd-run" --user true'
}

@test "systemctl's starts, unit-file writes and environment sets are refused, in either scope and any order" {
  local verb
  for verb in start restart enable edit link set-environment import-environment reload try-restart reload-or-restart \
    reenable preset mask unmask disable revert add-wants set-property set-default isolate bind; do
    refuses "systemctl $verb" "systemctl --user $verb x.service"
  done
  refuses "systemctl start" "systemctl start --user x.service" "systemctl --user -- start x.service" \
    "systemctl start x.service" "systemctl -M user@ --user --no-block start x.service"
  refuses "systemctl set-environment" "systemctl --user set-environment PATH=/x"
}

@test "a D-Bus call naming systemd1 is refused, by busctl, gdbus and dbus-send" {
  refuses "busctl naming org.freedesktop.systemd1" \
    "busctl --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager StartUnit ss x.service replace"
  refuses "gdbus naming org.freedesktop.systemd1" \
    "gdbus call --session --dest org.freedesktop.systemd1 --object-path /org/freedesktop/systemd1 --method org.freedesktop.systemd1.Manager.StartUnit x.service replace"
  refuses "dbus-send naming org.freedesktop.systemd1" \
    "dbus-send --session --dest=org.freedesktop.systemd1 --print-reply /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager.StartUnit string:x.service string:replace"
}

@test "a docker run or create mounting a host path is refused as a broker's write, past docker's global options" {
  refuses "docker run -v /:/host, a mount of the host" "docker run --rm -v /:/host alpine true" \
    "docker -H unix:///run/docker.sock run -v /:/host alpine" "docker --context=default run -d -p 1:1 -v /:/host alpine" \
    "/usr/bin/docker run -v /:/host alpine"
  refuses "docker run -v ~/x:/x, a mount of the host" "docker run -v ~/x:/x alpine"
  refuses "docker run -v ./src:/app, a mount of the host" "docker run -v ./src:/app node:22"
  refuses "docker run -v .:/app:ro, a mount of the host" "docker run --name x -v .:/app:ro node:22"
  refuses "docker run --volume /home:/h, a mount of the host" "docker run --volume /home:/h alpine" \
    "docker run --volume=/home:/h alpine"
  refuses "docker run -v /a:/b, a mount of the host" "docker run -itv /a:/b alpine" "docker run -v/a:/b alpine" \
    "docker run -v=/a:/b alpine" "docker run -e A=1 -v data:/data -v /a:/b alpine"
  refuses "docker create -v /a:/b, a mount of the host" "docker create -v /a:/b alpine"
  refuses "docker container run -v /a:/b, a mount of the host" "docker container run -v /a:/b alpine"
  refuses "docker container create -v /a:/b, a mount of the host" "docker container create -v /a:/b alpine"
  refuses "docker run --mount type=bind,source=/etc,target=/e, a mount of the host" \
    "docker run --mount type=bind,source=/etc,target=/e alpine"
  refuses "docker run --mount type=volume,dst=/d,volume-opt=type=none,volume-opt=o=bind,volume-opt=device=/home, a mount of the host" \
    "docker run --mount type=volume,dst=/d,volume-opt=type=none,volume-opt=o=bind,volume-opt=device=/home alpine"
  # A source the guard cannot read, as a variable, is no volume name, so it is a host path.
  refuses "docker run -v \$PWD:/app, a mount of the host" "docker run -v \"\$PWD\":/app node:22"
}

@test "a docker compose run mounting a host path is refused, past compose's global options, and docker-compose's" {
  refuses "docker compose run -v /a:/b, a mount of the host" "docker compose run --rm -v /a:/b backend true" \
    "docker compose -f c.yml -p t12 run -v /a:/b backend" "docker compose --project-directory x run -T -v /a:/b backend"
  refuses "docker compose run --volume ./a:/a, a mount of the host" "docker compose run --volume ./a:/a backend"
  refuses "docker-compose run -v /a:/b, a mount of the host" "docker-compose run -v /a:/b backend" \
    "docker-compose -p t12 run -v /a:/b backend"
}

@test "a docker volume create whose options bind or name a device is refused, by --opt or -o in any spelling" {
  refuses "docker volume create --opt o=bind, a volume of a host path" \
    "docker volume create --opt type=none --opt o=bind --opt device=/home/x v" "docker volume create --opt o=bind v" \
    "docker volume create v --opt o=bind" "docker volume create --name v --opt o=bind"
  refuses "docker volume create --opt o=rw,rbind, a volume of a host path" "docker volume create -d local --opt o=rw,rbind v"
  refuses "docker volume create -o device=/dev/sda1, a volume of a host path" "docker volume create -o device=/dev/sda1 v" \
    "docker -H unix:///run/docker.sock volume create -o device=/dev/sda1"
  refuses "docker volume create --opt device=/x, a volume of a host path" "docker volume create --opt=device=/x v" \
    "docker volume create --label a=b v --opt device=/x"
  refuses "docker volume create -o device=/y, a volume of a host path" "docker volume create -odevice=/y v" \
    "docker volume create --label a=b -o=device=/y v"
}

@test "a docker cp to a host path is refused, read as docker splits its operand" {
  refuses "docker cp to ./x, a host path" "docker cp web:/etc/passwd ./x" "docker cp -L web:/etc/passwd ./x" \
    "docker cp web:/etc/passwd ./x -q"
  refuses "docker cp to /tmp/y, a host path" "docker cp web:/x /tmp/y"
  refuses "docker cp to y, a host path" "docker cp web:/x y"
  refuses "docker cp to .:z, a host path" "docker cp web:/x .:z"
  refuses "docker container cp to ., a host path" "docker container cp web:/x ."
}

@test "docker's reads, exec, a named or anonymous volume, a plain volume create and a copy into a container pass, and so do systemctl's reads" {
  passes "docker ps" "docker ps -a --filter name=t12" "docker logs t12-backend --tail 3" \
    "docker logs -f t12-backend" "docker exec t12-mongo-1 mongosh --eval 1" "docker inspect t12-backend" \
    "docker cp ./a web:/a" "docker cp web:/x -" "docker compose run --rm -v data:/data backend true" \
    "docker compose run --rm -v /data backend true" "docker compose run --rm backend pytest -v ./x.py:t" \
    "docker compose run --rm -e A=1 backend npm test" "docker volume ls" "docker compose up -d" \
    "docker volume create data" "docker volume create --label o=bind --opt size=1g data" "docker volume rm data" \
    "systemctl --user status x.service" "systemctl --user list-timers" "systemctl --user show-environment" \
    "systemctl --user cat x.service" "systemctl --user is-active x.service" "journalctl --user -u x.service" \
    "busctl --user list" "gdbus introspect --session --dest org.freedesktop.Notifications --object-path /" \
    "grep -rn 'systemd-run' bin" 'git commit -m "feat: refuse systemd-run and systemctl start"' \
    "echo systemctl start x" "git log -S'docker cp' --oneline"
}

@test "a named or anonymous volume in a docker run passes the broker row, and docker-run refuses the run" {
  local role
  for role in planner reviewer; do
    AGENT_TEAM_ROLE=$role guard -2 "docker run -v data:/data -v /cache --mount type=volume,src=v,dst=/v --mount type=tmpfs,dst=/t alpine"
    [[ ${stderr%%$'\n'*} == "Blocked by command-guard: $DOCKER_RUN; the allowed way: "* ]] || { echo "$stderr" >&2; return 1; }
  done
}

@test "a builder, ops, the assistant and a gate agent are not the broker row's" {
  local role command
  for role in builder ops assistant ""; do
    for command in "systemd-run --user true" "systemctl --user start x.service" "docker cp web:/x ./x" \
      "busctl --user call org.freedesktop.systemd1 / x y" "docker compose run -v /a:/b backend" \
      "docker-compose run -v /a:/b backend" "bash -c 'systemctl --user enable x.service'"; do
      AGENT_TEAM_ROLE=$role guard -0 "$command"
      [[ -z $stderr ]] || { printf 'stderr for %s, %s: %s\n' "${role:-gate}" "$command" "$stderr" >&2; return 1; }
    done
    # A docker run with a host mount is docker-run's alone, for the roles that row holds.
    AGENT_TEAM_ROLE=$role run_bin --separate-stderr hooks/command-guard <<<"$(jq -cn \
      '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: "Bash", tool_input: {command: "docker run -v /:/host alpine"}}')"
    [[ $stderr != *"$BROKER"* ]] || { echo "the broker row refused ${role:-gate}: $stderr" >&2; return 1; }
  done
}

@test "every call of a lead's session is the broker row's, its own and its subagents', and its reads pass" {
  local call command agent
  for agent in '{}' '{"agent_id": "a1", "agent_type": "lead:helper"}' '{"agent_id": "a2", "agent_type": "Explore"}'; do
    for command in "systemd-run --user true" "systemctl --user start x.service" "docker run -v /:/host alpine" \
      "docker run --rm --mount type=bind,src=/etc,dst=/e alpine" "docker compose run -v /a:/b backend" \
      "docker-compose run -v /a:/b backend" "docker cp web:/x ./x" "dbus-send --dest=org.freedesktop.systemd1 / x.y" \
      "bash -c 'systemctl --user enable x.service'"; do
      call=$(jq -cn --arg c "$command" --argjson agent "$agent" \
        '{hook_event_name: "PreToolUse", cwd: env.HOME, tool_name: "Bash", tool_input: {command: $c}} + $agent')
      AGENT_TEAM_ROLE=builder AGENT_TEAM_SETUP=lead run_bin -2 --separate-stderr hooks/command-guard <<<"$call"
      [[ $stderr == "Blocked by command-guard: $BROKER ("*"refused at rules:broker-write."* ]] ||
        { printf 'not the broker row for %s: %s\nstderr: %s\n' "$agent" "$command" "$stderr" >&2; return 1; }
    done
  done
  for command in "systemctl --user status x.service" "docker ps" "docker compose up -d" "busctl --user list"; do
    AGENT_TEAM_ROLE=builder AGENT_TEAM_SETUP=lead guard -0 "$command"
    assert_equal "$stderr" ""
  done
}

@test "a write-confined role's call naming a broker program goes to Python past the fast path, and a builder's passes at once" {
  printf '#!/bin/sh\nexit 3\n' >"$BATS_TEST_TMPDIR/stubs/python3"
  chmod +x "$BATS_TEST_TMPDIR/stubs/python3"
  local role command
  for role in "${ROLES[@]}"; do
    for command in "systemd-run true" "systemctl --user start x" "busctl --user list" "gdbus call x" \
      "dbus-send --session x" "docker-compose ps" "/usr/bin/systemctl start x" "s'ystemctl' start x"; do
      AGENT_TEAM_ROLE=$role guard -2 "$command"
      [[ ${stderr%%$'\n'*} == "Blocked by command-guard: it could not read the command"* ]] ||
        { echo "$role's $command passed the fast path" >&2; return 1; }
    done
    AGENT_TEAM_ROLE=$role guard -0 "cat systemd-run.md my-systemctl.txt"
  done
  for command in "systemd-run true" "systemctl --user start x" "docker-compose ps"; do
    AGENT_TEAM_ROLE=builder guard -0 "$command"
    AGENT_TEAM_ROLE=builder AGENT_TEAM_SETUP=lead guard -2 "$command"
  done
}
