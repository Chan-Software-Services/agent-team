---
layer: implementation
kind: adr
describes: [servers/look/]
verified: 2026-12-28
sources: [H536, T1094 Q1]
status: accepted
---

# A prototype reaches Daniel's browser as data that the team's script draws

Daniel wants to click around in a prototype that an agent drew, on any device, with nothing sent anywhere.
Pictures of a browser on the host would run nothing of it on their device, as the walk view does for an app with sessions in it, but each press waits, and a prototype exists to show how a thing feels.

So the page runs in Daniel's own browser, and an agent writes no code for it: a prototype is a tree of elements, a style sheet and named states.
The team's one script builds it from a list of allowed elements and attributes, in a sandboxed frame of a page of the team's, reached over the private network with a key.
The frame's headers allow that script alone, by its hash, and no load.

The list is the first wall: no element or attribute on it goes to, submits to or hints at an address.
CSS and SVG paint are free text, so an address can be written there, in a `url()`; for those the headers are the first wall.

## Consequences

- A prototype has made-up data only, and no script, frame, storage, form submission or link that leads anywhere; what needs more is drawn over the real app.
- The list grows only by an element or attribute that can name no address, or whose address the headers keep from loading, as they do for CSS and SVG paint.
- The tests try a list of ways out in three browser engines, and a new way out is a new case there.

## Considered and rejected

- A file sent in the thread: it would run with none of these limits.
- Live pictures, as a walk has: safer still, and too slow to judge how a control feels.
- The agent's own script in the sandboxed frame, with headers that load nothing: `dns-prefetch` and `preconnect` hints still got out, no header stops them, and WebRTC had to be taken away by hand.
