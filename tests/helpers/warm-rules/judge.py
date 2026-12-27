"""One test's warm judge: loads command-guard's rule table once and judges each input in a fork.

  python3 -I judge.py <WARM_RULES_DIR> <the rule table's directory>

The stand-in python3 beside this file starts it and writes its own PID, a line an input, to the pipe
<dir>/ask. The fork takes the caller's working directory, environment, input (its descriptor 5) and
output (6 and 7) from /proc/<pid>, runs the table's own main(), and the judge writes the status to
the caller's pipe, <dir>/<pid>: a fork ended by a signal answers 128 and its number, as a shell
says it. The judge itself judges nothing, so no input finds anything of another's. A table that
cannot be loaded is answered "real", on which the caller starts the real Python.

The line "end" ends it, once it has written the CPU seconds it and its forks took to <dir>/spent. It
also ends by itself when <dir> is gone.
"""
import gc
import io
import os
import resource
import select
import sys
import traceback

LOOK_SECONDS = 1
where, lib = sys.argv[1:]
os.closerange(3, os.sysconf("SC_OPEN_MAX"))
os.chdir("/")
with open(f"{where}/pid", "w", encoding="ascii") as noted:
    noted.write(f"{os.getpid()}\n")
# Open for both, so it never reads the end of a pipe whose last caller has gone.
asks = os.open(f"{where}/ask", os.O_RDWR)

# As a fresh start of the table has them. The table sets the last itself, but only once its own
# file is loaded, which as an import would leave compiled in the checkout.
sys.argv = [f"{lib}/command_rules.py"]
sys.path.insert(0, lib)
sys.dont_write_bytecode = True
try:
    import command_rules
except BaseException:  # whatever it is, the real Python says it to the test
    command_rules = None
given = b""


def real_start_only():
    """In place of the walk of the guard's own ancestors: a fork's are the judge's."""
    with open(f"{where}/faults", "ab") as faults:
        faults.write(b"warm-rules: this input is judged by the guard's own ancestors, which the warm judge does "
                     b"not have, so its test calls real_rules <reason> (tests/helpers/warm-rules.bash):\n" + given)
    raise RuntimeError("the warm judge has no ancestors of the guard's: the test calls real_rules <reason>")


def become(caller):
    """Take the caller's place, but for its input, which is returned."""
    proc = f"/proc/{caller}"
    os.chdir(f"{proc}/cwd")
    with open(f"{proc}/environ", "rb") as environ:
        pairs = [pair.split(b"=", 1) for pair in environ.read().split(b"\0") if b"=" in pair]
    with open(f"{proc}/fd/5", "rb") as asked:
        read = asked.read()
    for own, theirs in ((1, 6), (2, 7)):
        os.dup2(os.open(f"{proc}/fd/{theirs}", os.O_WRONLY), own)
    os.closerange(3, os.sysconf("SC_OPEN_MAX"))
    os.environb.clear()
    os.environb.update(pairs)
    return read


def answer(caller, text):
    try:
        reply = os.open(f"{where}/{caller}", os.O_WRONLY | os.O_NONBLOCK)
        os.write(reply, f"{text}\n".encode())
        os.close(reply)
        os.unlink(f"{where}/{caller}")
    except OSError:
        pass  # a caller that was killed reads no answer


def end():
    spent = (resource.getrusage(who) for who in (resource.RUSAGE_SELF, resource.RUSAGE_CHILDREN))
    with open(f"{where}/spent.new", "w", encoding="ascii") as told:
        told.write(f"{sum(each.ru_utime + each.ru_stime for each in spent):.3f}\n")
    os.rename(f"{where}/spent.new", f"{where}/spent")
    os._exit(0)


if command_rules:
    command_rules.kill_rules._ancestors = real_start_only
# What is loaded stays out of a fork's collections, which would copy its pages.
gc.freeze()
pending = b""
# At module level, where a fresh start calls main() too, so a call too deep for Python is as deep.
while True:
    if not select.select([asks], [], [], LOOK_SECONDS)[0]:
        if not os.path.isdir(where):
            os._exit(0)
        continue
    pending += os.read(asks, 4096)
    *asked, pending = pending.split(b"\n")
    for line in asked:
        if line == b"end":
            end()
        caller = int(line)
        if not command_rules:
            answer(caller, "real")
            continue
        fork = os.fork()
        if fork == 0:
            status = 1
            try:
                given = become(caller)
                sys.stdin = io.TextIOWrapper(io.BytesIO(given))
                status = command_rules.main()
                sys.stdout.flush()
            except BaseException:
                traceback.print_exc()
            finally:
                os._exit(status)
        code = os.waitstatus_to_exitcode(os.waitpid(fork, 0)[1])
        answer(caller, code if code >= 0 else 128 - code)
