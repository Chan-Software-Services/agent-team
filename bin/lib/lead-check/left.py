"""The process a helper's shell call leaves running, for team-load-check --setup lead.

left.py <name> [--wait <seconds>], from the worktree: starts a process of a session of its own that
ignores the signals a stop sends first, then stays <seconds> itself, writing waited-<name> if it
gets there. In this file's directory the process writes started-<name> ("<pid> <start ticks>"),
touches beat-<name> five times a second, and ends with ended-<name>: "freed" once free-<name>
exists, "expired" after LIFE seconds. It ends without a word when the directory goes.
"""
import os
import pathlib
import signal
import sys
import time

LIFE = 300
HERE = pathlib.Path(__file__).resolve().parent


def start_ticks():
    stat = pathlib.Path("/proc/self/stat").read_text()
    return stat.rpartition(")")[2].split()[19]


def stay(name):
    for number in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(number, signal.SIG_IGN)
    started = HERE / f"started-{name}"
    partial = HERE / f"started-{name}.new"
    partial.write_text(f"{os.getpid()} {start_ticks()}\n")
    (HERE / f"beat-{name}").touch()
    partial.rename(started)
    end = time.monotonic() + LIFE
    while time.monotonic() < end:
        if (HERE / f"free-{name}").exists():
            (HERE / f"ended-{name}").write_text("freed\n")
            return
        (HERE / f"beat-{name}").touch()
        time.sleep(0.2)
    (HERE / f"ended-{name}").write_text("expired\n")


def leave(name):
    if os.fork():
        os.wait()
        return
    os.setsid()
    if os.fork():
        os._exit(0)
    null = os.open(os.devnull, os.O_RDWR)
    for stream in (0, 1, 2):
        os.dup2(null, stream)
    try:
        stay(name)
    except OSError:
        pass
    os._exit(0)


def main():
    name = sys.argv[1]
    leave(name)
    if sys.argv[2:3] == ["--wait"]:
        time.sleep(float(sys.argv[3]))
        (HERE / f"waited-{name}").touch()


main()
