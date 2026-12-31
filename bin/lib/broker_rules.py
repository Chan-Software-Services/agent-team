"""command-guard's broker row: a call asking a broker outside the session's confinement to write the
host.

bin/lib/command_rules.py puts ROWS in its table after the cd-secrets row, before the docker-run
row, so a docker run that binds a host path is refused as a broker's write. The shell of a topic,
planner or reviewer session, and of a lead's (AGENT_TEAM_SETUP lead), its helpers' calls among it,
is write-confined by the kernel (bin/lib/confine-writes), but the systemd user manager and the
Docker daemon run outside it and write wherever they are asked, since connecting to their sockets is
no Landlock file right; these forms are the direct ways to ask them. The row's test takes one
command_text.Command and the call's context, and returns its reason when it refuses, else None; it
names no allowed way, so a refusal is a BLOCKED. It holds only for AGENT_TEAM_ROLE topic, planner or
reviewer and, whatever the role, for every call of a session with AGENT_TEAM_SETUP lead, a
subagent's too: any other builder, ops, the assistant and a gate agent pass.
A command's name is its first word's basename, read past its wrappers as command_text.heads reads
it, so a path, a quoted name, sudo, env, nohup, bash -c and the rest are no way around it.
The forms, each its reason's parenthesis:
  systemd-run, with any words.
  systemctl with a word among SYSTEMCTL_WRITES, whatever its scope (--user or the system's): the
    verbs that start or reload a unit (start, restart and the rest), write or remove unit files
    and links (enable, edit, link, mask and the rest), bind a path into a unit, or set the
    manager's environment (set-environment, import-environment).
  busctl, gdbus or dbus-send with a word naming org.freedesktop.systemd1, the manager's bus name.
  docker run or create, docker container run or create, docker compose run and docker-compose run,
    past docker's and compose's global options, with a mount of the host among their options
    before the image or service: -v or --volume (joined, =, or the next word) whose source, before
    its first :, is no volume name (a host path such as /x, ~/x or ./x, or a variable the guard
    cannot read, such as $PWD); for docker run and create, --mount whose type is not volume, tmpfs
    or image (bind among them), or a volume with a volume-opt, which can bind a host path.
    An anonymous volume (-v /data, no :) and a named one (-v data:/data) pass.
  docker volume create with an --opt or -o (joined, =, or the next word, anywhere among its words)
    naming a device (device=...) or a bind among its mount options (o=bind, o=rw,rbind), the local
    driver's way to make a volume of a host path that a later mount by name would bind.
  docker cp or docker container cp to a host path: its last operand, read as docker splits it,
    absolute, or with no :, or with a part before its : that starts with a dot; - (stdout) passes.
docker ps, logs, exec and inspect, a volume create with neither, and every other docker call, pass.
Not seen, besides what command_rules.py's header lists: a broker or a form not named here, and
what a broker is asked by a file or by a program's own library rather than by the call's words.
"""

import os
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from command_text import command_name, heads, short_cluster  # noqa: E402

# The roles whose shell is write-confined, which the row holds beside a lead's session.
ROLES = frozenset(("topic", "planner", "reviewer"))
# AGENT_TEAM_SETUP's value in a lead's session.
LEAD_SETUP = "lead"
REASON = "a broker outside this session's confinement would write the host for it ({})"

SYSTEMCTL_WRITES = frozenset((
    "start", "restart", "reload", "try-restart", "reload-or-restart", "try-reload-or-restart", "condrestart",
    "condreload", "force-reload", "reload-or-try-restart", "isolate", "enable", "reenable", "disable", "preset",
    "preset-all", "link", "edit", "revert", "mask", "unmask", "add-wants", "add-requires", "set-property",
    "set-default", "bind", "mount-image", "set-environment", "unset-environment", "import-environment",
))
BUSES = frozenset(("busctl", "gdbus", "dbus-send"))
SYSTEMD_BUS = "org.freedesktop.systemd1"

# docker's global options before its command that take a value, long and short; the rest (-D,
# --debug, --tls, --tlsverify) stand alone.
DOCKER_VALUED = frozenset(("--host", "--context", "--config", "--log-level", "--tlscacert", "--tlscert", "--tlskey"))
DOCKER_VALUED_SHORT = frozenset("Hcl")
# docker compose's global options that take a value.
COMPOSE_VALUED = frozenset((
    "--file", "--project-name", "--project-directory", "--env-file", "--profile", "--ansi", "--progress",
    "--parallel",
))
COMPOSE_VALUED_SHORT = frozenset("fp")
# docker run's and create's options that take a value, as docker 29's help lists them.
RUN_VALUED = frozenset((
    "--add-host", "--annotation", "--attach", "--blkio-weight", "--blkio-weight-device", "--cap-add", "--cap-drop",
    "--cgroup-parent", "--cgroupns", "--cidfile", "--cpu-period", "--cpu-quota", "--cpu-rt-period",
    "--cpu-rt-runtime", "--cpu-shares", "--cpus", "--cpuset-cpus", "--cpuset-mems", "--detach-keys", "--device",
    "--device-cgroup-rule", "--device-read-bps", "--device-read-iops", "--device-write-bps",
    "--device-write-iops", "--dns", "--dns-option", "--dns-search", "--domainname", "--entrypoint", "--env",
    "--env-file", "--expose", "--gpus", "--group-add", "--health-cmd", "--health-interval", "--health-retries",
    "--health-start-interval", "--health-start-period", "--health-timeout", "--hostname", "--ip", "--ip6",
    "--ipc", "--isolation", "--kernel-memory", "--label", "--label-file", "--link", "--link-local-ip",
    "--log-driver", "--log-opt", "--mac-address", "--memory", "--memory-reservation", "--memory-swap",
    "--memory-swappiness", "--mount", "--name", "--network", "--network-alias", "--oom-score-adj", "--pid",
    "--pids-limit", "--platform", "--publish", "--pull", "--restart", "--runtime", "--security-opt",
    "--shm-size", "--stop-signal", "--stop-timeout", "--storage-opt", "--sysctl", "--tmpfs", "--ulimit",
    "--umask", "--user", "--userns", "--uts", "--volume", "--volume-driver", "--volumes-from", "--workdir",
))
RUN_VALUED_SHORT = frozenset("acehlmpuvw")
# docker compose run's options that take a value.
COMPOSE_RUN_VALUED = frozenset((
    "--cap-add", "--cap-drop", "--entrypoint", "--env", "--env-from-file", "--label", "--name", "--publish",
    "--pull", "--user", "--volume", "--workdir",
))
COMPOSE_RUN_VALUED_SHORT = frozenset("elpuvw")
# docker volume create's options that take a value, as docker 29's help lists them.
VOLUME_VALUED = frozenset((
    "--availability", "--driver", "--group", "--label", "--limit-bytes", "--name", "--opt", "--required-bytes",
    "--scope", "--secret", "--sharing", "--topology-preferred", "--topology-required",
))
VOLUME_VALUED_SHORT = frozenset("do")
# The mount options of a volume's o= that bind a host path.
BIND_OPTIONS = frozenset(("bind", "rbind"))
# A volume's name, as the Docker daemon takes one: any other source of -v is a host path, or one
# the guard cannot read.
VOLUME_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
# The --mount types that reach no host path.
MOUNT_TYPES = frozenset(("volume", "tmpfs", "image"))


def options_from(words, valued, valued_short):
    """The words from the first operand on, past options read as pflag reads them (a long option's
    value joined by = or the next word when it is in valued, a short cluster's value joined or
    the next word when its flag is in valued_short), up to a --, which ends them."""
    k = 0
    while k < len(words) and words[k].startswith("-") and words[k] != "-":
        word = words[k]
        k += 1
        if word == "--":
            break
        if word.startswith("--"):
            if "=" not in word and word in valued:
                k += 1
            continue
        _, flag, value = short_cluster(word, valued_short)
        if flag and not value:
            k += 1
    return words[k:]


def docker_command(words):
    """The words from docker's command on, past its global options (their values joined or next,
    a short cluster's flag taking the next word), up to a --."""
    return options_from(words, DOCKER_VALUED, DOCKER_VALUED_SHORT)


def _options(words, valued, valued_short):
    """Each option before the first operand, as (its name, its value or None): a long option by its
    name (--volume), a short one's flags each by -<flag>, a value joined by = (pflag's -v=x too),
    joined to a short flag, or the next word."""
    k = 0
    while k < len(words) and words[k].startswith("-") and words[k] != "-":
        word = words[k]
        k += 1
        if word == "--":
            return
        if word.startswith("--"):
            name, equals, value = word.partition("=")
            if equals:
                yield name, value
            elif name in valued:
                yield name, words[k] if k < len(words) else ""
                k += 1
            else:
                yield name, None
            continue
        flags, flag, value = short_cluster(word, valued_short)
        for each in flags:
            yield f"-{each}", None
        if flag:
            if not value:
                value = words[k] if k < len(words) else ""
                k += 1
            yield f"-{flag}", value[1:] if value.startswith("=") else value


def _host_volume(value):
    """Whether a -v or --volume value binds a host path: it has a : and its source is no volume
    name."""
    source, colon, _ = value.partition(":")
    return bool(colon) and not VOLUME_NAME.fullmatch(source)


def _host_mount(value):
    """Whether a --mount value reaches a host path: its type (volume by default) is not one that
    reaches none, or it is a volume with a volume-opt."""
    fields = [field.strip().strip('"') for field in value.split(",")]
    keys = {field.partition("=")[0] for field in fields}
    kinds = [field.partition("=")[2] for field in fields if field.partition("=")[0] == "type"]
    kind = kinds[-1] if kinds else "volume"
    return kind not in MOUNT_TYPES or (kind == "volume" and "volume-opt" in keys)


def _mount(words, valued, valued_short, mounts):
    """The first option among words that mounts a host path, as '<option> <value>', or None."""
    for name, value in _options(words, valued, valued_short):
        if value is None:
            continue
        if name in ("-v", "--volume") and _host_volume(value):
            return f"{name} {value}"
        if mounts and name == "--mount" and _host_mount(value):
            return f"{name} {value}"
    return None


def _volume_bind(words):
    """The first --opt or -o among docker volume create's words that names a device or a bind,
    as '<option> <value>', or None: its options may stand before or after its one operand, as
    pflag reads them, up to a --."""
    k = 0
    while k < len(words):
        if words[k] == "--":
            return None
        if not words[k].startswith("-") or words[k] == "-":
            k += 1
            continue
        end = k + 1
        if words[k].startswith("--"):
            if "=" not in words[k] and words[k] in VOLUME_VALUED:
                end += 1
        else:
            _, flag, value = short_cluster(words[k], VOLUME_VALUED_SHORT)
            if flag and not value:
                end += 1
        for name, value in _options(words[k:end], VOLUME_VALUED, VOLUME_VALUED_SHORT):
            if name not in ("--opt", "-o") or value is None:
                continue
            key, _, option = value.partition("=")
            if key == "device" or (key == "o" and BIND_OPTIONS & set(option.split(","))):
                return f"{name} {value}"
        k = end
    return None


def _cp_host(words):
    """The host path docker cp's words copy to, or None: its last operand (its options, -a, -L, -q
    and their long forms, take no value, and may stand after an operand), as docker splits it."""
    operands = [word for word in words if not word.startswith("-") or word == "-"]
    if len(operands) < 2:
        return None
    target = operands[-1]
    if target == "-":
        return None
    part, colon, _ = target.partition(":")
    if target.startswith("/") or not colon or part.startswith("."):
        return target
    return None


def _docker(words):
    """The reason's parenthesis when docker's words after its name ask the daemon to write the host."""
    rest = docker_command(words)
    group = ""
    if rest[:1] == ["container"]:
        group, rest = "container ", docker_command(rest[1:])
    if rest[:1] == ["compose"] and not group:
        return _compose(rest[1:], "docker compose")
    if rest[:1] in (["run"], ["create"]):
        found = _mount(rest[1:], RUN_VALUED, RUN_VALUED_SHORT, True)
        if found:
            return f"docker {group}{rest[0]} {found}, a mount of the host"
    if rest[:2] == ["volume", "create"] and not group:
        found = _volume_bind(rest[2:])
        if found:
            return f"docker volume create {found}, a volume of a host path"
    if rest[:1] == ["cp"]:
        target = _cp_host(rest[1:])
        if target:
            return f"docker {group}cp to {target}, a host path"
    return None


def _compose(words, name):
    """The reason's parenthesis when compose's words after its name run a service with a host mount."""
    rest = options_from(words, COMPOSE_VALUED, COMPOSE_VALUED_SHORT)
    if rest[:1] == ["run"]:
        found = _mount(rest[1:], COMPOSE_RUN_VALUED, COMPOSE_RUN_VALUED_SHORT, False)
        if found:
            return f"{name} run {found}, a mount of the host"
    return None


def _form(words):
    """The reason's parenthesis for a command's words from its name on, or None."""
    name, args = command_name(words[0]), list(words[1:])
    if name == "systemd-run":
        return "systemd-run"
    if name == "systemctl":
        verbs = [word for word in args if word in SYSTEMCTL_WRITES]
        return f"systemctl {verbs[0]}" if verbs else None
    if name in BUSES:
        return f"{name} naming {SYSTEMD_BUS}" if any(SYSTEMD_BUS in word for word in args) else None
    if name == "docker":
        return _docker(args)
    if name == "docker-compose":
        return _compose(args, "docker-compose")
    return None


def _broker(command, context):
    if context.role not in ROLES and context.setup != LEAD_SETUP:
        return None
    for words in heads(command):
        if not words:
            continue
        form = _form(words)
        if form:
            return REASON.format(form)
    return None


# The row: its id, its test and its allowed way (none).
# For a lead and its helpers it is an exception Daniel approved to the review rule on guard rows: it
# reads only the program names the walk finds written out, so it misses one held in a variable or
# run by a script, and nothing else holds such a call back from Docker or systemctl.
ROWS = (("broker-write", _broker, None),)
