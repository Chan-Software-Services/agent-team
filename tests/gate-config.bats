#!/usr/bin/env bats
# bin/lib/gate-config.awk: ~/.no-mistakes/config.yaml's agent_path_override.opencode, read for
# team-doctor's gate-agent line and set by team-bootstrap's tools stage, every other byte of
# the file kept; and agent_args_override's list for one agent and one scalar by its path, read for
# that line, with a top-level key's names. The configs here hold a fake token, which no read may
# print.

load helpers/common

setup() {
  sandbox
  config=$BATS_TEST_TMPDIR/config.yaml
  wrapper=/Users/someone/.no-mistakes/bin/opencode-gate
}

# The key's value in $config.
read_key() {
  awk -f "$REPO_ROOT/bin/lib/gate-config.awk" "$config"
}

# $config with the key set to $wrapper, into $BATS_TEST_TMPDIR/out; extra arguments go to awk.
set_key() {
  awk -v set="$wrapper" "$@" -f "$REPO_ROOT/bin/lib/gate-config.awk" "$config" >"$BATS_TEST_TMPDIR/out"
}

@test "in block form the opencode line's value is replaced, its indent and comment kept, and nothing else changes" {
  printf '%s\n' 'agent: opencode' 'api_token: fake-token-123' 'agent_path_override:' \
    '    claude: /usr/bin/claude' '    opencode: "/home/danielc/.no-mistakes/bin/opencode-gate"  # the gate'"'"'s' \
    '' '# model routing' 'agent_model:' '  opencode:' '    review: deepseek/deepseek-flash' >"$config"
  run -0 read_key
  assert_equal "$output" /home/danielc/.no-mistakes/bin/opencode-gate
  set_key
  assert_equal "$(diff "$config" "$BATS_TEST_TMPDIR/out" || true)" "5c5
<     opencode: \"/home/danielc/.no-mistakes/bin/opencode-gate\"  # the gate's
---
>     opencode: $wrapper  # the gate's"
  cp "$BATS_TEST_TMPDIR/out" "$config"
  run -0 read_key
  assert_equal "$output" "$wrapper"
}

@test "a block without an opencode line gains one under its header, at its children's indent" {
  printf '%s\n' 'agent_path_override:' '    claude: /usr/bin/claude' 'agent_model:' '  opencode:' '    review: x' >"$config"
  run -0 read_key
  assert_equal "$output" ""
  set_key
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" "agent_path_override:
    opencode: $wrapper
    claude: /usr/bin/claude
agent_model:
  opencode:
    review: x"
  # An empty block: two spaces.
  printf '%s\n' 'agent_path_override:  # wrappers' 'log_level: info' >"$config"
  set_key
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" "agent_path_override:  # wrappers
  opencode: $wrapper
log_level: info"
}

@test "a flow mapping on one line has its opencode value replaced, or gains one" {
  printf '%s\n' 'agent: opencode' "agent_path_override: {codex: /x/codex, opencode: '/old' } # wrappers" >"$config"
  run -0 read_key
  assert_equal "$output" /old
  set_key
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" "agent: opencode
agent_path_override: {codex: /x/codex, opencode: $wrapper } # wrappers"
  printf '%s\n' 'agent_path_override: {codex: /x/codex}' >"$config"
  set_key
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" "agent_path_override: {opencode: $wrapper, codex: /x/codex}"
  printf '%s\n' 'agent_path_override: { }' >"$config"
  set_key
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" "agent_path_override: {opencode: $wrapper}"
}

@test "a config without the key has it appended, and a file without a last newline keeps that" {
  printf 'agent: opencode\napi_token: fake-token-123' >"$config"
  run -0 read_key
  assert_equal "$output" ""
  set_key
  assert_equal "$(od -c "$BATS_TEST_TMPDIR/out")" "$(printf 'agent: opencode\napi_token: fake-token-123\nagent_path_override:\n  opencode: %s\n' "$wrapper" | od -c)"
  printf 'agent_path_override:\n  opencode: /old\napi_token: fake-token-123' >"$config"
  set_key -v eol=0
  assert_equal "$(od -c "$BATS_TEST_TMPDIR/out")" "$(printf 'agent_path_override:\n  opencode: %s\napi_token: fake-token-123' "$wrapper" | od -c)"
  : >"$config"
  set_key
  assert_equal "$(cat "$BATS_TEST_TMPDIR/out")" "agent_path_override:
  opencode: $wrapper"
}

@test "a path that needs quotes is double-quoted, and reads back" {
  wrapper='/Users/some one/.no-mistakes/bin/opencode-gate'
  printf '%s\n' 'agent_path_override:' '  opencode: /old' >"$config"
  set_key
  assert_equal "$(tail -n1 "$BATS_TEST_TMPDIR/out")" "  opencode: \"$wrapper\""
  cp "$BATS_TEST_TMPDIR/out" "$config"
  run -0 read_key
  assert_equal "$output" "$wrapper"
}

@test "a flow mapping over several lines, a scalar, or a path with a quote is refused with exit 3" {
  printf '%s\n' 'agent_path_override: {codex: /x,' '  opencode: /old}' >"$config"
  run -3 set_key
  printf '%s\n' 'agent_path_override: null' >"$config"
  run -3 set_key
  run -0 read_key
  assert_equal "$output" ""
  printf '%s\n' 'agent_path_override:' '  opencode: /old' >"$config"
  wrapper='/Users/a"b/opencode-gate'
  run -3 set_key
}

# agent_args_override.<agent>'s items in $config, one per line.
read_args() {
  awk -v args="${1:-claude}" -f "$REPO_ROOT/bin/lib/gate-config.awk" "$config"
}

@test "agent_args_override's list for an agent is read in block form, one item per line, quotes and comments dropped" {
  printf '%s\n' 'agent: claude' 'api_token: fake-token-123' 'agent_args_override:' '  codex:' '    - -c' \
    '    - service_tier="priority"' '  claude:' '    - --setting-sources  # not the user' '' '    # the sources' \
    "    - 'project,local'" '    - "--strict-mcp-config"' 'log_level: info' '  - stray' >"$config"
  run -0 read_args
  assert_equal "$output" "--setting-sources
project,local
--strict-mcp-config"
  run -0 read_args codex
  assert_equal "$output" '-c
service_tier="priority"'
  # The list may sit at its key's own indent, as YAML allows.
  printf '%s\n' 'agent_args_override:' '  claude:' '  - --strict-mcp-config' '  opencode:' '  - --x' >"$config"
  run -0 read_args
  assert_equal "$output" --strict-mcp-config
  # No such agent, no such key, an empty list: nothing.
  run -0 read_args grok
  assert_equal "$output" ""
  printf '%s\n' 'agent: claude' 'agent_path_override:' '  claude:' '    - --strict-mcp-config' >"$config"
  run -0 read_args
  assert_equal "$output" ""
  printf '%s\n' 'agent_args_override:' '  claude: []' >"$config"
  run -0 read_args
  assert_equal "$output" ""
}

@test "agent_args_override's list is read in flow form, split on its commas as YAML does outside quotes" {
  printf '%s\n' 'agent_args_override:' '  claude: [--setting-sources, "project,local", --strict-mcp-config] # isolated' >"$config"
  run -0 read_args
  assert_equal "$output" "--setting-sources
project,local
--strict-mcp-config"
  # Unquoted, project,local is two items, as no-mistakes' YAML reads it.
  printf '%s\n' 'agent_args_override: {codex: [-c, x], claude: [--setting-sources, project,local, --strict-mcp-config]}' >"$config"
  run -0 read_args
  assert_equal "$output" "--setting-sources
project
local
--strict-mcp-config"
  run -0 read_args codex
  assert_equal "$output" "-c
x"
  printf '%s\n' 'agent_args_override: {codex: [-c, x]}' >"$config"
  run -0 read_args
  assert_equal "$output" ""
}

@test "agent_args_override in a form the read leaves to Daniel exits 3 and prints nothing" {
  printf '%s\n' 'agent_args_override:' '  claude: [--setting-sources,' '    project]' >"$config"
  run -3 read_args
  assert_equal "$output" ""
  printf '%s\n' 'agent_args_override: {claude: [--x],' '  codex: []}' >"$config"
  run -3 read_args
  printf '%s\n' 'agent_args_override:' '  claude: --strict-mcp-config' >"$config"
  run -3 read_args
  printf '%s\n' 'agent_args_override: null' >"$config"
  run -3 read_args
  printf '%s\n' 'agent_args_override: {claude: --x}' >"$config"
  run -3 read_args
}

@test "a top-level key of the agent's name after agent_args_override is not its child" {
  printf '%s\n' 'agent: claude' 'agent_args_override:' 'claude: [--setting-sources, project, --strict-mcp-config]' >"$config"
  run -0 read_args
  assert_equal "$output" ""
  printf '%s\n' 'agent: claude' 'agent_args_override:' '  codex: [-c, x]' 'claude: [--setting-sources, project]' >"$config"
  run -0 read_args
  assert_equal "$output" ""
  printf '%s\n' 'agent: claude' 'agent_args_override:' 'claude:' '  - --strict-mcp-config' >"$config"
  run -0 read_args
  assert_equal "$output" ""
}

@test "in a flow mapping only the agent's own key at its top level is read, never one in a comment or a nested list" {
  printf '%s\n' 'agent_args_override: {codex: [-c]} # , claude: [--setting-sources, project, --strict-mcp-config]' >"$config"
  run -0 read_args
  assert_equal "$output" ""
  printf '%s\n' 'agent_args_override: {codex: [-c, claude: [--setting-sources, project, --strict-mcp-config]]}' >"$config"
  run -0 read_args
  assert_equal "$output" ""
  printf '%s\n' "agent_args_override: {codex: ['x, claude: [--y]'], claude: [--strict-mcp-config]}" >"$config"
  run -0 read_args
  assert_equal "$output" --strict-mcp-config
  printf '%s\n' 'agent_args_override: {"claude": [--strict-mcp-config]}' >"$config"
  run -0 read_args
  assert_equal "$output" --strict-mcp-config
}

@test "a comment inside a one-line flow collection leaves it open on its line, which exits 3" {
  printf '%s\n' 'agent: claude' 'agent_args_override: {codex: [-c] # , claude: [--setting-sources, project, --strict-mcp-config]}' '  }' >"$config"
  run -3 read_args
  assert_equal "$output" ""
  printf '%s\n' 'agent: claude' 'agent_args_override: {claude: [--strict-mcp-config # , --setting-sources, project]}' '  ]}' >"$config"
  run -3 read_args
  assert_equal "$output" ""
  printf '%s\n' 'agent: claude' 'agent_args_override:' '  claude: [--strict-mcp-config # , --setting-sources, project]' '    ]' >"$config"
  run -3 read_args
  assert_equal "$output" ""
  # A # in a quoted item, or with no blank before it, is no comment.
  printf '%s\n' 'agent_args_override: {claude: ["a #b", c#d]}' >"$config"
  run -0 read_args
  assert_equal "$output" "a #b
c#d"
}

# The scalar at the path $1 in $config.
read_scalar() {
  awk -v get="$1" -f "$REPO_ROOT/bin/lib/gate-config.awk" "$config"
}

@test "a scalar is read by its path in block form and in a one-line flow mapping, quotes and comments dropped, and nothing else of the file" {
  printf '%s\n' 'agent: claude' 'api_token: fake-token-123' 'agent_config:' '  codex:' '    model: gpt-x' \
    '  # the gate' '' '  claude:' '      effort: high' '      model: claude-haiku-5-5 # every step' 'review_agents:' \
    '  reviewer:' '    agent: claude' "    model: 'claude-opus-5-5'" '  "fixer":' '    agent: "claude"' 'model: top' >"$config"
  run -0 read_scalar agent_config.claude.model
  assert_equal "$output" claude-haiku-5-5
  run -0 read_scalar agent_config.codex.model
  assert_equal "$output" gpt-x
  run -0 read_scalar review_agents.reviewer.model
  assert_equal "$output" claude-opus-5-5
  run -0 read_scalar review_agents.fixer.agent
  assert_equal "$output" claude
  run -0 read_scalar agent
  assert_equal "$output" claude
  # A key that is not set, at any step of the path, or under another parent: nothing.
  run -0 read_scalar review_agents.fixer.model
  assert_equal "$output" ""
  run -0 read_scalar review_agents.fixer_after_round.agent
  assert_equal "$output" ""
  run -0 read_scalar agent_model.opencode.review
  assert_equal "$output" ""
  run -0 read_scalar agent_config.codex.effort
  assert_equal "$output" ""
  # A key of the name deeper than the mapping's own children is not it.
  printf '%s\n' 'agent_config:' '  codex:' '    claude:' '      model: nested' '  pi:' '    model: pi-x' >"$config"
  run -0 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  run -0 read_scalar agent_config.pi.model
  assert_equal "$output" pi-x

  # The flow form, on one line, at the top or under a block key.
  printf '%s\n' 'api_token: fake-token-123' 'agent_config: {codex: {model: gpt-x}, claude: {effort: high, model: "claude-haiku-5-5"}} # steps' \
    'review_agents:' '  reviewer: {agent: claude, model: claude-opus-5-5}' "  fixer: { model: 'a, b' , agent: claude }" >"$config"
  run -0 read_scalar agent_config.claude.model
  assert_equal "$output" claude-haiku-5-5
  run -0 read_scalar agent_config.claude.effort
  assert_equal "$output" high
  run -0 read_scalar review_agents.reviewer.model
  assert_equal "$output" claude-opus-5-5
  run -0 read_scalar review_agents.fixer.model
  assert_equal "$output" "a, b"
  run -0 read_scalar review_agents.fixer.agent
  assert_equal "$output" claude
  run -0 read_scalar agent_config.pi.model
  assert_equal "$output" ""
  run -0 read_scalar review_agents.reviewer.effort
  assert_equal "$output" ""
}

@test "a scalar's read refuses a form it leaves to Daniel, printing nothing" {
  local path
  # A collection where the name should be, in block or flow form.
  printf '%s\n' 'api_token: fake-token-123' 'agent_config:' '  claude:' '    model:' '      - a' 'review_agents: {reviewer: {agent: [claude], model: {name: x}}}' >"$config"
  for path in agent_config.claude.model agent_config.claude agent_config review_agents.reviewer.agent review_agents.reviewer.model review_agents.reviewer; do
    run -3 read_scalar "$path"
    assert_equal "$output" ""
  done
  # A name where a mapping should be, an anchor, an alias, a tag or a block scalar.
  printf '%s\n' 'agent_config: claude' 'review_agents:' '  reviewer: &role' '    agent: claude' '  fixer: *role' \
    'agent_model:' '  opencode:' '    review: !!str x' '    fix: |' '      x' '    test: &t deepseek/x' >"$config"
  for path in agent_config.claude.model review_agents.reviewer.agent review_agents.fixer.agent agent_model.opencode.review agent_model.opencode.fix agent_model.opencode.test; do
    run -3 read_scalar "$path"
    assert_equal "$output" ""
  done
  # A flow collection that does not close on its line: its own, or one before the name in its block,
  # whose later lines may not be the block's.
  printf '%s\n' 'agent_config: {claude: {model: claude-haiku-5-5' '  }}' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  printf '%s\n' 'agent_config: {claude: {effort: high # , model: claude-haiku-5-5}}' '  }}' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  printf '%s\n' 'agent_config:' '  codex: {model: gpt-x,' '  claude: {model: inside}}' '  claude:' '    model: claude-haiku-5-5' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  printf '%s\n' 'agent_config:' '  the codex: &c {model: gpt-x,' '  claude: {model: inside}}' '  claude:' '    model: claude-haiku-5-5' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  # One after the name is not read at all.
  printf '%s\n' 'agent_config:' '  claude:' '    model: claude-haiku-5-5' '  codex: {model: gpt-x,' '    effort: low}' >"$config"
  run -0 read_scalar agent_config.claude.model
  assert_equal "$output" claude-haiku-5-5
}

@test "a scalar's read ends unread on a line it cannot name where it searches, printing nothing" {
  local path
  local block=('agent_config:' '  claude:' '    model: claude-haiku-5-5' 'review_agents:' '  reviewer:' '    agent: claude'
    '    model: claude-opus-5-5' '  fixer:' '    agent: claude' '    model: claude-opus-5-5')
  # A mapping written on the line under its key: the key's own read is unread, and a read that
  # does not go through it is not.
  printf '%s\n' "${block[@]}" '  fixer_after_round:' '    {agent: codex, model: gpt-x}' >"$config"
  for path in review_agents.fixer_after_round.agent review_agents.fixer_after_round.model; do
    run -3 read_scalar "$path"
    assert_equal "$output" ""
  done
  run -0 read_scalar review_agents.reviewer.agent
  assert_equal "$output" claude
  printf '%s\n' 'review_agents:' '  reviewer:' '    {agent: codex, model: gpt-x}' >"$config"
  run -3 read_scalar review_agents.reviewer.agent
  assert_equal "$output" ""
  printf '%s\n' 'agent_config:' '  {claude: {model: claude-haiku-5-5}}' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  # A blank before a key's colon, among a mapping's children or at the top level.
  printf '%s\n' "${block[@]}" '  fixer_after_round : {agent: codex, model: gpt-x}' >"$config"
  for path in review_agents.fixer_after_round.agent review_agents.reviewer.agent; do
    run -3 read_scalar "$path"
    assert_equal "$output" ""
  done
  run -0 read_scalar agent_config.claude.model
  assert_equal "$output" claude-haiku-5-5
  printf '%s\n' 'agent_config: {claude: {model: claude-haiku-5-5}}' 'review_agents : {fixer_after_round: {agent: codex}}' >"$config"
  for path in review_agents.fixer_after_round.agent agent_config.claude.model; do
    run -3 read_scalar "$path"
    assert_equal "$output" ""
  done
  # A list item or a bare name among a mapping's keys, and a line between two levels.
  printf '%s\n' 'agent_config:' '  - claude' '  claude:' '    model: claude-haiku-5-5' >"$config"
  run -3 read_scalar agent_config.claude.model
  printf '%s\n' 'agent_config:' '  claude:' '    claude-haiku-5-5' '    model: claude-haiku-5-5' >"$config"
  run -3 read_scalar agent_config.claude.model
  printf '%s\n' 'agent_config:' '    codex:' '      model: gpt-x' '  claude:' '    model: claude-haiku-5-5' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
}

@test "a scalar's read ends unread on a key given twice or a tab in the indentation, printing nothing" {
  # A second key of the name sought: at the top level, among a mapping's children, in a flow
  # mapping.
  printf '%s\n' 'agent_config: {claude: {model: claude-haiku-5-5}}' 'review_agents: {reviewer: {agent: claude}}' \
    'agent_config: {opencode: {model: deepseek/x}}' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  run -0 read_scalar review_agents.reviewer.agent
  assert_equal "$output" claude
  printf '%s\n' 'agent_config:' '  claude:' '    model: claude-haiku-5-5' '  codex:' '    model: gpt-x' '  "claude":' '    model: other' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  run -0 read_scalar agent_config.codex.model
  assert_equal "$output" gpt-x
  printf '%s\n' 'agent_config:' '  claude:' '    model: claude-haiku-5-5' '    effort: high' '    model: other' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  printf '%s\n' 'agent_config: {claude: {model: claude-haiku-5-5}, claude: {model: other}}' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  printf '%s\n' 'agent_config: {claude: {model: claude-haiku-5-5, effort: high, model: other}}' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  # A tab in the indentation of the mapping read; a comment line indented with one is no entry.
  printf 'agent_config:\n\tclaude:\n\t\tmodel: claude-haiku-5-5\n' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  printf 'agent_config:\n  claude:\n  \tmodel: claude-haiku-5-5\n' >"$config"
  run -3 read_scalar agent_config.claude.model
  assert_equal "$output" ""
  printf 'agent_config:\n\t# the gate\n  claude:\n    model: claude-haiku-5-5\n' >"$config"
  run -0 read_scalar agent_config.claude.model
  assert_equal "$output" claude-haiku-5-5
}

# The names of the top-level key $1 in $config, one per line.
read_names() {
  awk -v names="$1" -f "$REPO_ROOT/bin/lib/gate-config.awk" "$config"
}

@test "a top-level key's names are read as one name, a one-line list or a block list, and no comment is printed" {
  printf '%s\n' '# the gate fake-token-123' 'api_token: fake-token-123' 'agent: "claude" # fake-token-123' >"$config"
  run -0 read_names agent
  assert_equal "$output" claude
  printf '%s\n' "agent: [claude, 'opencode'] # fake-token-123" >"$config"
  run -0 read_names agent
  assert_equal "$output" "claude
opencode"
  printf '%s\n' 'agent: # fake-token-123' '  # fake-token-123' '' '  - opencode' '  - "codex" # fake-token-123' 'log_level: info' >"$config"
  run -0 read_names agent
  assert_equal "$output" "opencode
codex"
  # No such key, no value, an empty list: nothing.
  printf '%s\n' 'review:' '  agent: claude' >"$config"
  run -0 read_names agent
  assert_equal "$output" ""
  printf '%s\n' 'agent:' 'log_level: info' >"$config"
  run -0 read_names agent
  assert_equal "$output" ""
  printf '%s\n' 'agent: []' >"$config"
  run -0 read_names agent
  assert_equal "$output" ""
}

@test "a top-level key's names end unread on a form the read leaves to Daniel, printing nothing" {
  local form
  # A name on the line under the key, a mapping, a list over several lines or of collections, an
  # anchor, the key given twice, a top-level line that is no plain key, a tab in the indentation.
  for form in 'agent:\n  opencode\n' 'agent:\n  opencode: x\n' 'agent: {opencode: x}\n' 'agent: [claude,\n  opencode]\n' \
    'agent:\n  - [claude]\n' 'agent: [[claude]]\n' 'agent: &a claude\n' 'agent: *a\n' 'agent:\n  - &a claude\n' \
    'agent: claude\nlog_level: info\nagent: opencode\n' 'agent : claude\n' 'agent: claude\n- opencode\n' \
    'agent:\n\t- claude\n' 'agent:\n  - claude\n \t- opencode\n'; do
    # shellcheck disable=SC2059 # each form is a printf format, written above
    printf "$form" >"$config"
    run -3 read_names agent
    assert_equal "$output" ""
  done
}
