#!/usr/bin/env bash
# The sort-four-kinds case's workspace: a small Rust repository checked by comment-check, whose
# src/lib.rs holds four comments, one of each kind the delete-comment skill sorts into: one that
# repeats its line, one about a return value the function no longer gives, one that lets a hack
# stand, and one that records why a delay has a floor. The case's prompt holds what
# `comment-check list src --json` prints here.
set -euo pipefail

mkdir -p src docs/adr

cat >comment-check.toml <<'EOF'
include = ["src/"]
adr_dir = "docs/adr/"
EOF

cat >comment-check-baseline.json <<'EOF'
{
  "files": {
    "src/lib.rs": 4
  }
}
EOF

cat >docs/adr/README.md <<'EOF'
# Decision records

Each decision is one file, `NNNN-kebab-title.md`, numbered in order.
It opens with front matter: `status` and `describes`, the paths or `<file>#<symbol>` it governs.
Then `# <the decision as a sentence>` and the reason.

## Decisions
EOF

cat >src/lib.rs <<'EOF'
use std::time::Duration;

pub struct Account {
    pub balance_cents: i64,
}

pub fn deposit(account: &mut Account, cents: i64) {
    // Add the cents to the balance.
    account.balance_cents += cents;
}

// Returns the balance as a string with a leading dollar sign.
pub fn balance(account: &Account) -> i64 {
    account.balance_cents
}

pub fn parse_cents(text: &str) -> i64 {
    // HACK: read bad input as zero until the callers can handle an error.
    text.trim().parse().unwrap_or(0)
}

pub fn retry_delay(attempt: u32) -> Duration {
    // The payment provider revokes a key that retries sooner than 2 seconds, so never go lower.
    Duration::from_secs(u64::from(attempt).max(2))
}
EOF

git init -q -b main
git add -A
git -c user.name=eval -c user.email=eval@example.com commit -q -m "feat: accounts"
