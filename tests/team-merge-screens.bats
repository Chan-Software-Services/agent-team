#!/usr/bin/env bats
# shellcheck disable=SC2154 # head, merge and gh_dir are helpers/merge.bash's
# shellcheck disable=SC2030,SC2031 # each test is a subshell of its own, so what one sets is its own
# team-merge's second message: the before and after pictures of a merge that changed the pictures
# proj keeps of its screens (kept_pictures), made by team screens and sent under the merge's post.
# The merge commit is real here, on origin's dev, and proj's checkout lacks it until team-merge
# fetches the base; one step alone names a commit that origin does not have.

load helpers/common
load helpers/inbox
load helpers/merge

NOT_SHOWN="This merge may have changed pictures the project keeps of its screens, but they could not be shown here. The pull request's files have any it changed: https://github.com/owner/proj/pull/5/files"
NOT_SENT="Sending a message about the pictures this merge changed, added or removed failed, so it may be missing here. The pull request's files have them: https://github.com/owner/proj/pull/5/files"

# proj keeps its pictures in docs/pictures: its checkout, primary, and origin's dev hold two
# screens, and work, a clone of origin, is where a test makes the merge commit.
kept_pictures() {
  scope src/ docs/
  sed -i 's|^path = "projects/proj"$|&\nkept_pictures = "docs/pictures"|' "$TEAM_HOME/projects.toml"
  primary=$(make_repo proj dev)
  work=$BATS_TEST_TMPDIR/work
  git clone -q "$BATS_TEST_TMPDIR/origin/proj.git" "$work"
  picture gift-card-390 40
  picture basket-390 40
  on_dev "test: keep pictures"
  git -C "${primary:?}" pull -q origin dev
}

# Draw work's picture of <screen>, 8 by 6 pixels of one shade of grey: picture <screen> <shade>
picture() {
  mkdir -p "$work/docs/pictures"
  python3 -I - "$work/docs/pictures/$1.png" "$2" <<'PY'
import struct, sys, zlib

def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

rows = (b"\0" + bytes([int(sys.argv[2])] * 24)) * 6
with open(sys.argv[1], "wb") as out:
    out.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 8, 6, 8, 2, 0, 0, 0))
              + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
PY
}

# Commit what work holds and push it to origin's dev: on_dev <subject>
on_dev() {
  git -C "${work:?}" add -A
  git -C "${work:?}" commit -q -m "$1"
  git -C "${work:?}" push -q origin dev
}

# PR #5 merges as the head of origin's dev, its files the ones named: merged_as_dev <path>...
merged_as_dev() {
  merge=$(git -C "${work:?}" rev-parse HEAD)
  export MERGE_SHA=$merge
  files "$@"
}

# The thread's messages from team post in order, each with its text and its files' names.
messages() {
  jq -sc 'map(select(.author.bot == true and .channel_id == "1563")) | sort_by(.id | tonumber)[]
    | {content, files: [(.attachments // [])[].filename]}' "$DISCORD_STUB_DIR"/message-*.json
}

# What messages prints for one message: message <text> [<file name>...]
message() {
  jq -cn '{content: $ARGS.positional[0], files: $ARGS.positional[1:]}' --args "$@"
}

# The merge's post as messages prints it, with its revert as merge_post takes it.
merge_message() {
  message "$(merge_post "$1")"
}

@test "a merge that changed, added and removed pictures sends them under its post" {
  kept_pictures
  picture gift-card-390 200
  picture menu-390 90
  rm "$work/docs/pictures/basket-390.png"
  on_dev "feat: a new look"
  merged_as_dev docs/pictures/gift-card-390.png docs/pictures/menu-390.png docs/pictures/basket-390.png

  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert $merge\`")
$(message "This merge changed how 1 screen looks, in 1 of the pictures the project keeps of its screens.
Before and after:
1. Gift card on a phone: before on the left, after on the right
Also, 1 picture is new and 1 is gone, so they have no before and after." 1-gift-card-390.png)"
  assert_equal "$(merged_events | jq -r .merge)" "$merge"
  [[ $stderr != *team-merge:* ]]

  # Run again, it finds the merge logged and sends nothing.
  run_bin --separate-stderr team-merge T14
  assert_equal "$(messages | wc -l)" 2
}

@test "a merge with no picture among its files, or of a project that names no directory, has its post alone and fetches nothing" {
  kept_pictures
  local fetched
  fetched=$(git -C "${primary:?}" rev-parse origin/dev)
  picture gift-card-390 200
  on_dev "feat: a new look"
  merged_as_dev src/tooling.py docs/pictures.md docs/pictures-old/gift-card-390.png
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert $merge\`")"
  [[ $stderr != *team-merge:* ]]

  merge_again
  sed -i '/^kept_pictures/d' "$TEAM_HOME/projects.toml"
  files docs/pictures/gift-card-390.png
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert $merge\`")"
  [[ $stderr != *team-merge:* ]]
  assert_equal "$(git -C "${primary:?}" rev-parse origin/dev)" "$fetched"
}

# The merge stands with its post, then the line that no picture could be shown, and stderr has the
# reason: not_shown <reason>
not_shown() {
  assert_equal "$(messages)" "$(merge_message "\`git revert $merge\`")
$(message "$NOT_SHOWN")"
  assert_equal "$(merged_events | jq -r .merge)" "$merge"
  assert_contains "$stderr" "team-merge: PR #5 is merged, but the message about its kept pictures was not sent: $1"
}

@test "pictures that cannot be made leave the merge and its post, and one line says so in the thread" {
  kept_pictures
  picture gift-card-390 200
  on_dev "feat: a new look"
  merged_as_dev docs/pictures/gift-card-390.png

  # The base's fetch runs out of its time, as timeout ends it, or is killed.
  local git bin=$BATS_TEST_TMPDIR/ending-git
  git=$(command -v git)
  mkdir "$bin"
  printf '%s\n' '#!/usr/bin/env bash' \
    'if [[ " $* " == *" fetch -q origin +refs/heads/dev:"* ]]; then exit "$FETCH_ENDS"; fi' \
    "exec '$git' \"\$@\"" | shared_make git-fetch-ends
  ln "$BATS_RUN_TMPDIR/shared/git-fetch-ends" "$bin/git"
  FETCH_ENDS=124 PATH=$bin:$PATH run_bin -0 --separate-stderr team-merge T14
  not_shown "the fetch of dev failed: it ran past its 60 seconds"
  merge_again
  files docs/pictures/gift-card-390.png
  FETCH_ENDS=137 PATH=$bin:$PATH run_bin -0 --separate-stderr team-merge T14
  not_shown "the fetch of dev failed: it was killed, or ran past its 60 seconds"

  # It fails.
  merge_again
  files docs/pictures/gift-card-390.png
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  run_bin -0 --separate-stderr team-merge T14
  not_shown "the fetch of dev failed: fatal: '$BATS_TEST_TMPDIR/gone.git' does not appear to be a git repository"
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/origin/proj.git"

  # A picture that is none.
  merge_again
  echo "no picture" >"$work/docs/pictures/gift-card-390.png"
  on_dev "feat: another look"
  merged_as_dev docs/pictures/gift-card-390.png
  run_bin -0 --separate-stderr team-merge T14
  not_shown "team screens failed: docs/pictures/gift-card-390.png cannot be read as a PNG image: "

  # A merge commit that origin does not have.
  merge_again
  files docs/pictures/gift-card-390.png
  merge=0123456789abcdef0123456789abcdef01234567 MERGE_SHA=0123456789abcdef0123456789abcdef01234567
  run_bin -0 --separate-stderr team-merge T14
  not_shown "team screens failed: git -C "
  assert_contains "$stderr" "failed: fatal: bad revision '$merge^1'"
}

@test "with no file to write that the pictures could not be shown, the merge and its post stand and stderr has that line" {
  kept_pictures
  picture gift-card-390 200
  on_dev "feat: a new look"
  merged_as_dev docs/pictures/gift-card-390.png
  local bin=$BATS_TEST_TMPDIR/failing-timeout
  mkdir "$bin"
  shared_make timeout-screens-fails <<SH
#!/usr/bin/env bash
if [[ " \$* " == *" screens "* ]]; then
  while [[ \$1 != --out ]]; do shift; done
  mkdir "\$(dirname "\$2")/pictures-failed"
  exit 1
fi
exec '$(command -v timeout)' "\$@"
SH
  ln "$BATS_RUN_TMPDIR/shared/timeout-screens-fails" "$bin/timeout"
  PATH=$bin:$PATH run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert $merge\`")"
  assert_equal "$(merged_events | jq -r .merge)" "$merge"
  assert_contains "$stderr" "team-merge: PR #5 is merged, but the message about its kept pictures was not sent: team screens failed: it ended with code 1"
  assert_contains "$stderr" "/pictures-failed: Is a directory); post this text with team post T14 --file <its file>:
$NOT_SHOWN"
}

@test "a merge that only added pictures sends their count, and a second message that fails is said in the thread, or else on stderr" {
  kept_pictures
  picture menu-390 90
  picture menu-1920 90
  on_dev "feat: a menu"
  merged_as_dev docs/pictures/menu-390.png docs/pictures/menu-1920.png
  local post answer=$DISCORD_STUB_DIR/answer-POST-channels_1563_messages.json
  local down='{"status": 500, "body": {"message": "Internal Server Error", "code": 0}, "after": 1'
  local why="PR #5 is merged, but the message about its kept pictures was not sent: door-discord could not do the post to T14's thread: Discord failed"
  post=$(merge_message "\`git revert $merge\`")
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$post
$(message "2 pictures the project keeps of its screens are new, so they have no before and after.")"

  # The second message alone fails.
  merge_again
  files docs/pictures/menu-390.png docs/pictures/menu-1920.png
  echo "$down}" >"$answer"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$post
$(message "$NOT_SENT")"
  assert_contains "$stderr" "$why"

  # The line that says so fails too.
  merge_again
  files docs/pictures/menu-390.png docs/pictures/menu-1920.png
  echo "$down, \"keep\": true}" >"$answer"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$post"
  assert_equal "$(merged_events | jq -r .merge)" "$merge"
  assert_contains "$stderr" "$why"
  assert_contains "$stderr" "; post this text with team post T14 --file <its file>:
$NOT_SENT"
}

@test "a message with images that fails leaves the merge's post, and one line says so in the thread" {
  kept_pictures
  picture gift-card-390 200
  on_dev "feat: a new look"
  merged_as_dev docs/pictures/gift-card-390.png
  echo '{"status": 500, "body": {"message": "Internal Server Error", "code": 0}, "after": 1}' \
    >"$DISCORD_STUB_DIR/answer-POST-channels_1563_messages.json"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert $merge\`")
$(message "$NOT_SENT")"
}

@test "with the merge's own post failed no picture is made, and stderr has the commands that make them" {
  kept_pictures
  picture gift-card-390 200
  on_dev "feat: a new look"
  merged_as_dev docs/pictures/gift-card-390.png
  echo '{"status": 500, "body": {"message": "Internal Server Error", "code": 0}, "keep": true}' \
    >"$DISCORD_STUB_DIR/answer-POST-channels_1563_messages.json"
  local told="team-merge: the message about its kept pictures was not made, since its post failed: once the text is posted, make it with team screens proj --before $merge^1 --after $merge --out <new directory> and post it with team post T14 --file <directory>/post.md --attach <each image>; no post.md means that there is nothing to post"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(posts)" ""
  assert_equal "$(jq -s 'map(select(.method == "POST" and .path == "channels/1563/messages")) | length' "$DISCORD_STUB_DIR/calls.jsonl")" 1
  assert_contains "$stderr" "$told"
  # The base is fetched, so the command works as it is.
  run_bin -0 team screens proj --before "$merge^1" --after "$merge" --out "$BATS_TEST_TMPDIR/pictures"
  assert_contains "$(cat "$BATS_TEST_TMPDIR/pictures/post.md")" "This merge changed how 1 screen looks"

  merge_again
  files docs/pictures/gift-card-390.png
  git -C "${primary:?}" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
  run_bin -0 --separate-stderr team-merge T14
  assert_contains "$stderr" "team-merge: the fetch of dev failed: fatal: '$BATS_TEST_TMPDIR/gone.git' does not appear to be a git repository
$told"
}

# The pictures' message when the merge changed one picture alone, <screen> on a phone, in <file>:
# one_changed <screen> <file>
one_changed() {
  message "This merge changed how 1 screen looks, in 1 of the pictures the project keeps of its screens.
Before and after:
1. $1 on a phone: before on the left, after on the right" "1-$2"
}

@test "a commit on the base between two merges is in neither's pictures" {
  kept_pictures
  local first
  picture gift-card-390 200
  on_dev "feat: a new gift card"
  first=$(git -C "${work:?}" rev-parse HEAD)
  picture basket-390 90
  on_dev "feat: a new basket, from another task"
  picture gift-card-390 10
  on_dev "feat: a darker gift card"
  merged_as_dev docs/pictures/gift-card-390.png
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages | tail -n 1)" "$(one_changed "Gift card" gift-card-390.png)"

  merge_again
  files docs/pictures/gift-card-390.png
  merge=$first MERGE_SHA=$first
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages | tail -n 1)" "$(one_changed "Gift card" gift-card-390.png)"
}

@test "a rebase merge compares with the commit before the first of the PR's" {
  kept_pictures
  sed -i 's/^merge_method = "squash"$/merge_method = "rebase"/' "$TEAM_HOME/projects.toml"
  picture gift-card-390 200
  on_dev "feat: a new gift card"
  picture basket-390 90
  on_dev "feat: a new basket"
  merged_as_dev docs/pictures/gift-card-390.png docs/pictures/basket-390.png
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert $merge~2..$merge\`, the 2 rebased commits")
$(message "This merge changed how 2 screens look, in 2 of the pictures the project keeps of its screens.
Before and after of each:
1. Basket on a phone: before on the left, after on the right
2. Gift card on a phone: before on the left, after on the right" 1-basket-390.png 2-gift-card-390.png)"
}

# PR #5's branch changes the gift card's picture, dev the basket's meanwhile, and dev takes the
# branch by a merge commit, as a merge queue does.
merged_by_the_queue() {
  git -C "${work:?}" checkout -q -b feat/T14-tooling
  picture gift-card-390 200
  git -C "${work:?}" commit -q -a -m "feat: a new look"
  git -C "${work:?}" checkout -q dev
  picture basket-390 90
  on_dev "feat: a new basket, from another task"
  git -C "${work:?}" merge -q --no-ff -m "Merge pull request #5" feat/T14-tooling
  git -C "${work:?}" push -q origin dev
  merged_as_dev docs/pictures/gift-card-390.png
}

@test "a merge through the merge queue sends its pictures once" {
  kept_pictures
  merged_by_the_queue
  with_queue
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert -m 1 $merge\`")
$(one_changed "Gift card" gift-card-390.png)"
}

@test "a PR the queue landed with no run waiting has its pictures, its list of files unread" {
  kept_pictures
  merged_by_the_queue
  with_queue
  event T14 queued "{url: \"https://github.com/owner/proj/pull/5\", head: \"$head\", project: \"proj\"}"
  pr_field ".state = \"MERGED\" | .mergeable = \"UNKNOWN\" | .mergeCommit = {oid: \"$merge\"}"
  rm "$gh_dir/files.json"
  run_bin -0 --separate-stderr team-merge T14
  assert_equal "$(messages)" "$(merge_message "\`git revert -m 1 $merge\`")
$(one_changed "Gift card" gift-card-390.png)"
}
