# A task's pick for the tests of what reads pick/pick.json: load it with `load helpers/pick`.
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
