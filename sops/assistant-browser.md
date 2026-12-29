# SOP: the assistant's browser

The commands the assistant drives its browser with, `chrome-devtools-axi` in an axi session of its own, for a page it reads or walks with Daniel.
`roles/assistant.md` points here, and its "The browser" section holds the limits: which pages it opens, what it never does on them, where its files go and when a window is visible.

## Open and walk a page

- `chrome-devtools-axi open <url>`, the address written out in the call: it starts the browser when none runs, headless and signed in nowhere.
- `chrome-devtools-axi snapshot` lists the page's elements with their uids, which `click @<uid>` and `fill @<uid> <text>` take.
- Run one command per step, its words written out in the call: the command guard passes only the plain forms its refusal names, so no `run`, `upload`, `setup` or `update`, and no address for `open` or `newpage` but `http://` and `https://`.
- `chrome-devtools-axi --help` lists the rest.

## Screenshots

- `chrome-devtools-axi screenshot ~/.local/state/agent-team/assistant-files/<name>.png`, the path unquoted, then attach the file to your reply in the topic's thread.

## A visible window

- When Daniel asks for one, run `chrome-devtools-axi stop`, then `CHROME_DEVTOOLS_AXI_HEADED=1 chrome-devtools-axi open <url>`.
- When it cannot start for want of a display, tell Daniel and go on headless, with a plain `chrome-devtools-axi open <url>`.

## When the walk ends

- Run `chrome-devtools-axi stop`, which ends the browser.
