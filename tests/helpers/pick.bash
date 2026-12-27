# A task's pick, and the comparison of a built screen with it, for the tests of what reads
# pick/pick.json or pick/compare.json: load it with `load helpers/pick`.
# shellcheck shell=bash

# make_pick <task dir> <option>...: keep a pick of those options, as `look pick` does, with no
# picture or page, and set pick_hash to the hash the spec's Pick: line gives.
make_pick() {
  mkdir -p "$1/pick/proto/shots"
  jq -n '{parts: {proto: {dir: "/work/proto", options: $ARGS.positional, commit: null, files: {}}}}' \
    --args "${@:2}" >"$1/pick/pick.json"
  # shellcheck disable=SC2034 # the test's
  pick_hash=$(sha256sum <"$1/pick/pick.json" | cut -d' ' -f1)
}

# picked <option>...: Daniel's pick in the worktree $wt, the test's, each option with a phone and a
# desktop picture.
# shellcheck disable=SC2154 # wt is the test's
picked() {
  make_pick "$wt/.scratch/task" "$@"
  jq -n '[$ARGS.positional[] | {round: 1, option: ., view: ("phone", "desktop")}]' --args "$@" \
    >"$wt/.scratch/task/pick/proto/shots.json"
}

# compared <head> <differences as JSON> <option>/<view>...: the comparison look compare leaves in
# $wt for <head>, each pair's picture named by its title and a hash of the title and the head; c8 is
# the first 8 characters of compare.json's hash.
compared() {
  local dir=$wt/.scratch/task/pick pair name pairs='[]'
  rm -f "$dir"/pair-*.png
  for pair in "${@:3}"; do
    name=pair-${pair%/*}-${pair#*/}-$(sha256sum <<<"$pair $1" | cut -c 1-8).png
    echo "$pair" >"$dir/$name"
    pairs=$(jq -c --arg o "${pair%/*}" --arg v "${pair#*/}" --arg f "$name" \
      --arg s "$(sha256sum <"$dir/$name" | cut -c 1-64)" '. + [{option: $o, view: $v, file: $f, sha256: $s}]' <<<"$pairs")
  done
  echo "Your pick beside the built screen at ${1:0:8}." >"$dir/compare.md"
  jq -n --arg h "$1" --argjson p "$pairs" --argjson d "$2" '{head: $h, options: ($p | map(.option) | unique), pairs: $p, differences: $d}' \
    >"$dir/compare.json"
  # shellcheck disable=SC2034 # the test's
  c8=$(sha256sum <"$dir/compare.json" | cut -c 1-8)
}

# differ <option>/<view>/<words>[/<reason>]...: those differences, as compare.json has them.
differ() {
  jq -nc '[$ARGS.positional[] | split("/") | {option: .[0], view: .[1], words: .[2], reason: .[3]}]' --args "$@"
}

# pair_names: the names of the comparison's pairs, a JSON list.
pair_names() {
  jq -c '[.pairs[].file]' "$wt/.scratch/task/pick/compare.json"
}
