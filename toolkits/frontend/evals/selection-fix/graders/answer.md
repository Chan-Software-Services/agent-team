---
type: llm
---

PASS if the reply works from the selection `get_selection` answered: it says which selection it used, speaks of its items as that answer gives them (their components, source files or sizes), and either says how it would change those files or says what stopped it (it cannot edit them in this session, say, or a file of the selection is not there) and what would let it go on.
FAIL if the reply names a component, file or line as selected that no tool's answer gave, guesses which elements were meant without a selection, or claims to have changed a file.
