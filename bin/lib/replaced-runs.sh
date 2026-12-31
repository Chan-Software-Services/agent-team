# The cancel of the merge queue's replaced trial runs. Each trial commit of a queue has a ref of its
# own, so no concurrency group of a workflow ends the runs of one the queue replaced or dropped, and
# they hold their runners to their end. team-land and the team-ci-wait it waits through look for
# them while a PR is in the queue. Sourced after team.sh and github-api.sh:
#
#   # shellcheck source=bin/lib/replaced-runs.sh
#   source "$TEAM_LIB/replaced-runs.sh"
#
# It provides:
#   replaced_runs_look <dir> <owner>/<name> <base> <state file>
#                      one look, its requests kept under <dir>/replaced: lists the runs of the
#                      merge_group event (the latest 100) and, only where one on <base>'s queue has
#                      not ended, reads the queue's entries and whether each such run's head is a
#                      commit of <base>, in one GraphQL query after the list. A run whose head no
#                      entry has and <base> does not hold is replaced. One that an earlier look, at
#                      least 30 s before, found replaced too is cancelled, once for each attempt:
#                      a cancel counts as sent only when GitHub accepted or refused it, and one
#                      that failed for its rate limit or another passing reason (no HTTP status, a
#                      408, a 429, a 5xx) is sent again by a later look.
#                      A list or a queue not read whole cancels nothing and starts the two looks
#                      again.
#                      Prints a line for each cancel and each cancel GitHub refused, one for a
#                      passing failure of a cancel, once for its run attempt and none for the rate
#                      limit, and one for a read that failed, not again while it goes on failing
#                      the same way. The caller appends "|| true": a look is no part of what it
#                      waits for.
#   replaced_runs_pending <state file>
#                      whether the last look left a replaced run whose cancel GitHub has neither
#                      accepted nor refused.
#
# The state file is the looks' shared memory, {seen: {<run id>-<attempt>: the epoch seconds a look
# first found it replaced}, tried: [those whose cancel GitHub accepted or refused], unsent: [those
# whose passing failure was said], said: the failed read last said}.

# shellcheck shell=bash

REPLACED_RUNS_SECONDS=30

# replaced_runs_write <state file> <jq filter> [<jq options>...]: the state changed by the filter.
replaced_runs_write() {
  local state=$1 filter=$2
  shift 2
  jq -c "$@" "$filter" "$state" >"$state.new" && mv "$state.new" "$state"
}

# replaced_runs_unread <state file> <text>: a look that could not read what it needs: say so, once.
replaced_runs_unread() {
  [[ $(jq -r .said "$1") == "$2" ]] || printf '%s; no run is cancelled\n' "$2"
  replaced_runs_write "$1" '.seen = {} | .said = $said' --arg said "$2"
}

replaced_runs_look() {
  local work=$1/replaced repo=$2 base=$3 state=$4 live replaced due query shas sha i=0 now rc key id pr failed
  mkdir -p "$work"
  [[ -s $state ]] || echo '{"seen": {}, "tried": [], "unsent": [], "said": ""}' >"$state"
  if ! gh_read "$work" runs "repos/$repo/actions/runs?event=merge_group&per_page=100"; then
    replaced_runs_unread "$state" "the merge queue's runs cannot be read: $(<"$work/error")"
    return 0
  fi
  if ! live=$(jq -c --arg queue "gh-readonly-queue/$base/pr-" '[.workflow_runs[]
      | select(.event == "merge_group" and .status != "completed" and (.head_sha | test("^[0-9a-f]{40}$")))
      | (.head_branch // "") as $branch | select($branch | startswith($queue))
      | ($branch[($queue | length):] | capture("^(?<pr>[1-9][0-9]*)-[0-9a-f]{40}$")) as $of
      | {key: "\(.id)-\(.run_attempt)", id, pr: $of.pr, sha: .head_sha}]' "$work/runs"); then
    replaced_runs_unread "$state" "the list of the merge queue's runs is not the answer expected"
    return 0
  fi
  if [[ $live == '[]' ]]; then
    replaced_runs_write "$state" '.seen = {} | .said = ""'
    return 0
  fi
  shas=$(jq -r 'map(.sha) | unique[]' <<<"$live")
  # shellcheck disable=SC2016 # the query's variables are GraphQL's
  query='query($owner: String!, $name: String!, $base: String!, $ref: String!) {
    repository(owner: $owner, name: $name) {
      mergeQueue(branch: $base) { entries(first: 100) { pageInfo { hasNextPage } nodes { headCommit { oid } } } }
      ref(qualifiedName: $ref) {'
  # Hex, as the filter above took them, so safe in the query's text.
  for sha in $shas; do
    query+=" h$i: compare(headRef: \"$sha\") { status }"
    i=$((i + 1))
  done
  query+=' } } }'
  if ! gh_call "$work" queue api graphql -f query="$query" -f owner="${repo%%/*}" -f name="${repo#*/}" \
    -f base="$base" -f ref="refs/heads/$base"; then
    replaced_runs_unread "$state" "the merge queue of $base cannot be read: $(<"$work/error")"
    return 0
  fi
  # Nothing but an answer read whole says a head is in no entry.
  if ! replaced=$(jq -ce --argjson live "$live" 'select((.errors // []) == []) | .data.repository
      | .mergeQueue.entries as $entries | .ref as $ref
      | select(($entries.nodes | type) == "array" and $entries.pageInfo.hasNextPage == false and $ref != null)
      | [$entries.nodes[].headCommit.oid // empty] as $heads
      | ($live | map(.sha) | unique | to_entries
          | map({(.value): $ref["h\(.key)"].status}) | add) as $status
      | select($status | all(type == "string"))
      | [$live[] | select((.sha as $sha | $heads | index($sha) | not)
          and ($status[.sha] | . == "AHEAD" or . == "DIVERGED"))]' "$work/queue"); then
    replaced_runs_unread "$state" "the merge queue of $base was not read whole"
    return 0
  fi
  now=$(gh_now) || return 0
  due=$(jq -r --argjson replaced "$replaced" --argjson now "$now" --argjson apart "$REPLACED_RUNS_SECONDS" \
    '. as $state | $replaced[] | select($state.seen[.key] != null and $now - $state.seen[.key] >= $apart
      and (.key as $key | $state.tried | index($key) | not)) | "\(.key) \(.id) \(.pr) \(.sha)"' "$state")
  replaced_runs_write "$state" '.said = "" | .seen as $seen
    | .seen = ($replaced | map({(.key): ($seen[.key] // $now)}) | add // {})' \
    --argjson replaced "$replaced" --argjson now "$now"
  [[ -n $due ]] || return 0
  while read -r key id pr sha; do
    rc=0
    gh_call "$work" cancel api "repos/$repo/actions/runs/$id/cancel" --method POST || rc=$?
    case $rc in
      0) printf 'cancelled the trial run %s of #%s: the merge queue replaced its trial commit %s\n' "$id" "$pr" "${sha:0:7}" ;;
      # The limit stands, so this and the rest wait for a later look.
      3) return 0 ;;
      *)
        failed="the replaced trial run $id of #$pr could not be cancelled: $(<"$work/error")"
        # A 4xx is GitHub's refusal, but for a timeout and a throttle.
        if [[ $GH_STATUS != 4?? || $GH_STATUS == 408 || $GH_STATUS == 429 ]]; then
          jq -e --arg key "$key" '.unsent | index($key)' "$state" >/dev/null || printf '%s\n' "$failed"
          replaced_runs_write "$state" '.unsent |= (. + [$key] | unique)' --arg key "$key"
          continue
        fi
        printf '%s\n' "$failed"
        ;;
    esac
    replaced_runs_write "$state" '.tried += [$key]' --arg key "$key"
  done <<<"$due"
}

replaced_runs_pending() {
  [[ -s $1 ]] && jq -e '.tried as $tried | (.seen | keys) - $tried != []' "$1" >/dev/null
}
