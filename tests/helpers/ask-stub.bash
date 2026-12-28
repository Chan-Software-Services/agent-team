# The stub of team ask and team post, for a test file that loads helpers/common and a sandbox first:
# helpers/team-next.bash's or helpers/merge.bash's.

# ask_stub [<status> <last line>]: run_bin runs from a code checkout (CODE_CHECKOUT when the test
# made one, else a copy of bin/ made here) whose team launcher is the logging stub, the real one
# kept as bin/team-launcher, which runs every call but team ask and team post: each team ask keeps
# its question file's text as $STUB_FIXTURES/question-<n>, the n-th call's, then exits 0 having
# appended the task's asked of its id to the ledger and an attachment-posted of each --attach, as
# team ask logs them, or with <status> having printed a line and then <last line> on stderr. A team
# post does the same with post-<n> and no asked, and ends as post_ends says. Their calls are
# ask_calls and post_calls.
ask_stub() {
  if [[ -z ${CODE_CHECKOUT:-} ]]; then
    export CODE_CHECKOUT=$BATS_TEST_TMPDIR/ask-code
    mkdir -p "$CODE_CHECKOUT"
    copy_bin "$CODE_CHECKOUT/bin"
  fi
  shared_make stub "$REPO_ROOT/tests/helpers/stub"
  [[ -e $CODE_CHECKOUT/bin/team-launcher ]] || ln -f "$CODE_CHECKOUT/bin/team" "$CODE_CHECKOUT/bin/team-launcher"
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team"
  printf '%s\n' "${1:-0}" "${2:-}" '' >"$STUB_FIXTURES/team-ask.end"
  post_ends 0 ''
  stub_script team <<'SH'
[[ ${1:-} == ask || ${1:-} == post ]] || exec "$CODE_CHECKOUT/bin/team-launcher" "$@"
verb=$1 task=$2 id='' kept=post
shift 2
if [[ $verb == ask ]]; then id=$1 kept=question; shift; fi
{ read -r status; IFS= read -r last; read -r nth; } <"$STUB_FIXTURES/team-$verb.end"
n=$(($(cat "$STUB_FIXTURES/team-$verb.count" 2>/dev/null || echo 0) + 1))
echo "$n" >"$STUB_FIXTURES/team-$verb.count"
print_file "$2" >"$STUB_FIXTURES/$kept-$n"
if [[ $status != 0 && ${nth:-$n} == "$n" ]]; then
  echo "a line before the last" >&2
  echo "$last" >&2
  exit "$status"
fi
first=$(head -n 1 "$2")
shift 2
while (($#)); do
  [[ $1 == --attach && -f $2 ]] || { echo "team $verb: no picture $2" >&2; exit 1; }
  jq -cn --arg task "$task" --arg file "${2##*/}" '{ts: "2026-11-01T10:00:00Z", task: $task, event: "attachment-posted", conversation_kind: "task",
    conversation: {door: "discord", id: "1570000000000000009"}, message: {door: "discord", id: "1570000000000000001"},
    file: $file}' >>"$TEAM_HOME/ledger.jsonl"
  shift 2
done
[[ $verb == ask ]] || exit 0
jq -cn --arg task "$task" --arg id "$id" --arg text "$first" '{ts: "2026-11-01T10:00:00Z", task: $task, event: "asked", id: $id,
  text: $text, message: {door: "discord", id: "1570000000000000001"}}' >>"$TEAM_HOME/ledger.jsonl"
jq -cn --arg task "$task" --arg id "$id" '{task: $task, id: $id, question: ["1570000000000000001"], ping: "1570000000000000002"}'
SH
}

# post_ends <status> <last line> [<n>]: how ask_stub's team post ends, every call or the n-th alone.
post_ends() {
  printf '%s\n' "$1" "$2" "${3:-}" >"$STUB_FIXTURES/team-post.end"
}

# ask_calls, post_calls: the words of each team ask, or team post, call ask_stub's launcher took,
# after the verb, a JSON array a line.
ask_calls() {
  stub_calls team | jq -c 'select(.[0] == "ask") | .[1:]'
}

post_calls() {
  stub_calls team | jq -c 'select(.[0] == "post") | .[1:]'
}
