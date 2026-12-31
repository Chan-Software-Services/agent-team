#!/usr/bin/env bats
# shellcheck disable=SC2153 # LOCK and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: each registered project's lines, and the projects line.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
}

@test "each registered project's lines pass for a correct clone; Conventioner's pool is Conventioner-3930b8" {
  only_checks 200-projects.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(grep -E '^.... [a-z ]+ (conventioner|site): ' <<<"$output")" "PASS checkout conventioner: ~/projects/Conventioner, a primary checkout
PASS origin conventioner: https://github.com/Chan-Software-Services/Conventioner.git
PASS task dir conventioner: git ignores .scratch/task/
PASS gate conventioner: no-mistakes has a gate for it
PASS slots conventioner: every slot is in the pool Conventioner-3930b8, as treehouse names it from origin
PASS leases conventioner: no slot of the pool is leased
PASS trust conventioner: claude starts background sessions in ~/projects/Conventioner
PASS branches conventioner: every local branch is on origin
PASS changes conventioner: the primary checkout is clean
PASS checkout site: ~/projects/site, a primary checkout
PASS origin site: https://github.com/owner/site.git
PASS task dir site: git ignores .scratch/task/
PASS trust site: claude starts background sessions in ~/projects/site
PASS branches site: every local branch is on origin
PASS changes site: the primary checkout is clean"
  # The gate was asked in its checkout, which the doctor left as it was.
  assert_equal "$(git -C "${CONVENTIONER:?}" status --porcelain)" ""
}

@test "a missing clone fails its checkout line with the clone command, and its other lines are skipped" {
  only_checks 200-projects.sh
  tools_at arch
  local clone="git clone https://github.com/owner/site.git ~/projects/site"
  rm -rf "${SITE:?}"
  run_bin -1 team-doctor
  assert_equal "$(grep -E ' site: ' <<<"$output")" "FAIL checkout site: ~/projects/site is missing; fix: $clone"
  # A folder that is no git checkout, or a worktree of another checkout, is no primary checkout.
  mkdir -p "$SITE"
  run_bin -1 team-doctor
  assert_equal "$(grep -E ' site: ' <<<"$output")" "FAIL checkout site: ~/projects/site is not a git checkout; fix: move it aside, then $clone"
  rmdir "$SITE"
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$SITE"
  # The whole doctor, since the last assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  # The content scan's own line for site is no projects line.
  assert_equal "$(grep -E ' site: ' <<<"$output" | grep -v '^PASS content scan site: ')" "FAIL checkout site: ~/projects/site is a worktree of ~/projects/Conventioner, not a primary checkout; fix: move it aside, then $clone"
  # Nothing else fails; team-config sees the worktree as site's checkout, with no memory set up.
  assert_equal "$(unpassed | grep -v ' site: ' || true)" "WARN memory: memory site setting missing; fix: team-config apply"
  # A worktree shows its checkout's origin, so a moved one there is Conventioner's line alone.
  git -C "${CONVENTIONER:?}" remote set-url origin https://github.com/chanjdaniel/Conventioner.git
  TEAM_DOCTOR_CHECKS='084-moved-origins.sh 200-projects.sh' run_bin -1 team-doctor
  assert_equal "$(grep -E ' site: ' <<<"$output")" "FAIL checkout site: ~/projects/site is a worktree of ~/projects/Conventioner, not a primary checkout; fix: move it aside, then $clone"
  assert_contains "$(line_of 'moved origin conventioner')" "FAIL moved origin conventioner: "
}

@test "an origin other than https://github.com/<repo>.git fails, and so does a treehouse pool named from it" {
  only_checks 200-projects.sh
  tools_at arch
  local url
  for url in git@github.com:owner/site.git https://github.com/owner/site; do
    git -C "${SITE:?}" remote set-url origin "$url"
    run_bin -1 team-doctor
    assert_equal "$(line_of 'origin site')" "FAIL origin site: origin is $url, not https://github.com/owner/site.git; fix: git -C ~/projects/site remote set-url origin https://github.com/owner/site.git"
  done
  git -C "${SITE:?}" remote remove origin
  run_bin -1 team-doctor
  assert_equal "$(line_of 'origin site')" "FAIL origin site: no remote origin; fix: git -C ~/projects/site remote add origin https://github.com/owner/site.git"

  url=git@github.com:Chan-Software-Services/Conventioner.git
  git -C "${CONVENTIONER:?}" remote set-url origin "$url"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "FAIL slots conventioner: not in the pool Conventioner-$(printf '%s' "$url" | sha256sum | cut -c1-6), as treehouse names it from origin $url: ~/.treehouse/Conventioner-3930b8/1/Conventioner, ~/.treehouse/Conventioner-3930b8/2/Conventioner; fix: the origin line's fix"
  git -C "${CONVENTIONER:?}" remote remove origin
  run_bin -1 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "FAIL slots conventioner: unknown, since treehouse names the pool from origin, which is missing; fix: the origin line's fix"
}

@test "a treehouse project's origin on a moved repository gets the pool move fix, never a bare set-url" {
  only_checks 200-projects.sh
  tools_at arch
  local url fix="move conventioner's treehouse pool with the origin: check that no session runs in a slot (sops/portability.md, A repository that moves owner, step 3.1), then run team-pool-move conventioner https://github.com/Chan-Software-Services/Conventioner.git"
  for url in https://github.com/chanjdaniel/Conventioner.git git@github.com:ChanJDaniel/Conventioner; do
    git -C "${CONVENTIONER:?}" remote set-url origin "$url"
    run_bin -1 team-doctor
    assert_equal "$(line_of 'origin conventioner')" "FAIL origin conventioner: origin is $url, not https://github.com/Chan-Software-Services/Conventioner.git; fix: $fix"
  done
  # Another form of the registry's URL is set back, which names the registry's pool again.
  url=git@github.com:Chan-Software-Services/Conventioner.git
  git -C "${CONVENTIONER:?}" remote set-url origin "$url"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'origin conventioner')" "FAIL origin conventioner: origin is $url, not https://github.com/Chan-Software-Services/Conventioner.git; fix: git -C ~/projects/Conventioner remote set-url origin https://github.com/Chan-Software-Services/Conventioner.git"
  # A missing origin is added.
  git -C "${CONVENTIONER:?}" remote remove origin
  run_bin -1 team-doctor
  assert_equal "$(line_of 'origin conventioner')" "FAIL origin conventioner: no remote origin; fix: git -C ~/projects/Conventioner remote add origin https://github.com/Chan-Software-Services/Conventioner.git"
}

@test "a project's origin already on the new owner of the repository the registry still names by its old one gets the registry edit, never a set-url back" {
  only_checks 200-projects.sh
  tools_at arch
  sed -i 's#^repo = "Chan-Software-Services/Conventioner"$#repo = "chanjdaniel/Conventioner"#' "$TEAM_HOME/projects.toml"
  local url fix="set conventioner's repo = \"Chan-Software-Services/Conventioner\" in projects.toml, as team project --check names it, and leave the origin as it is"
  for url in https://github.com/Chan-Software-Services/Conventioner.git git@github.com:chan-software-services/Conventioner; do
    git -C "${CONVENTIONER:?}" remote set-url origin "$url"
    run_bin -1 team-doctor
    assert_equal "$(line_of 'origin conventioner')" "FAIL origin conventioner: origin is $url, on Chan-Software-Services/Conventioner, where the registry's chanjdaniel/Conventioner moved (bin/lib/repo-moves.json); fix: $fix"
  done
  # An origin still on the old owner, in another form than the registry's URL, is no origin on the
  # new one: a treehouse project's gets the pool move, as before.
  for url in git@github.com:chanjdaniel/Conventioner.git https://github.com/chanjdaniel/Conventioner; do
    git -C "${CONVENTIONER:?}" remote set-url origin "$url"
    run_bin -1 team-doctor
    assert_equal "$(line_of 'origin conventioner')" "FAIL origin conventioner: origin is $url, not https://github.com/chanjdaniel/Conventioner.git; fix: move conventioner's treehouse pool with the origin: check that no session runs in a slot (sops/portability.md, A repository that moves owner, step 3.1), then run team-pool-move conventioner https://github.com/Chan-Software-Services/Conventioner.git"
  done
  # The registry's own URL still passes, and another repository is set back as before.
  git -C "${CONVENTIONER:?}" remote set-url origin https://github.com/chanjdaniel/Conventioner.git
  run_bin team-doctor
  assert_equal "$(line_of 'origin conventioner')" "PASS origin conventioner: https://github.com/chanjdaniel/Conventioner.git"
  git -C "${CONVENTIONER:?}" remote set-url origin https://github.com/someone/Conventioner.git
  run_bin -1 team-doctor
  assert_equal "$(line_of 'origin conventioner')" "FAIL origin conventioner: origin is https://github.com/someone/Conventioner.git, not https://github.com/chanjdaniel/Conventioner.git; fix: git -C ~/projects/Conventioner remote set-url origin https://github.com/chanjdaniel/Conventioner.git"
}

@test "moved origins passes on a machine whose origins name no moved repository, saying how many it read, and each project's line its origin" {
  only_checks 084-moved-origins.sh
  tools_at arch
  # The team home's origin is the sandbox's bare repository and the code checkout has none, so
  # moved origins reads one, and each project's primary checkout has its line.
  run_bin -0 team-doctor
  # shellcheck disable=SC2088 # the doctor's lines name HOME as ~
  assert_equal "$output" "PASS team home: $TEAM_HOME, named by TEAM_HOME: a checkout of its own on dev, with an origin
PASS moved origins: read 1 origin (the code checkout's and the team home's), and none names a moved repository of bin/lib/repo-moves.json
PASS moved origin conventioner: conventioner's checkout ~/projects/Conventioner has origin https://github.com/Chan-Software-Services/Conventioner.git, which names no moved repository of bin/lib/repo-moves.json
PASS moved origin site: site's checkout ~/projects/site has origin https://github.com/owner/site.git, which names no moved repository of bin/lib/repo-moves.json"
  # The new owner in any case is no move's from.
  git -C "${CODE_CHECKOUT:?}" remote add origin https://github.com/chan-software-services/agent-team.git
  run_bin -0 team-doctor
  assert_equal "$(line_of 'moved origins')" "PASS moved origins: read 2 origins (the code checkout's and the team home's), and none names a moved repository of bin/lib/repo-moves.json"
  # Nor is an SSH remote of the new owner, or of the old owner's repository that never moved.
  git -C "${CONVENTIONER:?}" remote set-url origin git@github.com:Chan-Software-Services/Conventioner.git
  git -C "${SITE:?}" remote set-url origin ssh://git@github.com/chanjdaniel/site.git/
  run_bin -0 team-doctor
  # shellcheck disable=SC2088
  assert_equal "$(grep '^PASS moved origin ' <<<"$output")" "PASS moved origin conventioner: conventioner's checkout ~/projects/Conventioner has origin git@github.com:Chan-Software-Services/Conventioner.git, which names no moved repository of bin/lib/repo-moves.json
PASS moved origin site: site's checkout ~/projects/site has origin ssh://git@github.com/chanjdaniel/site.git/, which names no moved repository of bin/lib/repo-moves.json"
}

@test "moved origins names the code checkout and the team home whose origin, HTTPS or SSH, names a moved repository, and each project's line its own, with its fix, a treehouse project's the pool move" {
  only_checks 084-moved-origins.sh
  tools_at arch
  register intone chanjdaniel/intone_app direct-pr git
  local intone=$HOME/projects/intone_app
  git -C "${CODE_CHECKOUT:?}" remote add origin https://github.com/chanjdaniel/agent-team.git
  git -C "${TEAM_HOME:?}" remote set-url origin git@github.com:chanjdaniel/agent-team-records.git
  git -C "${CONVENTIONER:?}" remote set-url origin https://github.com/ChanJDaniel/Conventioner/
  git -C "${intone:?}" remote set-url origin ssh://git@github.com/chanjdaniel/intone_app.git/
  run_bin -1 team-doctor
  assert_equal "$(line_of 'moved origins')" "FAIL moved origins: the code checkout $CODE_CHECKOUT has origin https://github.com/chanjdaniel/agent-team.git, a repository that moved to Chan-Software-Services/agent-team; the team home $TEAM_HOME has origin git@github.com:chanjdaniel/agent-team-records.git, a repository that moved to Chan-Software-Services/agent-team-records; fix: git -C $CODE_CHECKOUT remote set-url origin https://github.com/Chan-Software-Services/agent-team.git; git -C $TEAM_HOME remote set-url origin https://github.com/Chan-Software-Services/agent-team-records.git"
  # shellcheck disable=SC2088 # the doctor's lines name HOME as ~
  assert_equal "$(line_of 'moved origin conventioner')" "FAIL moved origin conventioner: conventioner's checkout ~/projects/Conventioner has origin https://github.com/ChanJDaniel/Conventioner/, a repository that moved to Chan-Software-Services/Conventioner; fix: move conventioner's treehouse pool with the origin: check that no session runs in a slot (sops/portability.md, A repository that moves owner, step 3.1), then run team-pool-move conventioner https://github.com/Chan-Software-Services/Conventioner.git"
  # shellcheck disable=SC2088
  assert_equal "$(line_of 'moved origin intone')" "FAIL moved origin intone: intone's checkout ~/projects/intone_app has origin ssh://git@github.com/chanjdaniel/intone_app.git/, a repository that moved to Chan-Software-Services/intone_app; fix: git -C ~/projects/intone_app remote set-url origin https://github.com/Chan-Software-Services/intone_app.git"
  assert_contains "$(line_of 'moved origin site')" "PASS moved origin site: "
  # Each fix, run, clears its checkout; the doctor itself changed nothing.
  assert_equal "$(git -C "${CODE_CHECKOUT:?}" remote get-url origin)" https://github.com/chanjdaniel/agent-team.git
  git -C "${CODE_CHECKOUT:?}" remote set-url origin https://github.com/Chan-Software-Services/agent-team.git
  git -C "${TEAM_HOME:?}" remote set-url origin https://github.com/Chan-Software-Services/agent-team-records.git
  git -C "${intone:?}" remote set-url origin https://github.com/Chan-Software-Services/intone_app.git
  run_bin -1 team-doctor
  assert_equal "$(grep '^FAIL' <<<"$output")" "FAIL moved origin conventioner: conventioner's checkout ~/projects/Conventioner has origin https://github.com/ChanJDaniel/Conventioner/, a repository that moved to Chan-Software-Services/Conventioner; fix: move conventioner's treehouse pool with the origin: check that no session runs in a slot (sops/portability.md, A repository that moves owner, step 3.1), then run team-pool-move conventioner https://github.com/Chan-Software-Services/Conventioner.git"
  assert_equal "$(line_of 'moved origins')" "PASS moved origins: read 2 origins (the code checkout's and the team home's), and none names a moved repository of bin/lib/repo-moves.json"
}

@test "moved origins reads a primary checkout once, the code checkout's from a worktree of it, on its own line though it is a project's, and skips a missing checkout" {
  only_checks 084-moved-origins.sh
  tools_at arch
  # The code checkout is also a registered project's primary checkout, by a link at the path the
  # registry names, read from a worktree of it.
  ln -s "$CODE_CHECKOUT" "$HOME/agent-team"
  printf '%s\n' '[agent-team]' 'repo = "Chan-Software-Services/agent-team"' 'path = "agent-team"' 'base = "dev"' \
    'delivery = "direct-pr"' 'merge_method = "merge"' 'required_checks = []' 'task_dir = ".scratch/task"' 'docs = []' \
    'toolkits = []' '[agent-team.pool]' 'provider = "git"' 'slots = []' >>"$TEAM_HOME/projects.toml"
  git -C "${CODE_CHECKOUT:?}" remote add origin git@github.com:chanjdaniel/agent-team
  git -C "${CODE_CHECKOUT:?}" checkout -q -b feat/T1-thing
  git -C "${CODE_CHECKOUT:?}" add -A
  git -C "${CODE_CHECKOUT:?}" commit -q -m "chore: the code"
  git -C "${CODE_CHECKOUT:?}" worktree add -q "$BATS_TEST_TMPDIR/wt" -b feat/T2-other
  rm -rf "${SITE:?}"
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/wt run_bin -1 team-doctor
  assert_equal "$(line_of 'moved origins')" "FAIL moved origins: the code checkout $CODE_CHECKOUT has origin git@github.com:chanjdaniel/agent-team, a repository that moved to Chan-Software-Services/agent-team; fix: git -C $CODE_CHECKOUT remote set-url origin https://github.com/Chan-Software-Services/agent-team.git"
  assert_equal "$(grep -o '^[A-Z]* moved origin [^:]*' <<<"$output")" "PASS moved origin conventioner"
  git -C "${CODE_CHECKOUT:?}" remote set-url origin https://github.com/Chan-Software-Services/agent-team.git
  CODE_CHECKOUT=$BATS_TEST_TMPDIR/wt run_bin -0 team-doctor
  assert_equal "$(line_of 'moved origins')" "PASS moved origins: read 2 origins (the code checkout's and the team home's), and none names a moved repository of bin/lib/repo-moves.json"
}

# slot_restore <file> <record>: the slots line's fix for a slot the checkout's record <record>
# names whose .git file <file> names another git directory.
slot_restore() {
  printf '%s\n' "restore $1 by hand once you know why it changed: move it aside and write the one line \"gitdir: $2\" to it"
}

@test "a treehouse slot outside the pool its origin names fails the slots line" {
  tools_at arch
  sed -i 's#\.treehouse/Conventioner-3930b8/2/#.treehouse/Conventioner-8e12e0/2/#' "$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL slots conventioner: not in the pool Conventioner-3930b8, as treehouse names it from origin: ~/.treehouse/Conventioner-8e12e0/2/Conventioner; fix: put conventioner's pool.slots in projects.toml under the pool's directory, ~/.treehouse/Conventioner-3930b8/ unless its treehouse.toml sets another root"
}

@test "slots: a slot that is a worktree of another clone of the same origin warns, naming it and how many slots are the team's, and on a slot whose .git file names another git directory than the checkout's record gives (report F13)" {
  only_checks 200-projects.sh
  tools_at arch
  local pool=$HOME/.treehouse/Conventioner-3930b8 other=$HOME/firstmate/projects/Conventioner shown remove gitdir file
  # Slot 2 is this checkout's worktree and slot 1 does not exist: both pass, as treehouse makes 1.
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$pool/2/Conventioner"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "PASS slots conventioner: every slot is in the pool Conventioner-3930b8, as treehouse names it from origin"
  # Slot 2's .git file naming another git directory warns with what it names and what the
  # checkout's record gives, running no git in the slot, and the slot is not counted the team's.
  file=$(realpath "$pool/2/Conventioner")/.git
  gitdir=$(sed -n 's/^gitdir: //p' "$file")
  redirect_worktree_git "$pool/2/Conventioner"
  git -C "${pool:?}/2/Conventioner" status >/dev/null
  rm "$BATS_TEST_TMPDIR/marker"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 2: $file names $BATS_TEST_TMPDIR/redirect/.git, not its git directory $(realpath "$gitdir"); fix: $(slot_restore "$file" "$(realpath "$gitdir")")"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
  printf 'gitdir: %s\n' "$gitdir" >"$file"

  # Another clone with the same folder name and origin shares the pool, and owns slot 1.
  git clone -q "$CONVENTIONER" "$other"
  git -C "${other:?}" remote set-url origin https://github.com/Chan-Software-Services/Conventioner.git
  git -C "${other:?}" worktree add -q --detach "$pool/1/Conventioner"
  # shellcheck disable=SC2088 # the doctor's lines name HOME as ~
  shown='~/.treehouse/Conventioner-3930b8'
  remove="git -C ~/firstmate/projects/Conventioner worktree remove"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 1 is a worktree of ~/firstmate/projects/Conventioner, so 1 of 2 slots are the team's; fix: Daniel's, once nothing in it is needed by that clone: $remove $shown/1/Conventioner"

  # Slot 2's .git file naming another git directory once more, with slot 1 the other clone's:
  # neither slot is the team's, and both slots' reasons show.
  redirect_worktree_git "$pool/2/Conventioner"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 1 is a worktree of ~/firstmate/projects/Conventioner, so 0 of 2 slots are the team's; slot 2: $file names $BATS_TEST_TMPDIR/redirect/.git, not its git directory $(realpath "$gitdir"); fix: Daniel's, once nothing in it is needed by that clone: $remove $shown/1/Conventioner; $(slot_restore "$file" "$(realpath "$gitdir")")"
  printf 'gitdir: %s\n' "$gitdir" >"$file"

  # Its slot 3, which the registry does not list, is the pool's too.
  git -C "${other:?}" worktree add -q --detach "$pool/3/Conventioner"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 1 is a worktree of ~/firstmate/projects/Conventioner; slot 3 is a worktree of ~/firstmate/projects/Conventioner, so 1 of 3 slots are the team's; fix: Daniel's, once nothing in it is needed by that clone: $remove $shown/1/Conventioner; $remove $shown/3/Conventioner"
  # The doctor only looked.
  assert_equal "$(git -C "${other:?}" worktree list --porcelain | grep -c '^worktree ')" 3
}

@test "slots: a slot the checkout's record still names after its folder was removed, now another clone's worktree, warns and is not the team's" {
  only_checks 200-projects.sh
  tools_at arch
  local pool=$HOME/.treehouse/Conventioner-3930b8 other=$HOME/firstmate/projects/Conventioner slot file record
  slot=$pool/1/Conventioner
  # The checkout's slot 1 is removed by hand, leaving its record, which git prunes only later.
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$slot"
  record=$(realpath "$(sed -n 's/^gitdir: //p' "$slot/.git")")
  rm -r "${slot:?}"
  # Another clone sharing the pool makes its worktree at the same path.
  git clone -q "$CONVENTIONER" "$other"
  git -C "${other:?}" remote set-url origin https://github.com/Chan-Software-Services/Conventioner.git
  git -C "${other:?}" worktree add -q --detach "$slot"
  [[ -f $record/gitdir ]]
  file=$(realpath "$slot")/.git
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 1: $file names $(sed -n 's/^gitdir: //p' "$file"), not its git directory $record; fix: $(slot_restore "$file" "$record")"
}

@test "slots: a slot whose .git file names another git directory keeps that file's text out of the fix, and its control characters and semicolons out of the reason" {
  only_checks 200-projects.sh
  tools_at arch
  local pool=$HOME/.treehouse/Conventioner-3930b8 file record line named
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$pool/2/Conventioner"
  file=$(realpath "$pool/2/Conventioner")/.git
  record=$(realpath "$(sed -n 's/^gitdir: //p' "$file")")
  for line in 'gitdir: /nowhere; echo x #' $'gitdir: /nowhere\techo x #'; do
    printf '%s\n' "$line" >"$file"
    named=${line#gitdir: } named=${named//[$'\t';]/?}
    run_bin -0 team-doctor
    assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 2: $file names $named, not its git directory $record; fix: $(slot_restore "$file" "$record")"
    run_bin -0 --separate-stderr team-doctor --json
    assert_equal "$(jq -c '.[] | select(.check == "slots conventioner") | [.reason, .fix]' <<<"$output")" \
      "$(jq -nc --arg reason "slot 2: $file names $named, not its git directory $record" --arg fix "$(slot_restore "$file" "$record")" '[$reason, $fix]')"
  done
}

@test "slots: a slot that is an empty folder, or holds no worktree, warns (T45)" {
  only_checks 200-projects.sh
  tools_at arch
  # shellcheck disable=SC2088 # the doctor's lines name HOME as ~
  local pool=$HOME/.treehouse/Conventioner-3930b8 shown='~/.treehouse/Conventioner-3930b8'
  # A removed worktree leaves its numbered folder, which treehouse does not make a slot in again.
  mkdir -p "$pool/1" "$pool/2/Conventioner" "$pool/4"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 1 is an empty folder, so treehouse numbers new slots past it; slot 2 is an empty folder, so treehouse numbers new slots past it; slot 4 is an empty folder, so treehouse numbers new slots past it; fix: rmdir $shown/1; rmdir $shown/2/Conventioner $shown/2; rmdir $shown/4"

  # A folder holding something that is no worktree is Daniel's to look at.
  rmdir "$pool/1" "$pool/4"
  touch "$pool/2/Conventioner/notes.txt"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "WARN slots conventioner: slot 2 holds no git worktree; fix: Daniel looks at $shown/2/Conventioner and moves it aside"

  rm -r "${pool:?}/2"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'slots conventioner')" "PASS slots conventioner: every slot is in the pool Conventioner-3930b8, as treehouse names it from origin"
}

# ledger_opened <task> <slot>: <task> opened in Conventioner, in its slot <slot> (relative to HOME).
ledger_opened() {
  jq -cn --arg task "$1" --arg wt "$HOME/$2" '{ts: "2026-10-24T10:00:00Z", task: $task, event: "opened",
    project: "conventioner", path: "feature", type: "feat", title: "Work", branch: "feat/\($task)-work",
    base: "main", base_sha: "0000000", worktree: $wt}' >>"$TEAM_HOME/ledger.jsonl"
}

@test "leases: each slot the pool leases is an open task's worktree there, or a WARN naming it with the return" {
  only_checks 200-projects.sh
  tools_at arch
  local pool=.treehouse/Conventioner-3930b8 fix
  ledger_opened T1 "$pool/1/Conventioner"
  ledger_opened T2 "$pool/2/Conventioner"
  leased_slots "$pool/1/Conventioner" T1 "$pool/2/Conventioner" T2
  run_bin -0 team-doctor
  assert_equal "$(line_of 'leases conventioner')" "PASS leases conventioner: every leased slot (2) is an open task's worktree here"
  # The lease is asked of treehouse in the checkout.
  assert_equal "$(git -C "${CONVENTIONER:?}" status --porcelain)" ""

  # A closed task, an open task whose worktree is elsewhere (a lease a failed team-open left), and
  # a holder that is no task: each is named, with the return for Daniel.
  jq -cn '{ts: "2026-10-24T11:00:00Z", task: "T1", event: "closed", archive: [], returned: [], kept: []}' >>"$TEAM_HOME/ledger.jsonl"
  leased_slots "$pool/1/Conventioner" T1 "$pool/3/Conventioner" T2 "$pool/4/Conventioner" agent
  run_bin -0 team-doctor
  fix="cd ~/projects/Conventioner && ~/projects/Conventioner/scripts/th-return.sh"
  assert_equal "$(line_of 'leases conventioner')" "WARN leases conventioner: ~/$pool/1/Conventioner is leased to T1, which is closed; ~/$pool/3/Conventioner is leased to T2, whose worktree in conventioner is not there; ~/$pool/4/Conventioner is leased to agent, no task of the ledger; fix: once nothing in it is needed, Daniel returns each in their own terminal, which asks before discarding changes: $fix ~/$pool/1/Conventioner; $fix ~/$pool/3/Conventioner; $fix ~/$pool/4/Conventioner"

  # A ticket worktree's lease is held as T<n>--NN, the open worktree of that ticket.
  jq -cn --arg wt "$HOME/$pool/6/Conventioner" '{ts: "2026-10-24T11:30:00Z", task: "T2", event: "worktree-added",
    project: "conventioner", branch: "feat/T2-work--03", base: "feat/T2-work", base_sha: "0000000", worktree: $wt,
    ticket: "03"}' >>"$TEAM_HOME/ledger.jsonl"
  leased_slots "$pool/2/Conventioner" T2 "$pool/6/Conventioner" T2--03 "$pool/7/Conventioner" T2--04
  run_bin -0 team-doctor
  assert_equal "$(line_of 'leases conventioner')" "WARN leases conventioner: ~/$pool/7/Conventioner is leased to T2--04, whose worktree in conventioner is not there; fix: once nothing in it is needed, Daniel returns each in their own terminal, which asks before discarding changes: $fix ~/$pool/7/Conventioner"

  # A worktree-moved to the leased slot makes it the task's again.
  jq -cn --arg from "$HOME/$pool/2/Conventioner" --arg wt "$HOME/$pool/3/Conventioner" '{ts: "2026-10-24T12:00:00Z",
    task: "T2", event: "worktree-moved", project: "conventioner", branch: "feat/T2-work", from: $from, worktree: $wt,
    machine: "laptop"}' >>"$TEAM_HOME/ledger.jsonl"
  leased_slots "$pool/3/Conventioner" T2
  run_bin -0 team-doctor
  assert_equal "$(line_of 'leases conventioner')" "PASS leases conventioner: every leased slot (1) is an open task's worktree here"

  # The ledger spells T5's slot otherwise than treehouse does: one directory (report F6).
  local other
  mkdir -p "$HOME/$pool/5/Conventioner"
  other=$(other_spelling "$HOME/.treehouse")
  ledger_opened T5 "${other##*/}/Conventioner-3930b8/5/Conventioner"
  leased_slots "$pool/3/Conventioner" T2 "$pool/5/Conventioner" T5
  run_bin -0 team-doctor
  assert_equal "$(line_of 'leases conventioner')" "PASS leases conventioner: every leased slot (2) is an open task's worktree here"
}

@test "leases: the fix for a slot with files in its task directory copies them into the records, clears them, then returns it, so the load check's cleanliness check passes" {
  only_checks 200-projects.sh
  tools_at arch
  local pool=.treehouse/Conventioner-3930b8 slot line fix
  # The team home's path holds a space, which the printed fix must keep as one word.
  local home="$BATS_TEST_TMPDIR/team home"
  mv "$TEAM_HOME" "$home"
  echo "$home" >"$HOME/.config/agent-team/home"
  # th-return.sh stands in for the project's return command: it records its argument.
  mkdir -p "$CONVENTIONER/scripts"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "$1" >>"$BATS_TEST_TMPDIR/returned"' >"$CONVENTIONER/scripts/th-return.sh"
  chmod +x "$CONVENTIONER/scripts/th-return.sh"
  # Slots 1 and 2 are real worktrees of the checkout, as the load check meets them, each holding an
  # old task's files; T1 is closed, slot 2 is leased to a holder that is no task, and slot 3 to T5,
  # an open task whose worktree here is slot 4.
  for slot in 1 2 3; do
    git -C "${CONVENTIONER:?}" worktree add -q --detach "$HOME/$pool/$slot/Conventioner"
    mkdir -p "$HOME/$pool/$slot/Conventioner/.scratch/task/sub dir"
    echo "notes $slot" >"$HOME/$pool/$slot/Conventioner/.scratch/task/notes.md"
    echo "deep $slot" >"$HOME/$pool/$slot/Conventioner/.scratch/task/sub dir/a.txt"
    echo "SECRET=$slot" >"$HOME/$pool/$slot/Conventioner/.scratch/task/.env"
  done
  TEAM_HOME=$home ledger_opened T1 "$pool/1/Conventioner"
  jq -cn '{ts: "2026-10-24T11:00:00Z", task: "T1", event: "closed", archive: [], returned: [], kept: []}' >>"$home/ledger.jsonl"
  mkdir -p "$HOME/$pool/4/Conventioner"
  TEAM_HOME=$home ledger_opened T5 "$pool/4/Conventioner"
  leased_slots "$pool/1/Conventioner" T1 "$pool/2/Conventioner" agent "$pool/3/Conventioner" T5
  # T1's close archived its scratch: the fix must leave that archive as it is.
  mkdir -p "$home/tasks/T1/scratch"
  echo "archived 1" >"$home/tasks/T1/scratch/notes.md"
  TEAM_HOME=$home run_bin -0 team-doctor
  line=$(line_of 'leases conventioner')
  # shellcheck disable=SC2088 # ~ is part of the lines as the doctor prints them
  assert_contains "$line" "~/$pool/1/Conventioner is leased to T1, which is closed, and its task directory ~/$pool/1/Conventioner/.scratch/task is not empty (.env notes.md sub dir)"
  # shellcheck disable=SC2088 # ~ is part of the lines as the doctor prints them
  assert_contains "$line" "~/$pool/2/Conventioner is leased to agent, no task of the ledger, and its task directory ~/$pool/2/Conventioner/.scratch/task is not empty"
  # Before the fix, the load check's cleanliness check refuses the slot.
  TEAM_HOME=$home run bash -c 'code=$1 primary=$2 slot=$3; set --; source "$code/bin/lib/team.sh"; slot_changes "$primary" "$slot" .scratch/task' check "$REPO_ROOT" "$CONVENTIONER" "$HOME/$pool/1/Conventioner"
  assert_contains "$output" "a non-empty task directory .scratch/task"

  # Daniel follows the printed fix to the letter, in a terminal of their own.
  fix=${line#*asks before discarding changes: }
  TEAM_HOME=$home run bash -c "$fix"
  assert_equal "$status" 0
  # Every slot's files are under tasks/leftover/, whatever its holder, where no task's checkpoint
  # or close mirror reaches, the secret left out as team-close leaves it out; the archive of the
  # closed task is as team-close left it, and the open task's has none made.
  for slot in 1 2 3; do
    assert_equal "$(<"$home/tasks/leftover/conventioner-$slot/notes.md")" "notes $slot"
    assert_equal "$(<"$home/tasks/leftover/conventioner-$slot/sub dir/a.txt")" "deep $slot"
    [[ ! -e $home/tasks/leftover/conventioner-$slot/.env ]]
  done
  assert_equal "$(<"$home/tasks/T1/scratch/notes.md")" "archived 1"
  [[ -z $(find "$home/tasks/T1/scratch" -name '*.before-return') ]]
  [[ ! -e $home/tasks/T5 ]]
  # T5's own checkpoint then mirrors its worktree's task directory over tasks/T5/scratch, deleting
  # what is not in it, and slot 3's copy is still there after.
  mkdir -p "$HOME/$pool/4/Conventioner/.scratch/task"
  echo "T5 notes" >"$HOME/$pool/4/Conventioner/.scratch/task/notes.md"
  TEAM_HOME=$home run bash -c 'code=$1 dir=$2; set --; source "$code/bin/lib/team.sh"; archive_task_dir "$dir" conventioner tasks/T5/scratch' check "$REPO_ROOT" "$HOME/$pool/4/Conventioner/.scratch/task"
  assert_equal "$status" 0
  assert_equal "$(<"$home/tasks/T5/scratch/notes.md")" "T5 notes"
  assert_equal "$(<"$home/tasks/leftover/conventioner-3/notes.md")" "notes 3"
  # Each slot was returned, after its files were cleared, so the slot is clean for the next load
  # check.
  assert_equal "$(<"$BATS_TEST_TMPDIR/returned")" "$HOME/$pool/1/Conventioner
$HOME/$pool/2/Conventioner
$HOME/$pool/3/Conventioner"
  for slot in 1 2 3; do
    TEAM_HOME=$home run bash -c 'code=$1 primary=$2 slot=$3; set --; source "$code/bin/lib/team.sh"; slot_changes "$primary" "$slot" .scratch/task' check "$REPO_ROOT" "$CONVENTIONER" "$HOME/$pool/$slot/Conventioner"
    assert_equal "$status" 0
    assert_equal "$output" ""
  done

  # Nothing is cleared unless the copy succeeded: a records folder that cannot be made keeps the
  # files and does not return the slot.
  echo again >"$HOME/$pool/1/Conventioner/.scratch/task/notes.md"
  : >"$BATS_TEST_TMPDIR/returned"
  rm -rf "${home:?}/tasks/leftover"
  echo blocker >"$home/tasks/leftover"
  TEAM_HOME=$home run bash -c "${fix%%; *}"
  assert_equal "$status" 1
  assert_equal "$(<"$HOME/$pool/1/Conventioner/.scratch/task/notes.md")" "again"
  assert_equal "$(<"$BATS_TEST_TMPDIR/returned")" ""
}

@test "leases: a treehouse that does not answer warns; a git pool has no leases line" {
  only_checks 200-projects.sh
  tools_at arch
  echo 'echo "not in a git or jj repository" >&2; exit 1' >"$TOOL_ANSWERS/treehouse/status_--json.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'leases conventioner')" "WARN leases conventioner: \`treehouse status --json\` in ~/projects/Conventioner did not answer; fix: the tool treehouse line's fix"
  echo 'echo "not json"' >"$TOOL_ANSWERS/treehouse/status_--json.sh"
  run_bin -0 team-doctor
  assert_contains "$(line_of 'leases conventioner')" "did not answer"
  [[ -z $(line_of 'leases site') ]]
}

@test "a task directory git does not ignore fails, with the exclude line that ignores it" {
  only_checks 200-projects.sh
  tools_at arch
  sed -i '\#^/\.scratch/task/$#d' "$SITE/.git/info/exclude"
  # The whole doctor, since the assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL task dir site: git does not ignore .scratch/task/; fix: echo /.scratch/task/ >> ~/projects/site/.git/info/exclude"
  # Ignored by the project's own .gitignore, it passes.
  echo .scratch/ >"$SITE/.gitignore"
  git -C "${SITE:?}" add .gitignore
  git -C "${SITE:?}" commit -q -m "chore: ignore the scratch"
  git -C "${SITE:?}" push -q origin HEAD 2>/dev/null || git -C "${SITE:?}" update-ref refs/remotes/origin/main HEAD
  run_bin -0 team-doctor
  assert_equal "$(line_of 'task dir site')" "PASS task dir site: git ignores .scratch/task/"
}

@test "a no-mistakes project without a gate fails the gate line with no-mistakes init; a direct-pr project has no gate line" {
  only_checks 200-projects.sh
  tools_at arch
  : >"$STUB_FIXTURES/gates"
  # The whole doctor, since the assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL gate conventioner: no-mistakes has no gate for ~/projects/Conventioner; fix: cd ~/projects/Conventioner && no-mistakes init"
  assert_equal "$(checks | grep -cE '^gate (conventioner|site)$')" 1
  answer "no-mistakes status"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'gate conventioner')" "FAIL gate conventioner: no-mistakes is not installed; fix: the tool no-mistakes line's fix, then cd ~/projects/Conventioner && no-mistakes init"
  answer "no-mistakes status" "daemon not running"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'gate conventioner')" "FAIL gate conventioner: \`no-mistakes status\` printed no gate: daemon not running; fix: cd ~/projects/Conventioner && no-mistakes init"
}

@test "trust: a promptless claude --bg with Remote Control off in each root, FAIL on Workspace not trusted, the probe session removed either way" {
  only_checks 200-projects.sh
  tools_at arch
  echo "$SITE" >"$STUB_FIXTURES/untrusted"
  # A probe an earlier run left behind is found by its name, and goes too.
  echo '[{"id": "0badc0de", "name": "team-doctor-trust-site", "state": "idle"},
    {"id": "abcdef12", "name": "T9-builder", "state": "working"}]' >"$STUB_FIXTURES/agents.json"
  # The whole doctor, since the assertions read every line and every probe.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL trust site: claude --bg in ~/projects/site says Workspace not trusted; fix: Daniel runs claude once in ~/projects/site and accepts the trust dialog"
  assert_equal "$(cat "$STUB_CALLS/claude-bg.pwd")" "$TEAM_HOME
$CONVENTIONER
$SITE"
  # Each probe starts with Remote Control off, which a --settings value turns off over the user
  # settings' remoteControlAtStartup, so no probe leaves a row in Daniel's Remote Control list.
  local home probe rc='--settings {"remoteControlAtStartup":false}'
  home=$(printf '%s' "$TEAM_HOME" | sha256sum | cut -c1-8)
  probe=$(printf '%s' "$CONVENTIONER" | sha256sum | cut -c1-8)
  assert_equal "$(stub_calls claude | jq -r 'select(.[0] | IN("--bg", "stop", "rm")) | join(" ")')" "--bg --name team-doctor-home-trust $rc
stop $home
rm $home
--bg --name team-doctor-trust-conventioner $rc
stop $probe
rm $probe
--bg --name team-doctor-trust-site $rc
stop 0badc0de
rm 0badc0de"

  # A probe session that cannot be removed turns a pass into a warning naming it.
  rm "$STUB_FIXTURES/untrusted" "$STUB_FIXTURES/agents.json"
  sed -i "s/^  'stop '\\* | 'rm '\\*) ;;/  'stop '*) ;;\\n  'rm '*) echo 'no such session' >\\&2; exit 1 ;;/" "$STUB_FIXTURES/claude.sh"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'trust site')" "WARN trust site: claude starts background sessions in ~/projects/site, but its probe session $(printf '%s' "$SITE" | sha256sum | cut -c1-8) is left; fix: claude rm $(printf '%s' "$SITE" | sha256sum | cut -c1-8)"

  # Neither a session nor the trust error: the doctor cannot tell, and says what claude said.
  stub_script claude <<'EOF'
case $* in
  'auth status --json') echo '{"loggedIn": true, "authMethod": "claude.ai"}' ;;
  'plugin list --json') cat "$STUB_FIXTURES/plugins.json" ;;
  'plugin marketplace list --json') cat "$STUB_FIXTURES/marketplaces.json" ;;
  'agents --json') echo '[]' ;;
  *) echo "error: unknown option '--bg'" >&2; exit 3 ;;
esac
EOF
  run_bin -1 team-doctor
  assert_equal "$(line_of 'trust site')" "FAIL trust site: \`claude --bg\` in ~/projects/site printed no session id (exit 3): error: unknown option '--bg'; fix: the tool claude and claude login lines"
}

@test "trust team home: probed in the team home, where the coordinator starts, unless a project's trust line covers it" {
  only_checks 185-trust-team-home.sh 200-projects.sh
  tools_at arch
  local shown=${TEAM_HOME/#"$HOME"/\~}
  echo "$TEAM_HOME" >"$STUB_FIXTURES/untrusted"
  # The whole doctor, since the assertions read every line and its order.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL trust team home: claude --bg in $shown says Workspace not trusted; fix: Daniel runs claude once in $shown and accepts the trust dialog"
  # Before the projects' lines, after the records' and the drills'.
  assert_equal "$(checks | grep -A1 -B1 '^trust team home$')" "drills
trust team home
captures"
  [[ $(checks | grep -n '^trust team home$' | cut -d: -f1) -lt $(checks | grep -n '^checkout conventioner$' | cut -d: -f1) ]]

  # A team home that is a registered project's primary checkout is that project's trust line's to
  # probe.
  cp "$TEAM_HOME/projects.toml" "$SITE/"
  echo "$SITE" >"$STUB_FIXTURES/untrusted"
  : >"$STUB_CALLS/claude-bg.pwd"
  TEAM_HOME=$SITE run_bin -1 team-doctor
  assert_equal "$(line_of 'trust team home')" "PASS trust team home: not probed apart, since ~/projects/site is site's primary checkout, which the trust site line probes"
  assert_equal "$(line_of 'trust site')" "FAIL trust site: claude --bg in ~/projects/site says Workspace not trusted; fix: Daniel runs claude once in ~/projects/site and accepts the trust dialog"
  assert_equal "$(cat "$STUB_CALLS/claude-bg.pwd")" "$CONVENTIONER
$SITE"

  # No directory to probe: the team home line fails, and this one only says so.
  : >"$STUB_CALLS/claude-bg.pwd"
  TEAM_HOME=$BATS_TEST_TMPDIR/gone run_bin -1 team-doctor
  assert_equal "$(line_of 'trust team home')" "WARN trust team home: not probed, since $BATS_TEST_TMPDIR/gone is not a directory; fix: the team home line's fix"
  assert_equal "$(cat "$STUB_CALLS/claude-bg.pwd")" ""
}

@test "unpushed local branches and a dirty primary checkout warn, each by name" {
  tools_at arch
  # Pushed with no upstream, as team-open makes a task's branch: nothing to warn about.
  git -C "${SITE:?}" branch feat/pushed
  git -C "${SITE:?}" update-ref refs/remotes/origin/feat/pushed feat/pushed
  # On no origin branch: a branch of its own, and one ahead of its upstream.
  git -C "${SITE:?}" switch -q -c wip
  git -C "${SITE:?}" commit -q --allow-empty -m "wip: one"
  git -C "${SITE:?}" switch -q -c feat/ahead --track origin/main
  git -C "${SITE:?}" commit -q --allow-empty -m "feat: one"
  git -C "${SITE:?}" commit -q --allow-empty -m "feat: two"
  # A checkpoint's wip/site/T7 holding feat/ahead's head is no origin branch, whether fetched from
  # the team home's origin by team-open --resume or on origin (a project whose origin is the team
  # home's): it still warns.
  git -C "${SITE:?}" update-ref refs/remotes/team-home/wip/site/T7 feat/ahead
  git -C "${SITE:?}" update-ref refs/remotes/origin/wip/site/T7 feat/ahead
  git -C "${SITE:?}" switch -q main
  echo changed >>"$SITE/README.md"
  echo note >"$SITE/notes.txt"
  run_bin -0 team-doctor
  assert_equal "$(unpassed)" "WARN branches site: feat/ahead (2 commits), wip (1 commit) on no origin branch; fix: push each (git -C ~/projects/site push -u origin <branch>) or delete it
WARN changes site: changes to tracked files: README.md; untracked files: notes.txt; fix: commit, stash or remove them in ~/projects/site"
}

@test "a primary checkout with more than 10 paths of a kind names the first 10 and counts the rest" {
  only_checks 200-projects.sh
  local n tracked='' untracked='a note.txt'
  for n in 01 02 03 04 05 06 07 08 09 10 11; do echo one >"$SITE/t$n.txt"; done
  git -C "${SITE:?}" add .
  git -C "${SITE:?}" commit -q -m "test: eleven files"
  git -C "${SITE:?}" update-ref refs/remotes/origin/main main
  for n in 01 02 03 04 05 06 07 08 09 10 11; do echo two >>"$SITE/t$n.txt"; done
  # Twelve untracked files, the first in git's order with a blank in its name: one path.
  echo note >"$SITE/a note.txt"
  for n in 01 02 03 04 05 06 07 08 09 10 11; do echo note >"$SITE/u$n.txt"; done
  for n in 01 02 03 04 05 06 07 08 09 10; do tracked+="${tracked:+ }t$n.txt"; done
  for n in 01 02 03 04 05 06 07 08 09; do untracked+=" u$n.txt"; done
  run_bin -0 team-doctor
  assert_equal "$(line_of 'changes site')" "WARN changes site: changes to tracked files: $tracked and 1 more; untracked files: $untracked and 2 more; fix: commit, stash or remove them in ~/projects/site"
  # Exactly 10 of a kind are all named, as before the cap.
  git -C "${SITE:?}" restore t11.txt
  rm "$SITE/u10.txt" "$SITE/u11.txt"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'changes site')" "WARN changes site: changes to tracked files: $tracked; untracked files: $untracked; fix: commit, stash or remove them in ~/projects/site"
}

@test "an open ticket worktree's branch, never pushed, is no unpushed branch; a returned one's still is" {
  only_checks 200-projects.sh
  tools_at arch
  local task_wt=$HOME/site-wt/1 ticket_wt=$HOME/site-wt/2
  git -C "${SITE:?}" worktree add -q -b feat/T7-x "$task_wt" origin/main
  git -C "${SITE:?}" update-ref refs/remotes/origin/feat/T7-x feat/T7-x
  git -C "${SITE:?}" worktree add -q -b feat/T7-x--02 "$ticket_wt" feat/T7-x
  git -C "${ticket_wt:?}" commit -q --allow-empty -m "feat: ticket 02's"
  # Another task's branch with the same suffix and no ticket worktree still warns.
  git -C "${SITE:?}" branch feat/T8-y--02 feat/T7-x--02
  jq -cn --arg wt "$task_wt" '{ts: "2026-10-23T09:00:00Z", task: "T7", event: "opened", project: "site",
    path: "small", type: "feat", title: "x", branch: "feat/T7-x", base: "main", base_sha: "0000000", worktree: $wt}' \
    >>"$TEAM_HOME/ledger.jsonl"
  jq -cn --arg wt "$ticket_wt" '{ts: "2026-10-23T09:30:00Z", task: "T7", event: "worktree-added", project: "site",
    branch: "feat/T7-x--02", base: "feat/T7-x", base_sha: "0000000", worktree: $wt, ticket: "02"}' \
    >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'branches site')" "WARN branches site: feat/T8-y--02 (1 commit) on no origin branch; fix: push each (git -C ~/projects/site push -u origin <branch>) or delete it"

  # Once the ticket worktree is returned, its branch, left unintegrated, warns.
  jq -cn --arg wt "$ticket_wt" '{ts: "2026-10-23T10:00:00Z", task: "T7", event: "worktree-returned", project: "site",
    worktree: $wt, ticket: "02"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'branches site')" "WARN branches site: feat/T7-x--02 (1 commit), feat/T8-y--02 (1 commit) on no origin branch; fix: push each (git -C ~/projects/site push -u origin <branch>) or delete it"
}

@test "without a registry, or with a broken one, the projects line fails with team project's reason" {
  only_checks 200-projects.sh
  tools_at arch
  rm "$TEAM_HOME/projects.toml"
  # The whole doctor, since the assertions read every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  # reply-scan reads the registry for the real-data markers, so with none it refuses every reply.
  assert_contains "$(line_of 'guard hooks')" "FAIL guard hooks: on a harmless call (ls, a read of #assistant, a harmless reply, or a Read outside the session records), reply-scan exited 2 (\"team project: no registry at $TEAM_HOME/projects.toml\")"
  # The content scan line cannot read the projects' markers either.
  assert_equal "$(line_of 'content scan markers')" "FAIL content scan markers: no registry at $TEAM_HOME/projects.toml, so no project's real-data markers can be read and every post is refused; fix: the projects line's fix"
  assert_equal "$(unpassed | grep -v -e '^WARN memory' -e '^FAIL records' -e '^FAIL guard hooks' -e '^FAIL content scan markers' || true)" "FAIL projects: no registry at $TEAM_HOME/projects.toml; fix: fix what team project names (team project --check), then run team-doctor again"
  assert_contains "$(line_of records)" "FAIL records: no registry at $TEAM_HOME/projects.toml;"
  echo '[broken]' >"$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_contains "$(line_of projects)" "FAIL projects: $TEAM_HOME/projects.toml: broken: missing required key 'repo'"
}

# A stack block for <project>, with its primary checkout <path>: its wrapper, committed there,
# prints a config of one service per <mem_limit> (in bytes) and logs each call's directory, TH_DIR,
# COMPOSE_PROJECT_NAME, TH_PORTS, TH_WEB_PORT and arguments in $BATS_TEST_TMPDIR/compose-calls;
# it fails when $BATS_TEST_TMPDIR/<project>-config.fail exists. give_stack <project> <path>
# <mem_limit>...
give_stack() {
  local project=$1 path=$2 services
  services=$(printf '%s\n' "${@:3}" | jq -sc 'to_entries | map({key: "s\(.key)", value: {mem_limit: (.value | tostring)}}) | from_entries')
  mkdir -p "$path/scripts"
  cat >"$path/scripts/compose.sh" <<SCRIPT
#!/usr/bin/env bash
echo "\$PWD \$TH_DIR \$COMPOSE_PROJECT_NAME \$TH_PORTS \${TH_WEB_PORT-unset} \$*" >>"$BATS_TEST_TMPDIR/compose-calls"
echo "compose.sh: project=\$COMPOSE_PROJECT_NAME, ports=auto" >&2
if [[ -e "$BATS_TEST_TMPDIR/$project-config.fail" ]]; then echo "compose.sh: no docker-compose.yml in '\$TH_DIR'" >&2; exit 1; fi
jq -n --arg name "\$COMPOSE_PROJECT_NAME" '{name: \$name, services: $services}'
SCRIPT
  chmod +x "$path/scripts/compose.sh"
  git -C "${path:?}" add scripts/compose.sh
  git -C "${path:?}" commit -q -m "feat: add the stack's wrapper"
  git -C "${path:?}" update-ref refs/remotes/origin/main HEAD
  printf '\n[%s.stack]\ncompose = "scripts/compose.sh"\nseed = "scripts/seed.sh"\nlog_services = ["s0"]\n' "$project" \
    >>"$TEAM_HOME/projects.toml"
}

@test "with no registered project's stack block, the stack memory line says so and passes" {
  only_checks 205-stack-memory.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of 'stack memory')" "PASS stack memory: no registered project has a stack block"
}

@test "the stack memory line weighs each stack's mem_limits against full's budget with nothing else running, and names each it cannot weigh" {
  only_checks 205-stack-memory.sh
  tools_at arch
  # The doctor's reading: a 30.6 GiB machine, so full's budget with nothing else running is 26.6
  # GiB (all but reserve_gib's 4 GiB), and a Conventioner stack's 2.75 GiB fits.
  give_stack conventioner "$CONVENTIONER" 805306368 1073741824 1073741824
  give_stack site "$SITE" 536870912
  # The whole doctor, since the first assertion reads every line.
  COMPOSE_PROJECT_NAME=other TH_PORTS='' TH_WEB_PORT=5000 TEAM_DOCTOR_CHECKS='' run_bin -0 team-doctor
  assert_equal "$(unpassed)" ""
  assert_equal "$(line_of 'stack memory')" "PASS stack memory: with nothing else running, full's budget is 26.6 GiB of 30.6 GiB, which holds a stack of each project: conventioner's 2.8 GiB of mem_limits, site's 0.5 GiB"
  # The wrapper was asked for its config in the primary checkout, as a project of its own whose
  # ports Docker assigns, the caller's stack identity cleared.
  assert_equal "$(head -n 1 "$BATS_TEST_TMPDIR/compose-calls")" "$CONVENTIONER $CONVENTIONER team-doctor-conventioner auto unset config --format json"

  # A budget too small for a stack warns, never fails, naming the projects.
  echo '{"full_share": 0.05}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'stack memory')" "WARN stack memory: with nothing else running, full's budget is 1.5 GiB of 30.6 GiB, less than a stack of conventioner needs, so team-capacity never admits it: conventioner's 2.8 GiB of mem_limits; fix: Daniel raises full_share or lowers reserve_gib in ~/.config/agent-team/capacity.json, or gives this machine more memory"
  # With memory_gib set, that is the budget, and the fix names it.
  echo '{"base_cores": 10, "ceiling_cores": 12, "memory_gib": 2}' >"$HOME/.config/agent-team/capacity.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'stack memory')" "WARN stack memory: with nothing else running, full's budget is 2.0 GiB of 30.6 GiB, less than a stack of conventioner needs, so team-capacity never admits it: conventioner's 2.8 GiB of mem_limits; fix: Daniel raises memory_gib in ~/.config/agent-team/capacity.json"
  echo '{"base_cores": 10, "ceiling_cores": 12}' >"$HOME/.config/agent-team/capacity.json"

  # A wrapper whose config fails, or that is not there, leaves its project unweighed.
  touch "$BATS_TEST_TMPDIR/site-config.fail"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'stack memory')" "PASS stack memory: with nothing else running, full's budget is 26.6 GiB of 30.6 GiB, which holds a stack of each project: conventioner's 2.8 GiB of mem_limits; unknown for site, since scripts/compose.sh config --format json failed: compose.sh: no docker-compose.yml in '$SITE'"
  git -C "${CONVENTIONER:?}" rm -q scripts/compose.sh
  git -C "${CONVENTIONER:?}" commit -q -m "chore: drop the wrapper"
  git -C "${CONVENTIONER:?}" update-ref refs/remotes/origin/main HEAD
  run_bin -0 team-doctor
  assert_equal "$(line_of 'stack memory')" "PASS stack memory: unknown for conventioner, since its checkout has no scripts/compose.sh; unknown for site, since scripts/compose.sh config --format json failed: compose.sh: no docker-compose.yml in '$SITE'"

  # With no reading of the machine's load, nothing is weighed.
  rm "$HOME/.local/state/agent-team/capacity/readings.jsonl"
  run_bin team-doctor
  assert_equal "$(line_of 'stack memory')" "PASS stack memory: unknown, since there is no reading of the machine's load yet (the resources line)"
}

@test "the stack memory line warns on a stack.json team-stack refuses, and on stack_cap or memory_floor_gib left in it" {
  only_checks 205-stack-memory.sh
  tools_at arch
  give_stack conventioner "$CONVENTIONER" 805306368
  echo '{"memory_floor_gib": "1", "stack_caps": 2}' >"$HOME/.config/agent-team/stack.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'stack memory')" "WARN stack memory: ~/.config/agent-team/stack.json: memory_floor_gib must be a number of 0 or more, not \"1\"; stack_caps is not a setting (they are: stack_cap, memory_floor_gib, disk_floor_gb, wait_minutes, idle_minutes, gate_idle_minutes, heartbeat_sweep, heartbeat_janitor); fix: correct it as team-stack --help describes, since team-stack up refuses it too"
  echo '{"stack_cap": 6, "memory_floor_gib": 6, "wait_minutes": 15}' >"$HOME/.config/agent-team/stack.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'stack memory')" "WARN stack memory: ~/.config/agent-team/stack.json sets stack_cap and memory_floor_gib, which nothing reads since the level's budget admits a stack (team-capacity admit); fix: remove stack_cap and memory_floor_gib from ~/.config/agent-team/stack.json"
}

@test "a checkout and the team home named by another spelling of their paths pass as the directory they are (report F6)" {
  only_checks 080-team-home.sh 185-trust-team-home.sh 200-projects.sh
  tools_at arch
  local site home
  site=$(other_spelling "$SITE")
  sed -i "s#^path = \"projects/site\"#path = \"projects/${site##*/}\"#" "$TEAM_HOME/projects.toml"
  home=$(other_spelling "$TEAM_HOME")
  TEAM_HOME=$home run_bin -0 team-doctor
  assert_equal "$(line_of 'checkout site')" "PASS checkout site: ~/projects/${site##*/}, a primary checkout"
  assert_equal "$(line_of 'team home')" "PASS team home: $home, named by TEAM_HOME: a checkout of its own on dev, with an origin"

  # A team home that is a project's primary checkout is so however either is spelled.
  cp "$TEAM_HOME/projects.toml" "$SITE/"
  # With the secrets line, which fails there for want of machine/secrets.json.
  TEAM_HOME=$SITE TEAM_DOCTOR_CHECKS="$TEAM_DOCTOR_CHECKS 160-secrets.sh" run_bin -1 team-doctor
  assert_equal "$(line_of 'trust team home')" "PASS trust team home: not probed apart, since ~/projects/site is site's primary checkout, which the trust site line probes"

  # Still by identity: a worktree of another checkout is no primary checkout, however spelled.
  rm -rf "${SITE:?}"
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$SITE"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'checkout site')" "FAIL checkout site: ~/projects/${site##*/} is a worktree of ~/projects/Conventioner, not a primary checkout; fix: move it aside, then git clone https://github.com/owner/site.git ~/projects/${site##*/}"
}

# queue_on <repo> [method=<MERGE|SQUASH|REBASE>] [strict=true] [classic=true] [pin=<app id>]
# [build=<n>] [merge=<n>] [timeout=<minutes>] [checks=<context>[:<integration id>];...]: main of
# <repo> on GitHub with ruleset 9 (main), a merge queue of that method (MERGE) building at most
# build entries at once (2), merging at most merge (5), with that check timeout (120), beside the
# required checks named (test from GitHub Actions, each with no integration id when none is given)
# and, with pin, agent-review from that App; strict turns the ruleset's strict rule on, and classic
# leaves classic protection, requiring test, beside it.
queue_on() {
  local dir=$STUB_FIXTURES/github/$1 method=MERGE strict=false classic=false pin='' build=2 merge=5 timeout=120 checks='test:15368' setting
  for setting in "${@:2}"; do
    case $setting in
      method=*) method=${setting#*=} ;;
      strict=*) strict=${setting#*=} ;;
      classic=*) classic=${setting#*=} ;;
      pin=*) pin=${setting#*=} ;;
      build=*) build=${setting#*=} ;;
      merge=*) merge=${setting#*=} ;;
      timeout=*) timeout=${setting#*=} ;;
      checks=*) checks=${setting#*=} ;;
    esac
  done
  mkdir -p "$dir"
  jq -n --arg method "$method" --argjson strict "$strict" --arg pin "$pin" --arg checks "$checks" \
    --argjson build "$build" --argjson merge "$merge" --argjson timeout "$timeout" '[
    {type: "required_status_checks", ruleset_id: 9, parameters: {strict_required_status_checks_policy: $strict,
      required_status_checks: ([$checks | split(";")[] | capture("^(?<context>.*?)(:(?<id>[0-9]+))?$")
          | {context} + if .id == null then {} else {integration_id: (.id | tonumber)} end]
        + if $pin == "" then [] else [{context: "agent-review", integration_id: ($pin | tonumber)}] end)}},
    {type: "merge_queue", ruleset_id: 9, parameters: {merge_method: $method, grouping_strategy: "ALLGREEN",
      max_entries_to_build: $build, max_entries_to_merge: $merge, min_entries_to_merge: 1,
      min_entries_to_merge_wait_minutes: 0, check_response_timeout_minutes: $timeout}}]' >"$dir/rules.json"
  echo '{"id": 9, "name": "main", "enforcement": "active", "bypass_actors": []}' >"$dir/ruleset-9.json"
  jq -n --argjson classic "$classic" '{name: "main", protected: true, protection: {enabled: $classic,
    required_status_checks: {enforcement_level: (if $classic then "everyone" else "off" end),
      contexts: (if $classic then ["test"] else [] end), checks: (if $classic then [{context: "test", app_id: 15368}] else [] end)}}}' \
    >"$dir/branch.json"
}

# default_setup <repo> <configured|not-configured>: <repo>'s CodeQL default setup on GitHub, as
# repos/<repo>/code-scanning/default-setup answers.
default_setup() {
  mkdir -p "$STUB_FIXTURES/github/$1"
  jq -n --arg state "$2" '{state: $state, languages: (if $state == "configured" then ["actions", "python"] else [] end),
    query_suite: "default", updated_at: "2026-11-17T12:00:00Z", schedule: "weekly"}' >"$STUB_FIXTURES/github/$1/default-setup.json"
}

@test "the merge queue line passes saying no base has a queue, and names nothing of an unprotected base or a protected one with none" {
  only_checks 113-merge-queue.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: no registered project's base has a merge queue"
  # An unprotected base has no rules to read: only its branch is asked for.
  assert_equal "$(stub_calls gh | jq -c .)" '["api","repos/Chan-Software-Services/Conventioner/branches/main"]
["api","repos/owner/site/branches/main"]'
  # Classic protection with its strict rule on, and no queue: none of the line's business.
  mkdir -p "$STUB_FIXTURES/github/owner/site"
  echo '{"name": "main", "protected": true, "protection": {"enabled": true, "required_status_checks":
    {"enforcement_level": "everyone", "strict": true, "contexts": ["test"], "checks": [{"context": "test", "app_id": 15368}]}}}' \
    >"$STUB_FIXTURES/github/owner/site/branch.json"
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: no registered project's base has a merge queue"
}

@test "the merge queue line passes naming each project whose base has a queue, the team's own with the App's pin" {
  only_checks 113-merge-queue.sh
  tools_at arch
  queue_on owner/site build=1 merge=3 timeout=90
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: site (main on owner/site: merge, build 1, merge 3, timeout 90 min): each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  # The team's own project with the App off needs no pin; with it on, the pin is named.
  register agent-team Chan-Software-Services/agent-team direct-pr git
  queue_on Chan-Software-Services/agent-team
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: site (main on owner/site: merge, build 1, merge 3, timeout 90 min), agent-team (main on Chan-Software-Services/agent-team: merge, build 2, merge 5, timeout 120 min): each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  review_app_on
  queue_on Chan-Software-Services/agent-team pin=123456
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: site (main on owner/site: merge, build 1, merge 3, timeout 90 min), agent-team (main on Chan-Software-Services/agent-team: merge, build 2, merge 5, timeout 120 min, agent-review pinned to the reviewer App 123456): each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  # A registry still naming a moved repo's old owner reads the repo where it is now, never
  # through GitHub's redirect of the old name.
  sed -i 's#^repo = "Chan-Software-Services/agent-team"#repo = "chanjdaniel/agent-team"#' "$TEAM_HOME/projects.toml"
  : >"$STUB_CALLS/gh.log"
  run_bin -0 team-doctor
  assert_contains "$output" "agent-team (main on Chan-Software-Services/agent-team: merge, build 2, merge 5, timeout 120 min, agent-review pinned to the reviewer App 123456)"
  assert_equal "$(stub_calls gh | jq -r '.[1]' | grep -c chanjdaniel || true)" 0
}

@test "the merge queue line reads each base's rules on the owner login, whatever GitHub login the doctor's session names" {
  only_checks 113-merge-queue.sh
  tools_at arch
  # A required Analyze check has the default setup read too, on the same login.
  queue_on owner/site 'checks=test:15368;Analyze (actions):15368'
  # The stub gh logs the three login variables of each call before it answers.
  { printf '%s\n' 'printf "GH_CONFIG_DIR=<%s> GH_TOKEN=<%s> GITHUB_TOKEN=<%s>\n" "${GH_CONFIG_DIR-unset}" "${GH_TOKEN-unset}" "${GITHUB_TOKEN-unset}" >>"$STUB_CALLS/gh.env"'
    cat "$STUB_FIXTURES/gh.sh"; } >"$STUB_FIXTURES/gh.sh.new"
  mv "$STUB_FIXTURES/gh.sh.new" "$STUB_FIXTURES/gh.sh"
  GH_CONFIG_DIR=$HOME/.config/agent-team/gh-worker GH_TOKEN=fixture-session-token GITHUB_TOKEN=fixture-session-token \
    run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: site (main on owner/site: merge, build 2, merge 5, timeout 120 min): each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  assert_equal "$(sort -u "$STUB_CALLS/gh.env")" "GH_CONFIG_DIR=<unset> GH_TOKEN=<unset> GITHUB_TOKEN=<unset>"
  assert_equal "$(stub_calls gh | jq -r 'select(.[1] | endswith("/default-setup")) | .[1]')" "repos/owner/site/code-scanning/default-setup"
}

@test "the merge queue line fails on a queue whose merge method is not the registry's, a strict rule, or classic protection beside it, the first of them" {
  only_checks 113-merge-queue.sh
  tools_at arch
  local step="Daniel takes step 6 of sops/merging.md on owner/site,"
  queue_on owner/site method=SQUASH strict=true classic=true
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on owner/site merges with squash, not merge, the registry's merge_method; fix: $step the queue's merge method MERGE in main's ruleset"
  # A registry that squashes takes the same queue, whose next problem is the strict rule.
  sed -i '/^\[site\]$/,/^\[site.pool\]$/s/^merge_method = "merge"$/merge_method = "squash"/' "$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on owner/site stands beside a strict rule, which holds each PR until its branch is up to date with main; fix: $step the strict rule off in main's ruleset, and its classic protection removed"
  queue_on owner/site method=SQUASH classic=true
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on owner/site stands beside main's classic protection, which the ruleset replaces; fix: $step main's classic protection removed"
  queue_on owner/site method=SQUASH
  run_bin -0 team-doctor
}

@test "the merge queue line fails for the team's own project with the App on and no agent-review pinned to it, and names each project's problem" {
  only_checks 113-merge-queue.sh
  tools_at arch
  register agent-team Chan-Software-Services/agent-team direct-pr git
  review_app_on
  local reason="main's merge queue on Chan-Software-Services/agent-team stands beside required checks without agent-review from the reviewer App 123456, so GitHub does not hold its check"
  local fix="Daniel takes step 6 of sops/merging.md on Chan-Software-Services/agent-team, agent-review pinned to App 123456 in main's required checks"
  queue_on Chan-Software-Services/agent-team
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
  # agent-review from another App is no pin, and another project needs none.
  queue_on Chan-Software-Services/agent-team pin=999
  queue_on Chan-Software-Services/Conventioner
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
  # Each project's first problem, in the registry's order.
  queue_on Chan-Software-Services/Conventioner strict=true
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on Chan-Software-Services/Conventioner stands beside a strict rule, which holds each PR until its branch is up to date with main; $reason; fix: Daniel takes step 6 of sops/merging.md on Chan-Software-Services/Conventioner, the strict rule off in main's ruleset, and its classic protection removed; $fix"
}

@test "the merge queue line fails for the team's own project when its base has no queue, whether protected or not and the App on or off, and names no other project's" {
  only_checks 113-merge-queue.sh
  tools_at arch
  register agent-team Chan-Software-Services/agent-team direct-pr git
  local repo=Chan-Software-Services/agent-team rules
  local reason="main on $repo, the team's own base, has no merge queue, so nothing runs every test before a merge, which CI does only on the queue's trial commit"
  local fix="Daniel takes step 6 of sops/merging.md on $repo, the merge queue set in main's ruleset"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
  # It is judged by the branch alone, the one read an unprotected base has.
  assert_equal "$(stub_calls gh | jq -c .)" '["api","repos/Chan-Software-Services/Conventioner/branches/main"]
["api","repos/owner/site/branches/main"]
["api","repos/Chan-Software-Services/agent-team/branches/main"]'
  # The queue's rule out of a ruleset that still requires its checks, the App on, beside another
  # project's queue.
  review_app_on
  queue_on owner/site
  queue_on "$repo" pin=123456
  rules=$(jq 'map(select(.type != "merge_queue"))' "$STUB_FIXTURES/github/$repo/rules.json")
  printf '%s\n' "$rules" >"$STUB_FIXTURES/github/$repo/rules.json"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
}

@test "the merge queue line fails for the team's own project when its queue does not require each of the registry's required_checks, naming those missing before any other problem" {
  only_checks 113-merge-queue.sh
  tools_at arch
  register agent-team Chan-Software-Services/agent-team direct-pr git
  # Another project's required_checks are not held to its queue's rules.
  sed -i 's/^required_checks = .*/required_checks = ["test", "rust", "data"]/' "$TEAM_HOME/projects.toml"
  queue_on owner/site
  local repo=Chan-Software-Services/agent-team
  local fail="FAIL merge queue: main's merge queue on $repo does not require"
  local fix="fix: Daniel takes step 6 of sops/merging.md on $repo,"
  queue_on "$repo" 'checks=test:15368;rust:15368'
  run_bin -1 team-doctor
  assert_equal "$output" "$fail data of the registry's required_checks, so GitHub does not hold a trial commit to them all; $fix data required in main's ruleset"
  # Each missing check is named, before the strict rule and the App's missing pin.
  review_app_on
  queue_on "$repo" strict=true
  run_bin -1 team-doctor
  assert_equal "$output" "$fail rust, data of the registry's required_checks, so GitHub does not hold a trial commit to them all; $fix rust, data required in main's ruleset"
  # A base requiring every one passes, though it requires more, and nothing more is read of GitHub.
  queue_on "$repo" 'checks=data;rust:15368;shellcheck;test:15368' pin=123456
  : >"$STUB_CALLS/gh.log"
  run_bin -0 team-doctor
  assert_contains "$output" "agent-team (main on $repo: merge, build 2, merge 5, timeout 120 min, agent-review pinned to the reviewer App 123456)"
  assert_equal "$(stub_calls gh | jq -r '.[1]' | grep "$repo")" "repos/$repo/branches/main
repos/$repo/rules/branches/main
repos/$repo/rulesets/9"
}

@test "the merge queue line requires the App's pin on a listed project's queued base, with step 3 of the listed projects' steps, and judges an unlisted one as before" {
  only_checks 113-merge-queue.sh
  tools_at arch
  review_app_on
  review_app_lists Chan-Software-Services/Conventioner
  local reason="main's merge queue on Chan-Software-Services/Conventioner stands beside required checks without agent-review from the reviewer App 123456, so GitHub does not hold its check"
  local fix="Daniel pins agent-review to App 123456 in main's required checks on Chan-Software-Services/Conventioner, step 3 of sops/merging.md's \"Other projects behind the reviewer App\""
  local tail="each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  queue_on Chan-Software-Services/Conventioner
  queue_on owner/site
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
  queue_on Chan-Software-Services/Conventioner pin=999
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
  queue_on Chan-Software-Services/Conventioner pin=123456
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: conventioner (main on Chan-Software-Services/Conventioner: merge, build 2, merge 5, timeout 120 min, agent-review pinned to the reviewer App 123456), site (main on owner/site: merge, build 2, merge 5, timeout 120 min): $tail"
  # Its other problems keep step 6's fix.
  queue_on Chan-Software-Services/Conventioner pin=123456 strict=true
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on Chan-Software-Services/Conventioner stands beside a strict rule, which holds each PR until its branch is up to date with main; fix: Daniel takes step 6 of sops/merging.md on Chan-Software-Services/Conventioner, the strict rule off in main's ruleset, and its classic protection removed"
  # Unlisted, or with the App off, it needs no pin and none is named.
  queue_on Chan-Software-Services/Conventioner
  review_app_lists owner/elsewhere
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: conventioner (main on Chan-Software-Services/Conventioner: merge, build 2, merge 5, timeout 120 min), site (main on owner/site: merge, build 2, merge 5, timeout 120 min): $tail"
  review_app_lists Chan-Software-Services/Conventioner
  review_app_off
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: conventioner (main on Chan-Software-Services/Conventioner: merge, build 2, merge 5, timeout 120 min), site (main on owner/site: merge, build 2, merge 5, timeout 120 min): $tail"
}

@test "the merge queue line reads nothing while bin/lib/review-app-repos is malformed and the App on, which the review app line says" {
  only_checks 113-merge-queue.sh
  tools_at arch
  queue_on Chan-Software-Services/Conventioner
  review_app_on
  review_app_lists 'not a repository'
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: not read, since bin/lib/review-app-repos cannot be read, which the review app line says"
  assert_equal "$(stub_calls gh)" ""
}

@test "the merge queue line fails on a queue requiring the roll-up CodeQL from GitHub Advanced Security or no integration, after the classic problems and before the App's pin" {
  only_checks 113-merge-queue.sh
  tools_at arch
  local reason="main's merge queue on owner/site requires the code scanning roll-up CodeQL, which GitHub posts only on a pull request, never on a trial commit"
  local fix="Daniel takes step 6 of sops/merging.md on owner/site, the CodeQL workflow's Analyze (<language>) checks required in its place, and a code_scanning rule, in main's ruleset"
  queue_on owner/site 'checks=test:15368;CodeQL:57789'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
  # A context with no integration id is met by GitHub Advanced Security's roll-up too.
  queue_on owner/site 'checks=test:15368;CodeQL'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: $reason; fix: $fix"
  # A check named CodeQL from another App, a workflow's own job, is not the roll-up.
  queue_on owner/site 'checks=test:15368;CodeQL:15368'
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: site (main on owner/site: merge, build 2, merge 5, timeout 120 min): each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  # Classic protection beside the queue is named first.
  queue_on owner/site 'checks=test:15368;CodeQL:57789' classic=true
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on owner/site stands beside main's classic protection, which the ruleset replaces; fix: Daniel takes step 6 of sops/merging.md on owner/site, main's classic protection removed"
  # And the roll-up before the team's own missing pin.
  register agent-team Chan-Software-Services/agent-team direct-pr git
  review_app_on
  queue_on owner/site
  queue_on Chan-Software-Services/agent-team 'checks=test:15368;CodeQL:57789'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on Chan-Software-Services/agent-team requires the code scanning roll-up CodeQL, which GitHub posts only on a pull request, never on a trial commit; fix: Daniel takes step 6 of sops/merging.md on Chan-Software-Services/agent-team, the CodeQL workflow's Analyze (<language>) checks required in its place, and a code_scanning rule, in main's ruleset"
}

@test "the merge queue line fails on a queue requiring Analyze checks while CodeQL's default setup is configured, read only for such a base" {
  only_checks 113-merge-queue.sh
  tools_at arch
  local pass="PASS merge queue: site (main on owner/site: merge, build 2, merge 5, timeout 120 min): each queue merges with the registry's merge_method, with no strict rule and no classic protection beside it"
  # A base requiring no Analyze check has no default setup read, configured or not.
  queue_on owner/site
  default_setup owner/site configured
  run_bin -0 team-doctor
  assert_equal "$output" "$pass"
  assert_equal "$(stub_calls gh | jq -r '.[1]' | grep -c default-setup || true)" 0
  # Nor has a base with no queue, though it requires one.
  queue_on Chan-Software-Services/Conventioner 'checks=Analyze (python):15368'
  jq 'map(select(.type != "merge_queue"))' "$STUB_FIXTURES/github/Chan-Software-Services/Conventioner/rules.json" >"$BATS_TEST_TMPDIR/rules.json"
  mv "$BATS_TEST_TMPDIR/rules.json" "$STUB_FIXTURES/github/Chan-Software-Services/Conventioner/rules.json"
  default_setup Chan-Software-Services/Conventioner configured
  run_bin -0 team-doctor
  assert_equal "$output" "$pass"
  assert_equal "$(stub_calls gh | jq -r '.[1]' | grep -c default-setup || true)" 0

  # A base requiring them, with the default setup configured, fails naming each.
  queue_on owner/site 'checks=test:15368;Analyze (python):15368;Analyze (actions):15368'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on owner/site requires Analyze (actions), Analyze (python) while CodeQL's default setup is configured, which runs nothing on a trial commit and refuses the workflow's uploads; fix: Daniel takes step 6 of sops/merging.md on owner/site, CodeQL's default setup turned off on owner/site"
  # With it off, the base passes.
  default_setup owner/site not-configured
  run_bin -0 team-doctor
  assert_equal "$output" "$pass"
  # The roll-up is named before it, and it before the team's own missing pin.
  default_setup owner/site configured
  queue_on owner/site 'checks=Analyze (actions):15368;CodeQL:57789'
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on owner/site requires the code scanning roll-up CodeQL, which GitHub posts only on a pull request, never on a trial commit; fix: Daniel takes step 6 of sops/merging.md on owner/site, the CodeQL workflow's Analyze (<language>) checks required in its place, and a code_scanning rule, in main's ruleset"
  queue_on owner/site
  register agent-team Chan-Software-Services/agent-team direct-pr git
  review_app_on
  queue_on Chan-Software-Services/agent-team 'checks=Analyze (actions):15368'
  default_setup Chan-Software-Services/agent-team configured
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's merge queue on Chan-Software-Services/agent-team requires Analyze (actions) while CodeQL's default setup is configured, which runs nothing on a trial commit and refuses the workflow's uploads; fix: Daniel takes step 6 of sops/merging.md on Chan-Software-Services/agent-team, CodeQL's default setup turned off on Chan-Software-Services/agent-team"

  # A default setup GitHub cannot read is the base's cannot-be-read failure.
  echo "HTTP 403: Resource not accessible by integration" >"$STUB_FIXTURES/github/Chan-Software-Services/agent-team/default-setup.err"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: Chan-Software-Services/agent-team's CodeQL default setup cannot be read from GitHub: gh api repos/Chan-Software-Services/agent-team/code-scanning/default-setup: HTTP 403: Resource not accessible by integration; fix: the github login line's fix, then run team-doctor again"
}

@test "the merge queue line fails on a base GitHub cannot read, and reads nothing while the registry is refused" {
  only_checks 113-merge-queue.sh
  tools_at arch
  mkdir -p "$STUB_FIXTURES/github/owner/site"
  echo "HTTP 404: Branch not found" >"$STUB_FIXTURES/github/owner/site/branch.err"
  run_bin -1 team-doctor
  assert_equal "$output" "FAIL merge queue: main's rules on owner/site cannot be read from GitHub: gh api repos/owner/site/branches/main: HTTP 404: Branch not found; fix: the github login line's fix, then run team-doctor again"
  local calls
  calls=$(wc -l <"$STUB_CALLS/gh.log")
  echo 'nonsense = [' >>"$TEAM_HOME/projects.toml"
  run_bin -0 team-doctor
  assert_equal "$output" "PASS merge queue: not read, since the registry or bin/lib/review-app cannot be read, which the projects and review app lines say"
  assert_equal "$(wc -l <"$STUB_CALLS/gh.log")" "$calls"
}
