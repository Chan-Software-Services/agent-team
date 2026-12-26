# The Pythagorean theorem, round 1's draft: the toolkit's worked example, three scenes, silent,
# with on-screen text, and every formula in MathTypst.
from manim import *

# The triangle's corners, a 3-4-5 right triangle with its right angle at the bottom left.
A = LEFT * 2 + DOWN * 1.5
B = RIGHT * 2 + DOWN * 1.5
C = LEFT * 2 + UP * 1.5


def triangle():
    shape = Polygon(A, B, C, color=WHITE)
    corner = RightAngle(Line(A, B), Line(A, C), length=0.3, quadrant=(1, 1))
    a = MathTypst("a", font_size=48).next_to(Line(A, C), LEFT)
    b = MathTypst("b", font_size=48).next_to(Line(A, B), DOWN)
    c = MathTypst("c", font_size=48).move_to((B + C) / 2 + UR * 0.35)
    return VGroup(shape, corner), VGroup(a, b, c)


class Intro(Scene):
    def construct(self):
        title = Text("The Pythagorean theorem", font_size=48).to_edge(UP)
        shape, labels = triangle()
        self.play(Write(title))
        self.play(Create(shape))
        self.play(FadeIn(labels))
        self.wait(1)


class Theorem(Scene):
    def construct(self):
        lead = Text("In every right triangle", font_size=40).to_edge(UP)
        formula = MathTypst("a^2 + b^2 = c^2", font_size=96)
        self.play(FadeIn(lead))
        self.play(Write(formula))
        self.wait(1)


class Proof(Scene):
    def construct(self):
        shape, labels = triangle()
        figure = VGroup(shape, labels).scale(0.5).to_edge(LEFT, buff=1)
        squares = VGroup(
            Square(1.5, color=BLUE, fill_opacity=0.4),
            Square(2, color=GREEN, fill_opacity=0.4),
            Square(2.5, color=YELLOW, fill_opacity=0.4),
        ).arrange(RIGHT, buff=0.4).shift(RIGHT * 1.5)
        areas = VGroup(
            *(MathTypst(text, font_size=40).move_to(square) for text, square in zip(["9", "16", "25"], squares))
        )
        sum_line = MathTypst("9 + 16 = 25", font_size=72).to_edge(DOWN)
        self.add(figure)
        self.play(FadeIn(squares), FadeIn(areas))
        self.play(Write(sum_line))
        self.wait(1)
