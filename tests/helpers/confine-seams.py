#!/usr/bin/env python3
"""Runs bin/lib/confine.py with the reads a test replaces, since the wrapper has no seam.

Usage: python3 -I confine-seams.py <confine.py's arguments>

Read from the environment:
  CONFINE_REAL       the confine.py to load, so its confine-roots is the one beside that file
  CONFINE_TEST_ABI   <n>, taken as the kernel's Landlock ABI
  CONFINE_TEST_FAIL  restrict, which makes entering the domain fail as the kernel's refusal
                     would, with "Operation not permitted"
  CONFINE_TEST_SEATBELT  <path>, a stand-in for /usr/bin/sandbox-exec, which makes this machine a
                     Mac to the wrapper: macOS's name for the platform and the stand-in's path
  CONFINE_TEST_SANDBOXED  <n>, what the Mac's sandbox_check answers, which the stand-in sets to 1
                     for what it runs; unset it is 0, and "missing" is a system without the call
  CONFINE_TEST_PLATFORM  <name>, the platform's name to the wrapper whatever machine runs it, over
                     CONFINE_TEST_SEATBELT's too
  CONFINE_TEST_CALL_ENDED  <path>, a call file whose call the guard ends, removing it and its lock,
                     between the wrapper's opening of the lock and its taking of it
"""
import ctypes
import errno
import importlib.util
import os
import sys

# The wrapper is loaded from the checkout, where no test may leave its bytecode.
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("confine", os.environ["CONFINE_REAL"])
confine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(confine)

seam = os.environ.get("CONFINE_TEST_ABI", "")
if seam.isdigit():
    confine.abi = lambda: int(seam)

if os.environ.get("CONFINE_TEST_FAIL") == "restrict":
    real_libc = confine._libc

    class Failing:
        """The C library, whose landlock_restrict_self fails."""

        def __init__(self):
            self.libc = real_libc()
            self.prctl = self.libc.prctl

        def syscall(self, number, *arguments):
            if number == confine.SYS_RESTRICT:
                ctypes.set_errno(errno.EPERM)
                return -1
            return self.libc.syscall(number, *arguments)

    confine._libc = Failing

if os.environ.get("CONFINE_TEST_SEATBELT"):
    sys.platform = "darwin"
    confine.SANDBOX_EXEC = os.environ["CONFINE_TEST_SEATBELT"]
    answer = os.environ.get("CONFINE_TEST_SANDBOXED", "0")

    def sandbox_check(pid, operation, kind):
        """The Mac's call, asked of this process and of no one operation."""
        assert (pid, operation, kind) == (os.getpid(), None, 0)
        return int(answer)

    class Mac:
        """The C library of a Mac."""

        def __init__(self):
            if answer != "missing":
                self.sandbox_check = sandbox_check

    confine._libc = Mac

if os.environ.get("CONFINE_TEST_PLATFORM"):
    sys.platform = os.environ["CONFINE_TEST_PLATFORM"]

if os.environ.get("CONFINE_TEST_CALL_ENDED"):
    ended = os.environ["CONFINE_TEST_CALL_ENDED"]
    real_flock = confine.fcntl.flock

    def flock(fd, operation):
        """The lock, taken once the guard, which held it, has removed the call and let go."""
        for path in (ended, ended[:-len("json")] + "lock"):
            os.unlink(path)
        real_flock(fd, operation)

    confine.fcntl.flock = flock

sys.exit(confine.main(sys.argv[1:]))
