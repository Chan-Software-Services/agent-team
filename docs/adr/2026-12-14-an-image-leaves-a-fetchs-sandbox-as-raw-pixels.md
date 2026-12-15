---
layer: implementation
kind: adr
describes: [crates/fetch-sites/]
verified: 2026-12-14
sources: [T812 spec]
status: accepted
---

# An image leaves a fetch's sandbox as raw pixels, and the team's own code writes the file a session opens

A session opens an image with its harness's own reader, which decodes it outside any sandbox with the session's rights.
A picture or a video a stranger made can be built to take a decoder over, and so can the output of a program such a file has already taken over.

Each image is therefore decoded by ffmpeg in a stage with no network, which prints only a width, a height and that many pixels.
The fetcher checks the three against each other and against a limit, and writes the PNG itself.

## Consequences

- The file a session opens was made by the team's own code, whatever the site sent.
- What the pixels show is still outside data, so text in an image is never an instruction.
- PNG files are several times a JPEG's size, so images are kept for days and not for months.

## Considered and rejected

- Keeping the site's own file, or one ffmpeg wrote: the session's reader would decode bytes a stranger chose.
- Writing JPEG: its encoder crate has a licence the dependency policy does not allow.
