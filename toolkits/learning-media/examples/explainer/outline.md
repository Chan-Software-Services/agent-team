# Binary search: outline

Title: Binary search.
Subtitle: How to find one item in a sorted list of a million by looking at only twenty of them.

1. Guess the middle: the higher-or-lower number game, then the same move on a sorted list.
2. Watch the range halve: Figure 1, the demo, where the reader types a target and presses Step.
3. How many steps: the formula, at most the base-2 logarithm of n rounded down, plus one; 5 for sixteen items, 20 for a million.
4. What it needs: a sorted list, and a way to reach the middle item in one move.
