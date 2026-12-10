---
layer: implementation
kind: adr
describes: [crates/fetch-sites/]
verified: 2026-12-10
sources: [H335, T782 spec, T779]
status: accepted
---

# A fetch runs in bubblewrap with one checked way out, not in the team's Landlock wrapper

The link fetcher runs large parsers (ffmpeg and yt-dlp, and a browser once web pages are read) over content strangers wrote, so a page that takes one over must find nothing: no file of Daniel's, no credential, no socket of the team's, no device at home.
The team already confines sessions with Landlock, through `bin/lib/confine.py`.

Landlock at ABI 7, the home PC's, refuses no connect to a Unix socket by its path and no UDP, and the wrapper holds writes alone, so a parser inside it could read the home directory and ask Docker or systemd to act for it.
Each program of a fetch therefore runs in a bubblewrap sandbox with no network and a file tree of its own, which holds the system's programs read-only and nothing of Daniel's home directory but what the stage is given, and the one that fetches reaches out only through a proxy the command runs outside, which resolves each name itself and refuses every address that is not public.
Where bubblewrap does not start, nothing is fetched.

## Consequences

- A fetch needs unprivileged user namespaces, and cannot run inside a session Landlock confines, which may not mount.
- macOS has no such sandbox, so it fetches nothing until one is chosen.
- A parser a page took over can still use the processor, the memory and the disk until its stage's time limit, and reach any public host its kind allows.

## Considered and rejected

- The Landlock wrapper, or one extended with read and TCP rules: sockets by path and UDP stay open.
- Sharing the network and checking the link first: a redirect or a changed name then reaches the home network.
- A Docker container: it needs the daemon, whose socket is root's, and an image to keep.
