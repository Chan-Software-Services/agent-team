LIMIT = 1
typed: int = 2
first, second = 1, 2
outermost = middlemost = innermost = 3


def a_function():
    local = 1


class Outer:
    attribute = 1

    class Middle:
        def inner(self):
            pass

    @property
    def nested(self):
        pass


def loose():
    pass


if LIMIT:
    conditional = 1
