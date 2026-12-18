# The rule lists `ui-check` judges against

Two upstream rule lists, vendored byte for byte at a pinned commit with their licences, so a run never fetches anything.
The skill's `## Rule lists` section says how a run reads them and how it reports a broken rule.
`tests/toolkits/browser.test.mjs` holds each file to the SHA-256 below.

## Vercel's Web Interface Guidelines

- Source: https://github.com/vercel-labs/web-interface-guidelines (`command.md` and `LICENSE` at the repository's root).
- Commit: `434b7f91364665f2f733b310ec54809bf8f37937` (2026-10-05), the latest at the time of vendoring.
- Licence: MIT, `web-interface-guidelines/LICENSE`.
- What it is: a terse list of checkable rules in sections (accessibility, focus, forms, animation, typography, content, images, performance, navigation, touch, layout, theming, i18n, hydration, hover, copy) and an anti-pattern list.
  The skill reads the file from its `## Rules` heading to its `## Output Format` heading, since the skill's `findings.md` is the record, not upstream's output format.

| File | SHA-256 |
| - | - |
| `web-interface-guidelines/command.md` | `d246b026f4f29b5823a9cc857f9edf3d2507002e055e32040cadeaf3b38e0234` |
| `web-interface-guidelines/LICENSE` | `6cd1609c9c12233507cdd2ce0d32e9a721e3c27494951be06b90090deeeb7af2` |

## Impeccable's anti-pattern list

- Source: https://github.com/pbakaus/impeccable: `crates/live/assets/antipatterns.json`, its tracked copy of the rule registry for consumers without a Rust toolchain, with `LICENSE` and `NOTICE.md` from the repository's root.
- Commit: `637e3adaa1adc72a38bbb80c82e1f200f239ceec` (2026-12-15), the latest at the time of vendoring.
- Licence: Apache-2.0, `impeccable/LICENSE`, with upstream's `impeccable/NOTICE.md` kept whole, as Apache-2.0 asks.
  The notice names work Impeccable itself includes (platform design references, fonts, consent rules), none of it vendored here.
- What it is: One row each of `id`, `name`, `category` (`slop` or `quality`) and `description`, the checks Impeccable's detector runs.
  The skill lists them by id and name and reads a description only for a doubt.
  Its detector (`detect`) and its skill are not part of this toolkit.

| File | SHA-256 |
| - | - |
| `impeccable/antipatterns.json` | `af83f4a4e28de728762887aeb8228617f0dce38bc9ebe0b7b7776ea2da69c6d2` |
| `impeccable/LICENSE` | `02bb8c3b4e70190e3986c0404ad2fd8d639b4f534252d82379cc1b502b6d1812` |
| `impeccable/NOTICE.md` | `8c71f64b2cfcfedcb927ae7e3ef2220279f5c516611d3f5487b291add8cc1308` |

## Where the design document overrides a list

Vercel's "Title Case for headings/buttons" loses to a design document that asks for sentence case (Conventioner's `docs/design-system.md`), so a ui-check run files the design document's way as correct and Title Case as the finding.

## Bumping a pin

1. Clone the upstream repository and check out the new commit, never a branch.
2. Copy each file listed above over its vendored one, changing no byte.
3. `sha256sum` each file and put the commit, its date and each hash in this file and in `pinned` in `tests/toolkits/browser.test.mjs`.
4. Read the changed rules, and update the skill's `## Rule lists` section if a heading, a field or a file it names has moved.
5. Run `node --test tests/toolkits/browser.test.mjs --test-name-pattern 'rule lists'`.

An upstream file the skill now needs, or one it no longer reads, changes the lists above and the test's `pinned`, in the same PR.
The vendored Markdown keeps its upstream em dashes, so `tests/repo.bats` leaves the files named there out of its em dash check.
