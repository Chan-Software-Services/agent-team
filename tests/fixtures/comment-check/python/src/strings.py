import os

"""A string after the module's first statement."""

NAME = """An assigned string."""


class Holder:
    value = 1
    """A string after a class attribute."""


def second():
    pass
    """A string after a function's first statement."""


def two_in_one():
    """The first of two""", """strings in one statement."""


def wrapped():
    print("""An argument.""")


if os:
    """The first statement of an if block."""

for _ in ():
    """The first statement of a loop."""
