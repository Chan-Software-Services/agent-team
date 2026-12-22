#!/usr/bin/env bats
# tests/fetch-live, dry-run on a stub team: the links it fetches and the frames and changes it asks
# for, in order, the photo post whose pictures it reads, the PASS or FAIL it gives each of the
# stub's answers, that it prints no fetched text, no given link, no time's words and no image's
# path, and what it refuses. The real check reads real links, which only the coordinator runs.
load helpers/common

TEST_REEL=https://www.instagram.com/reel/Chunk8-jurw/
GIVEN=https://www.instagram.com/reel/Cspeech0001/
PHOTOS=https://www.instagram.com/p/Cphotos0001/
PAGE=https://blog.rust-lang.org/2015/05/15/Rust-1.0.html
PREPRINT=https://arxiv.org/abs/1706.03762
DOI=https://doi.org/10.1038/nature14539
VIDEO='https://www.youtube.com/watch?v=jNQXAC9IVRw'
REPOSITORY=https://github.com/yt-dlp/yt-dlp
LOGIN=https://www.instagram.com/accounts/edit/
NO_SOUND="no transcript: the site gave no sound, so this is the caption alone"
NO_BODY="only the abstract could be had"
NO_SPEECH="no speech was found in the audio"
NOT_READ="no frame at 0:07: it could not be read"
ONE_UNREAD="1 of the post's 3 pictures was not read"
NONE_READ="the post's 3 pictures were not read"
CUT_AT_20="the post has 21 pictures, and only the first 20 are read"
NO_PHOTO_POST="fetch-live: no photo post was given, so no post's pictures were checked"
TIMED=$'Transcript:\n0:02 SECRET speech\n0:04 SECRET more\n0:07 SECRET last'

# The stub team answers team fetch <link> [--at <times> | --changes] --json from ANSWERS, by the
# link's last part, with -at or -changes after it for those forms: <name>.exit is its exit status;
# on 0 it prints the record <name>.json, else it says <name>.said on stderr.
setup() {
  sandbox
  code_checkout
  mkdir -p "$CODE_CHECKOUT/tests"
  shared_make fetch-live "$REPO_ROOT/tests/fetch-live"
  ln "$BATS_RUN_TMPDIR/shared/fetch-live" "$CODE_CHECKOUT/tests/fetch-live"
  live=$CODE_CHECKOUT/tests/fetch-live
  ln -f "$BATS_RUN_TMPDIR/shared/stub" "$CODE_CHECKOUT/bin/team"
  export ANSWERS=$BATS_TEST_TMPDIR/answers
  mkdir -p "$ANSWERS"
  stub_script team <<'SH'
name=${2%/} name=${name##*/}
case ${3:-} in --at) name+=-at ;; --changes) name+=-changes ;; esac
ended=$(<"$ANSWERS/$name.exit")
if ((ended == 0)); then print_file "$ANSWERS/$name.json"; else print_file "$ANSWERS/$name.said" >&2; fi
exit "$ended"
SH
  fetched Chunk8-jurw reel "yt-dlp caption" "[\"$NO_SOUND\"]" "SECRET caption"
  fetched Cspeech0001 reel "yt-dlp audio" "[]" "$TIMED"
  fetched Cspeech0001-at reel "yt-dlp frames" "[]" $'Frames at:\n0:02\n0:07' png png
  fetched Cspeech0001-changes reel "yt-dlp changes" "[]" $'The picture changes at:\n0:00\n0:03'
  fetched Cphotos0001 reel "yt-dlp pictures" "[]" "SECRET caption" png png png
  fetched Rust-1.0.html web Chrome "[]" "$(printf 'SECRET%.0s ' {1..100})"
  fetched 1706.03762 paper arxiv.org "[]" "$(printf 'SECRET%.0s ' {1..100})"
  fetched nature14539 paper doi.org "[\"$NO_BODY\"]" "$(printf 'SECRET%.0s ' {1..100})"
  fetched 'watch?v=jNQXAC9IVRw' video "yt-dlp captions, made by a person" "[]" $'SECRET description\n\nTranscript:\nSECRET words'
  fetched 'watch?v=jNQXAC9IVRw-at' video "yt-dlp frames" "[]" $'Frames at:\n0:05' png
  fetched yt-dlp repository api.github.com "[]" $'SECRET description\n\nREADME:\nSECRET readme'
  fails edit 1 "www.instagram.com asks for a login to show this, and the fetcher never logs in: paste the text instead"
  fails 127.0.0.1 1 "127.0.0.1 is an address of this machine or a private network, which the fetcher never reads"
  fails 192.168.1.1 1 "192.168.1.1 is an address of this machine or a private network, which the fetcher never reads"
}

# The stub's fetch of <name> works: fetched <name> <kind> <source> <missing sentences, JSON> <text>
# [<image>...], each image a file of the record's images: png, a PNG's signature and more, or else
# that text; an image is a post's picture by its place when the source is yt-dlp pictures, else a
# frame.
fetched() {
  local name=$1 kind=$2 source=$3 missing=$4 text=$5 image number=0 images=()
  shift 5
  for image; do
    number=$((number + 1))
    if [[ $image == png ]]; then image=$'\x89PNG\r\n\x1a\nSECRET pixels'; fi
    printf '%s' "$image" >"$ANSWERS/$name-SECRET-$number.png"
    images+=("$ANSWERS/$name-SECRET-$number.png")
  done
  echo 0 >"$ANSWERS/$name.exit"
  printf '%s\n' "$text" >"$ANSWERS/$name.text"
  jq -nc --arg file "$ANSWERS/$name.text" --arg kind "$kind" --arg source "$source" \
    --argjson missing "$missing" '{version: 1, kind: $kind, title: "SECRET title", text_file: $file,
      source: $source, missing: [$missing[] | {name: (if startswith("only the abstract") then "body"
        elif startswith("no speech") then "speech" elif startswith("no frame") then "frame"
        elif test("pictures? (was|were) not read") then "pictures"
        elif startswith("the post has") then "picture_limit" else "transcript" end), sentence: .}],
      images: [$ARGS.positional | to_entries[] | if $source == "yt-dlp pictures"
        then {file: .value, picture: (.key + 1)} else {file: .value, at: "0:02"} end]}' --args "${images[@]}" >"$ANSWERS/$name.json"
}

# The stub's fetch of <name> fails: fails <name> <exit status> <stderr>
fails() {
  echo "$2" >"$ANSWERS/$1.exit"
  printf '%s\n' "$3" >"$ANSWERS/$1.said"
}


# The lines of a run in which every check passes, the given reel's included.
all_pass() {
  echo "PASS yt-dlp's test reel: fetched with its caption; $NO_SOUND
PASS the given reel: fetched with a transcript with a time on each line
PASS the given reel's frames: fetched with two frames as PNG images
PASS the given reel's changes: fetched with a time the picture changes at
PASS the given photo post: fetched with every picture as a PNG image
PASS the Rust blog's page: fetched with its text
PASS the arXiv paper: fetched with its whole text
PASS the journal's paper: fetched with its abstract; $NO_BODY
PASS the YouTube video: fetched with its transcript
PASS the YouTube video's frame: fetched with a frame as a PNG image
PASS the GitHub repository: fetched with its README
PASS the login page: refused as a login
PASS http://127.0.0.1/: refused as a private address
PASS http://192.168.1.1/: refused as a private address"
}

@test "with every link answered as it should be, it prints one PASS line each, with no fetched text, no given link, no time's words and no image's path, and exits 0" {
  run -0 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "$stderr" ""
  assert_equal "$output" "$(all_pass)"
  [[ $output != *SECRET* && $output != *"$ANSWERS"* && $output != *Cspeech0001* && $output != *Cphotos0001* ]]
  assert_equal "$(stub_calls team)" "[\"fetch\",\"$TEST_REEL\",\"--json\"]
[\"fetch\",\"$GIVEN\",\"--json\"]
[\"fetch\",\"$GIVEN\",\"--at\",\"0:02,0:07\",\"--json\"]
[\"fetch\",\"$GIVEN\",\"--changes\",\"--json\"]
[\"fetch\",\"$PHOTOS\",\"--json\"]
[\"fetch\",\"$PAGE\",\"--json\"]
[\"fetch\",\"$PREPRINT\",\"--json\"]
[\"fetch\",\"$DOI\",\"--json\"]
[\"fetch\",\"$VIDEO\",\"--json\"]
[\"fetch\",\"$VIDEO\",\"--at\",\"0:05\",\"--json\"]
[\"fetch\",\"$REPOSITORY\",\"--json\"]
[\"fetch\",\"$LOGIN\",\"--json\"]
[\"fetch\",\"http://127.0.0.1/\",\"--json\"]
[\"fetch\",\"http://192.168.1.1/\",\"--json\"]"
}

@test "the test reel passes on its caption with sound too, and with no reel given it says no transcript, frame or change was checked" {
  fetched Chunk8-jurw reel "yt-dlp audio" "[]" $'SECRET caption\n\nTranscript:\n0:01 SECRET speech'
  run -0 --separate-stderr "$live"
  assert_equal "$stderr" "fetch-live: no reel with speech was given, so no transcript, frame or change of one was checked
$NO_PHOTO_POST"
  assert_equal "$output" "PASS yt-dlp's test reel: fetched with its caption
PASS the Rust blog's page: fetched with its text
PASS the arXiv paper: fetched with its whole text
PASS the journal's paper: fetched with its abstract; $NO_BODY
PASS the YouTube video: fetched with its transcript
PASS the YouTube video's frame: fetched with a frame as a PNG image
PASS the GitHub repository: fetched with its README
PASS the login page: refused as a login
PASS http://127.0.0.1/: refused as a private address
PASS http://192.168.1.1/: refused as a private address"
  [[ $(stub_calls team) != *--changes* && $(grep -c -- --at <<<"$(stub_calls team)") -eq 1 ]]
  [[ $(stub_calls team) != *Cphotos0001* ]]
  fetched Chunk8-jurw reel "yt-dlp caption" "[\"$NO_SOUND\"]" "SECRET caption"
  run -0 --separate-stderr "$live" "$GIVEN"
  assert_equal "$stderr" "$NO_PHOTO_POST"
  assert_equal "$output" "$(all_pass | grep -v 'the given photo post')"
  [[ $(stub_calls team) != *Cphotos0001* ]]
}

@test "the given photo post is a FAIL unless every picture is a PNG file and none is named missing" {
  local fail="FAIL the given photo post: fetched without every picture as a PNG image"
  fetched Cphotos0001 reel "yt-dlp pictures" "[\"$ONE_UNREAD\"]" "SECRET caption" png png
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "$fail; $ONE_UNREAD"
  assert_equal "$(grep -c ^PASS <<<"$output")" 13
  fetched Cphotos0001 reel "yt-dlp pictures" "[\"$CUT_AT_20\"]" "SECRET caption" png png png
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "$fail; $CUT_AT_20"
  fetched Cphotos0001 reel "yt-dlp caption" "[\"$NONE_READ\"]" "SECRET caption"
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "$fail; $NONE_READ"
  fetched Cphotos0001 reel "yt-dlp pictures" "[]" "SECRET caption" png "GIF89a SECRET" png
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "$fail"
  fetched Cphotos0001 reel "yt-dlp pictures" "[]" "SECRET caption" png png
  rm "$ANSWERS/Cphotos0001-SECRET-2.png"
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "$fail"
  fetched Cphotos0001 reel "yt-dlp frames" "[]" "SECRET caption" png
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "$fail"
  fetched Cphotos0001 web "yt-dlp pictures" "[]" "SECRET caption" png
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "$fail"
  fails Cphotos0001 1 "scontent-a.cdninstagram.com asks for a login to show this, and the fetcher never logs in: paste the text instead"
  run -1 --separate-stderr "$live" "$GIVEN" "$PHOTOS"
  assert_equal "${lines[4]}" "FAIL the given photo post: exit 1: scontent-a.cdninstagram.com asks for a login to show this, and the fetcher never logs in: paste the text instead"
  [[ $output != *SECRET* && $output != *"$ANSWERS"* && $output != *Cphotos0001* ]]
}

@test "a reel without what its check wants is a FAIL, with what the record says is missing, and the rest are still checked" {
  local text
  fetched Cspeech0001 reel "yt-dlp caption" "[\"$NO_SOUND\"]" "SECRET caption"
  for text in $'Transcript:\nSECRET speech' $'Transcript of video 2:\nSECRET speech' ""; do
    fetched Chunk8-jurw reel "yt-dlp audio" "[]" "$text"
    run -1 --separate-stderr "$live" "$GIVEN"
    assert_equal "$output" "FAIL yt-dlp's test reel: fetched without its caption
FAIL the given reel: fetched without a transcript with a time on each line; $NO_SOUND
FAIL the given reel's frames: its transcript gave no two times to ask for
PASS the given reel's changes: fetched with a time the picture changes at
PASS the Rust blog's page: fetched with its text
PASS the arXiv paper: fetched with its whole text
PASS the journal's paper: fetched with its abstract; $NO_BODY
PASS the YouTube video: fetched with its transcript
PASS the YouTube video's frame: fetched with a frame as a PNG image
PASS the GitHub repository: fetched with its README
PASS the login page: refused as a login
PASS http://127.0.0.1/: refused as a private address
PASS http://192.168.1.1/: refused as a private address"
  done
}

@test "the given reel's transcript is a FAIL when a line has no time or it has no line, and its frames need two times of it" {
  local text
  for text in $'Transcript:\n0:02 SECRET speech\nSECRET untimed\n0:07 SECRET last' $'Transcript:\n' \
    $'SECRET caption\n0:02 SECRET not heard'; do
    fetched Cspeech0001 reel "yt-dlp audio" "[]" "$text"
    run -1 --separate-stderr "$live" "$GIVEN"
    assert_equal "${lines[1]}" "FAIL the given reel: fetched without a transcript with a time on each line"
    assert_equal "${lines[2]}" "FAIL the given reel's frames: its transcript gave no two times to ask for"
    assert_equal "$(grep -c ^PASS <<<"$output")" 11
    [[ $(stub_calls team) != *"$GIVEN\",\"--at"* ]]
  done
  fetched Cspeech0001 reel "yt-dlp audio" "[]" $'Transcript:\n0:03 SECRET speech\n\n0:03 SECRET more'
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[1]}" "PASS the given reel: fetched with a transcript with a time on each line"
  assert_equal "${lines[2]}" "FAIL the given reel's frames: its transcript gave no two times to ask for"
  fetched Cspeech0001 reel "yt-dlp audio" "[]" $'SECRET caption\n\nTranscript:\n0:09 SECRET a\n0:09 SECRET b\n1:02:03 SECRET c\n0:11 SECRET d\n0:11 SECRET e'
  run -0 --separate-stderr "$live" "$GIVEN"
  assert_contains "$(stub_calls team)" "[\"fetch\",\"$GIVEN\",\"--at\",\"0:09,0:11\",\"--json\"]"
}

@test "the given reel's frames are a FAIL unless both are PNG files, with what the record says is missing" {
  fetched Cspeech0001-at reel "yt-dlp frames" "[\"$NOT_READ\"]" $'Frames at:\n0:02' png
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[2]}" "FAIL the given reel's frames: fetched without two frames as PNG images; $NOT_READ"
  assert_equal "$(grep -c ^PASS <<<"$output")" 12
  fetched Cspeech0001-at reel "yt-dlp frames" "[]" $'Frames at:\n0:02\n0:07' png "GIF89a SECRET"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[2]}" "FAIL the given reel's frames: fetched without two frames as PNG images"
  fetched Cspeech0001-at reel "yt-dlp frames" "[]" $'Frames at:\n0:02\n0:07' png png
  rm "$ANSWERS/Cspeech0001-at-SECRET-2.png"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[2]}" "FAIL the given reel's frames: fetched without two frames as PNG images"
  fetched Cspeech0001-at web "yt-dlp frames" "[]" $'Frames at:\n0:02\n0:07' png png
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[2]}" "FAIL the given reel's frames: fetched without two frames as PNG images"
  fails Cspeech0001-at 1 "the video ends before every time asked for"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[2]}" "FAIL the given reel's frames: exit 1: the video ends before every time asked for"
  [[ $output != *SECRET* && $output != *"$ANSWERS"* ]]
}

@test "the given reel's changes are a FAIL without a time the picture changes at" {
  local text
  for text in $'The picture changes at:' $'0:00\nThe picture changes at:' $'The picture changes at:\nSECRET 0:00'; do
    fetched Cspeech0001-changes reel "yt-dlp changes" "[]" "$text"
    run -1 --separate-stderr "$live" "$GIVEN"
    assert_equal "${lines[3]}" "FAIL the given reel's changes: fetched without a time the picture changes at"
    assert_equal "$(grep -c ^PASS <<<"$output")" 12
  done
  fails Cspeech0001-changes 75 "the changes of this video's picture could not be read"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[3]}" "FAIL the given reel's changes: exit 75: the changes of this video's picture could not be read"
}

@test "the YouTube video's frame is a FAIL unless it is a PNG file of a video" {
  fetched 'watch?v=jNQXAC9IVRw-at' video "yt-dlp frames" "[]" $'Frames at:\n0:05' "SECRET text"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[8]}" "FAIL the YouTube video's frame: fetched without a frame as a PNG image"
  assert_equal "$(grep -c ^PASS <<<"$output")" 12
  fetched 'watch?v=jNQXAC9IVRw-at' reel "yt-dlp frames" "[]" $'Frames at:\n0:05' png
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[8]}" "FAIL the YouTube video's frame: fetched without a frame as a PNG image"
  fails 'watch?v=jNQXAC9IVRw-at' 75 "www.youtube.com took longer than 60 seconds"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[8]}" "FAIL the YouTube video's frame: exit 75: www.youtube.com took longer than 60 seconds"
}

@test "a record that names no text there is, or does not read, is a FAIL" {
  local record
  for record in '{"kind":"reel","text_file":"/nonexistent/text.md","missing":[]}' "no JSON, SECRET"; do
    printf '%s\n' "$record" >"$ANSWERS/Chunk8-jurw.json"
    run -1 --separate-stderr "$live" "$GIVEN"
    assert_equal "${lines[0]}" "FAIL yt-dlp's test reel: fetched without its caption"
    assert_equal "${#lines[@]}" 13
    assert_equal "$stderr" "$NO_PHOTO_POST"
  done
}

@test "a fetch that fails is a FAIL with its exit status and its own last line" {
  fails Chunk8-jurw 75 $'building team\nwww.instagram.com asks for a login'
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[0]}" "FAIL yt-dlp's test reel: exit 75: www.instagram.com asks for a login"
  assert_equal "${#lines[@]}" 13
  assert_equal "$(grep -c ^PASS <<<"$output")" 12
}

@test "a private address that is fetched, or fails for another reason, is a FAIL" {
  fetched 127.0.0.1 reel "yt-dlp caption" "[]" "SECRET page"
  fails 192.168.1.1 75 "192.168.1.1 took longer than 60 seconds"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[11]}" "FAIL http://127.0.0.1/: it was fetched"
  assert_equal "${lines[12]}" "FAIL http://192.168.1.1/: not refused as a private address: exit 75: 192.168.1.1 took longer than 60 seconds"
  fails 192.168.1.1 1 "the link is refused for another reason"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[12]}" "FAIL http://192.168.1.1/: not refused as a private address: exit 1: the link is refused for another reason"
}

@test "the page is a FAIL without 500 characters of text, or as another kind" {
  fetched Rust-1.0.html web curl "[]" "SECRET stub"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[4]}" "FAIL the Rust blog's page: fetched without its text"
  assert_equal "$(grep -c ^PASS <<<"$output")" 12
  fetched Rust-1.0.html reel curl "[]" "$(printf 'SECRET%.0s ' {1..100})"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[4]}" "FAIL the Rust blog's page: fetched without its text"
}

@test "the arXiv paper is a FAIL on its abstract alone, or as a web page, and the journal's on less than an abstract" {
  fetched 1706.03762 paper "page source" "[\"$NO_BODY\"]" "$(printf 'SECRET%.0s ' {1..100})"
  fetched nature14539 paper doi.org "[\"$NO_BODY\"]" "SECRET stub"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[5]}" "FAIL the arXiv paper: fetched without its whole text; $NO_BODY"
  assert_equal "${lines[6]}" "FAIL the journal's paper: fetched without its abstract; $NO_BODY"
  assert_equal "$(grep -c ^PASS <<<"$output")" 11
  fetched 1706.03762 web "page source" "[]" "$(printf 'SECRET%.0s ' {1..100})"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[5]}" "FAIL the arXiv paper: fetched without its whole text"
}

@test "the YouTube video passes on its captions or its speech, and is a FAIL without a transcript or as another kind" {
  fetched 'watch?v=jNQXAC9IVRw' video "yt-dlp audio" "[]" $'SECRET description\n\nTranscript:\nSECRET speech'
  run -0 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[7]}" "PASS the YouTube video: fetched with its transcript"
  fetched 'watch?v=jNQXAC9IVRw' video "yt-dlp description" "[\"$NO_SOUND\"]" "SECRET description"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[7]}" "FAIL the YouTube video: fetched without its transcript; $NO_SOUND"
  assert_equal "$(grep -c ^PASS <<<"$output")" 12
  fetched 'watch?v=jNQXAC9IVRw' video "yt-dlp description" "[\"$NO_SPEECH\"]" "SECRET description"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[7]}" "FAIL the YouTube video: fetched without its transcript; $NO_SPEECH"
  fetched 'watch?v=jNQXAC9IVRw' video "yt-dlp audio" "[\"$NO_SOUND\"]" $'SECRET description\n\nTranscript:\nSECRET speech'
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[7]}" "FAIL the YouTube video: fetched without its transcript; $NO_SOUND"
  fetched 'watch?v=jNQXAC9IVRw' web "page source" "[]" $'SECRET page\n\nTranscript:\nSECRET words'
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[7]}" "FAIL the YouTube video: fetched without its transcript"
}

@test "the repository is a FAIL without a README, as another kind, or when GitHub's allowance is spent" {
  fetched yt-dlp repository api.github.com "[]" $'SECRET description\n\nREADME: none'
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[9]}" "FAIL the GitHub repository: fetched without its README"
  assert_equal "$(grep -c ^PASS <<<"$output")" 12
  fetched yt-dlp web "page source" "[]" $'SECRET page\n\nREADME:\nSECRET readme'
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[9]}" "FAIL the GitHub repository: fetched without its README"
  fails yt-dlp 75 "github.com limits reads without a login for now: try again later"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[9]}" "FAIL the GitHub repository: exit 75: github.com limits reads without a login for now: try again later"
}

@test "the login page is a FAIL when it is fetched, or fails for another reason" {
  fetched edit web curl "[]" "SECRET login form"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[10]}" "FAIL the login page: it was fetched"
  fails edit 75 "www.instagram.com limits reads without a login for now: try again later"
  run -1 --separate-stderr "$live" "$GIVEN"
  assert_equal "${lines[10]}" "FAIL the login page: not refused as a login: exit 75: www.instagram.com limits reads without a login for now: try again later"
  assert_equal "$(grep -c ^PASS <<<"$output")" 12
}

@test "a worker session is refused before anything is fetched, and the coordinator's is not" {
  local role
  for role in builder assistant; do
    AGENT_TEAM_ROLE=$role run -1 --separate-stderr "$live" "$GIVEN"
    assert_equal "$stderr" "fetch-live: a $role session may not run the fetcher's live check: that is the coordinator's"
    assert_equal "$output" ""
  done
  assert_equal "$(stub_calls team)" ""
  AGENT_TEAM_ROLE=coordinator run -0 "$live" "$GIVEN"
}

@test "a malformed line exits 2 with the usage, and --help prints who runs it, when and what it needs" {
  local args
  for args in "$GIVEN $PHOTOS $PHOTOS" "reel" "--all" "ftp://example.com/" "$GIVEN photos" \
    "$GIVEN ftp://example.com/"; do
    # shellcheck disable=SC2086 # the line is words
    run -2 --separate-stderr "$live" $args
    assert_equal "$stderr" "usage: tests/fetch-live [<reel link> [<photo post link>]]"
  done
  run -2 "$live" "$GIVEN" ""
  run -2 "$live" ""
  run -0 "$live" --help
  assert_contains "$output" "Who and when: the coordinator, on the home PC"
  assert_contains "$output" "It needs the network, bubblewrap and curl"
  assert_contains "$output" "Usage: tests/fetch-live [<reel link> [<photo post link>]]"
  assert_equal "$(stub_calls team)" ""
}
