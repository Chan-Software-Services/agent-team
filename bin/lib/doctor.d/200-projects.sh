# per project   For each project of projects.toml (`projects` fails when team project refuses
#               the registry), the lines below with the project's name after the check's;
#               a missing checkout is its one line:
#   checkout    The primary checkout at its registry path: a git checkout of its own, not a
#               worktree of another; missing, the fix is the clone.
#   origin      Exactly https://github.com/<repo>.git, the URL the bootstrap clones from; for a
#               treehouse project, whose pool treehouse names from it, the fix of an origin that
#               names a moved repository (bin/lib/repo-moves.json) is the pool move
#               (sops/portability.md, A repository that moves owner), never a bare set-url,
#               which would send the next lease to a new, empty pool; an origin already on
#               the new owner of a repository the registry still names by its old one is right,
#               and the fix is the registry edit (team project --check).
#   task dir    git ignores the task directory, as team-open requires.
#   gate        no-mistakes projects only: `no-mistakes status` in the checkout shows a gate.
#   slots       treehouse pools only: every slot is in the pool treehouse names from origin,
#               <checkout's folder name>-<the first 3 bytes of the SHA-256 of origin's URL,
#               in hex>, so the registry's slots hold on any machine with that origin. Then
#               each slot of that pool (the registry's, each other numbered slot in their
#               folder, and each numbered folder there) is a worktree of the checkout or
#               missing (treehouse makes it); warns on one the checkout's record names whose
#               .git exists but does not name the git directory that record gives, with how
#               to restore it by hand; the reason shows what the file names with each control
#               character and ";" replaced by "?", and the fix holds none of its text; on one
#               that is a worktree of another clone (a clone with the same folder name and
#               origin shares the pool, and treehouse leases its slots only to it), naming it
#               and how many slots are the team's, with git -C <clone> worktree remove <slot>
#               as Daniel's fix; on an empty folder, which treehouse numbers new slots past,
#               with its rmdir; and on a folder holding no worktree, a slot the record names
#               whose folder is not empty but has no .git among them ("holds no git worktree").
#   leases      treehouse pools only: `treehouse status --json` in the checkout; warns naming
#               each slot of the pool leased to a closed task, to an open task whose worktree in
#               the project is not that slot (a lease a failed team-open left), or to a holder
#               that is no task of the ledger (another clone's agent, say), with the return
#               command for Daniel to run in their own terminal, which asks before discarding
#               changes; for a slot whose task directory is not empty, it names that directory
#               and the fix first copies it into the records' tasks/leftover/<project>-<slot>/,
#               whatever the holder, which no archive of a task shares and no checkpoint or
#               close mirror deletes from, leaving out what team-close leaves out
#               (archive_left_out), then clears it, so the slot is clean for the next load
#               check; every path in a fix is quoted for Daniel's shell; warns when treehouse
#               does not answer.
#   trust       `claude --bg --name team-doctor-trust-<project>` with no prompt and Remote
#               Control off in the checkout fails on "Workspace not trusted"; the probe session
#               (by the id it printed, and any session of that name) is stopped and removed
#               either way, and one left behind turns a pass into a warning.
#   branches    Warns on each local branch with commits on no origin branch (no upstream and
#               never pushed, or ahead of what was pushed; a checkpoint's wip/<project>/T<n>
#               on the team home's origin is no branch), with their count; an open ticket
#               worktree's branch is left out, pushed or not (its builder pushes it only for
#               CI's run, on a project with branch_ci, and no stow or resume reads it on origin).
#   changes     Warns while the primary checkout has changes to tracked files or untracked files,
#               naming at most 10 paths of each kind and counting the rest ("and <n> more").
# shellcheck shell=bash
# shellcheck disable=SC2154 # err, the doctor's

# team project refuses a missing or broken registry itself, the first problem first.

# The slots line of <project>, whose registered slots <slot>... are all in the treehouse pool <pool>
# of the checkout <path>: each slot of the pool (pool_slots) and each other numbered folder beside
# them, by number. A slot that is a worktree of the checkout, as the checkout's record says
# (worktree_git_dir), whose .git file names the git directory that record gives
# (worktree_git_mismatch), or missing (treehouse makes it), is the team's; a slot the record names
# whose .git exists but whose file does not warns with what that file is, as worktree_git_mismatch
# words it, and how to restore it; one the record names whose folder is not empty but has no .git
# gets "holds no git worktree" like any such folder; one that is a worktree of another clone, which
# treehouse leases only to that clone, warns, with how many are the team's; so does an empty folder,
# which treehouse numbers new slots past.
check_slot_owners() {
  local project=$1 path=$2 pool=$3 slot n dir mine common clone line ours=0 all=0 found=() others='' rest='' reason fix
  mine=$(git -C "$path" rev-parse --path-format=absolute --git-common-dir)
  mapfile -t found < <(pool_slots treehouse "$path" "${@:4}")
  for slot in "${@:4}"; do
    for dir in "${slot%/*/*}"/*/; do
      dir=${dir%/}
      [[ -d $dir && ${dir##*/} =~ ^[0-9]+$ ]] || continue
      pool_slot "$dir/${slot##*/}" "${found[@]}" >/dev/null || found+=("$dir/${slot##*/}")
    done
  done
  # One "<n> TAB <reason> TAB <fix>" line per problem: another clone's slots in others, the rest
  # in rest.
  for slot in "${found[@]}"; do
    dir=${slot%/*} n=${dir##*/}
    if [[ -e $slot/.git ]] && worktree_git_dir "$slot" "$project" && same_path "$WORKTREE_ROOT" "$slot"; then
      all=$((all + 1))
      worktree_git_mismatch "$slot" "$project" || true
      if [[ -z $WORKTREE_GIT_MISMATCH ]]; then
        ours=$((ours + 1))
        continue
      fi
      line=$WORKTREE_ROOT/.git
      fix="restore $line by hand once you know why it changed: move it aside and write the one line \"gitdir: $WORKTREE_GIT_DIR\" to it"
      rest+="$n"$'\t'"slot $n: $line $WORKTREE_GIT_MISMATCH, not its git directory $WORKTREE_GIT_DIR"$'\t'"$fix"$'\n'
    elif [[ -e $slot/.git ]] && common=$(git -C "$slot" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
      all=$((all + 1))
      if same_path "$common" "$mine"; then
        ours=$((ours + 1))
        continue
      fi
      clone=$common
      [[ ${common##*/} != .git ]] || clone=${common%/*}
      others+="$n"$'\t'"slot $n is a worktree of $(tilde "$clone")"$'\t'"git -C $(tilde "$clone") worktree remove $(tilde "$slot")"$'\n'
    elif [[ -d $slot && -z $(ls -A "$slot") ]]; then
      fix="rmdir $(tilde "$slot")"
      [[ -n $(find "$dir" -mindepth 1 -maxdepth 1 ! -samefile "$slot" -print -quit) ]] || fix+=" $(tilde "$dir")"
      rest+="$n"$'\t'"slot $n is an empty folder, so treehouse numbers new slots past it"$'\t'"$fix"$'\n'
    elif [[ -e $slot || (-d $dir && -n $(ls -A "$dir")) ]]; then
      [[ -e $slot ]] || slot=$dir
      rest+="$n"$'\t'"slot $n holds no git worktree"$'\t'"Daniel looks at $(tilde "$slot") and moves it aside"$'\n'
    elif [[ -d $dir ]]; then
      rest+="$n"$'\t'"slot $n is an empty folder, so treehouse numbers new slots past it"$'\t'"rmdir $(tilde "$dir")"$'\n'
    else
      # Missing: treehouse makes it for this checkout.
      all=$((all + 1)) ours=$((ours + 1))
    fi
  done
  if [[ -z $others$rest ]]; then
    report "slots $project" PASS "every slot is in the pool $pool, as treehouse names it from origin"
    return
  fi
  others=$(sort -t$'\t' -k1,1n <<<"${others%$'\n'}") rest=$(sort -t$'\t' -k1,1n <<<"${rest%$'\n'}")
  reason=$(cut -f2 <<<"$others" | paste -sd ';' | sed 's/;/; /g')
  fix=$(cut -f3 <<<"$others" | paste -sd ';' | sed 's/;/; /g')
  if [[ -n $others ]]; then
    reason+=", so $ours of $all slots are the team's"
    fix="Daniel's, once nothing in it is needed by that clone: $fix"
  fi
  if [[ -n $rest ]]; then
    reason+="${reason:+; }$(cut -f2 <<<"$rest" | paste -sd ';' | sed 's/;/; /g')"
    fix+="${fix:+; }$(cut -f3 <<<"$rest" | paste -sd ';' | sed 's/;/; /g')"
  fi
  report "slots $project" WARN "$reason" "$fix"
}

# A path as Daniel's shell reads it back as that one word: under $HOME as ~/ and the rest quoted,
# so ~ still expands, else the whole path quoted: shell_path <path>
shell_path() {
  # shellcheck disable=SC2088 # the ~ is printed for Daniel's shell to expand
  if [[ $1 == "$HOME"/* ]]; then printf '~/%q' "${1#"$HOME"/}"; else printf '%q' "$1"; fi
}

# The leases line of <project>, whose treehouse pool is that of the checkout <path>, returned
# through <return>, whose task directory in a slot is <task_dir>.
check_leases() {
  local project=$1 path=$2 return_cmd=$3 task_dir=$4 shown leases problems count fix entry wt open=() ledger=$TEAM_HOME/ledger.jsonl
  local message slot dest held_in left rule excludes names reasons=() fixes=()
  shown=$(tilde "$path")
  # No ledger is the records line's FAIL; here it holds no task.
  [[ -f $ledger ]] || ledger=/dev/null
  if ! leases=$(pool_status "$path"); then
    report "leases $project" WARN "\`treehouse status --json\` in $shown did not answer" "the tool treehouse line's fix"
    return
  fi
  count=$(jq -s 'map(select(.holder != "")) | length' <<<"$leases")
  # Each slot that is an open worktree of the project, spelled as the ledger spells it, since the
  # comparison below is by text and the two may spell one directory otherwise (same_path).
  mapfile -t open < <(ledger_jq 'ledger_events as $events
    | open_worktrees($events | open_task_events | .[]; $home) | select(.project == $project) | .worktree' \
    -nRr --arg project "$project" "$ledger")
  leases=$(while IFS= read -r entry; do
    for wt in "${open[@]}"; do
      if same_path "$wt" "$(jq -r .path <<<"$entry")"; then entry=$(jq -c --arg wt "$wt" '.path = $wt' <<<"$entry") && break; fi
    done
    echo "$entry"
  done <<<"$leases")
  problems=$(ledger_jq 'ledger_events as $events | ($events | by_task) as $tasks
    | [open_worktrees($events | open_task_events | .[]; $home) | select(.project == $project)] as $open
    | $leases[] | select(.holder != "") | . as $slot
    | (.holder | capture("^(?<task>T[1-9][0-9]*)(--(?<ticket>[0-9]{2}))?$") // {task: ., ticket: null}) as $by
    | ($tasks[$by.task] // null) as $held
    | (.path | if startswith($home + "/") then "~" + .[($home | length):] else . end) as $shown
    | if $held == null then "\($shown) is leased to \(.holder), no task of the ledger"
      elif ($held | is_open | not) then "\($shown) is leased to \(.holder), which is closed"
      elif any($open[]; .task == $by.task and .ticket == $by.ticket and .worktree == $slot.path) | not then
        "\($shown) is leased to \(.holder), whose worktree in \($project) is not there"
      else empty end
    | [., $slot.path, "tasks/leftover/\($project)-\($slot.path | split("/") | .[-2])"] | @tsv' -nRr --arg project "$project" --argjson leases "$(jq -s . <<<"$leases")" \
    "$ledger")
  if [[ -z $problems ]]; then
    if ((count == 0)); then
      report "leases $project" PASS "no slot of the pool is leased"
    else
      report "leases $project" PASS "every leased slot ($count) is an open task's worktree here"
    fi
    return
  fi
  # A slot that holds files in its task directory is not clean for the next load check, which a
  # bare return leaves: the fix copies them into the records first, under tasks/leftover/, which no
  # checkpoint or close mirror deletes from and no archive of a task shares (less
  # archive_left_out, as team-close leaves them out), then clears the directory, each step only
  # when the one before it succeeded, then returns the slot.
  while IFS=$'\t' read -r message slot dest; do
    held_in=$slot/$task_dir fix=''
    if [[ -n $(find "$held_in" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) ]]; then
      excludes=''
      while IFS=$'\t' read -r -d '' _ left; do
        IFS= read -r -d '' rule < <(rsync_rule "$left")
        excludes+=" --exclude=$(printf '%q' "$rule")"
      done < <(archive_left_out "$held_in")
      names=$(find "$held_in" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | paste -sd ' ')
      message+=", and its task directory $(tilde "$held_in") is not empty ($names)"
      fix="mkdir -p $(shell_path "$TEAM_HOME/$dest") && rsync -a --backup --suffix=.before-return$excludes $(shell_path "$held_in")/ $(shell_path "$TEAM_HOME/$dest")/ && find $(shell_path "$held_in") -mindepth 1 -delete && "
    fi
    reasons+=("$message")
    fixes+=("cd $(shell_path "$path") && $fix$(shell_path "$return_cmd") $(shell_path "$slot")")
  done <<<"$problems"
  fix=$(printf '%s; ' "${fixes[@]}")
  report "leases $project" WARN "$(printf '%s; ' "${reasons[@]}" | sed 's/; $//')" \
    "once nothing in it is needed, Daniel returns each in their own terminal, which asks before discarding changes: ${fix%; }"
}

# The paths on stdin, one per line, as one kind of the changes line: "<kind>: <paths>", the
# first 10 named and the rest counted (" and <n> more"), nothing when there is none:
# capped_paths <kind>
capped_paths() {
  local paths=() IFS=" "
  mapfile -t paths
  ((${#paths[@]} > 0)) || return 0
  printf '%s: %s' "$1" "${paths[*]:0:10}"
  ((${#paths[@]} <= 10)) || printf ' and %d more' $((${#paths[@]} - 10))
  echo
}

# The lines of the registered project <name> (see the header).
check_project() {
  local project=$1 facts path shown repo url top common origin task_dir delivery provider return_cmd exclude out rc pool slot moved on
  local wrong=() registered=() unpushed=() found=() fields=() branch count ticket_branches ledger
  project_registry "$project"
  facts=$registry_reply
  mapfile -d '' -t fields < <(jq --raw-output0 '.path, .repo, .task_dir, .delivery, .pool.provider, .pool.return' <<<"$facts")
  path=${fields[0]} repo=${fields[1]} task_dir=${fields[2]} delivery=${fields[3]} provider=${fields[4]} return_cmd=${fields[5]}
  shown=$(tilde "$path") url=https://github.com/$repo.git

  # checkout
  if [[ ! -e $path ]]; then
    report "checkout $project" FAIL "$shown is missing" "git clone $url $shown"
    return
  fi
  top=$(git -C "$path" rev-parse --show-toplevel 2>/dev/null) || top=''
  if ! same_path "$top" "$path"; then
    report "checkout $project" FAIL "$shown is not a git checkout" "move it aside, then git clone $url $shown"
    return
  fi
  common=$(git -C "$path" rev-parse --path-format=absolute --git-common-dir)
  if ! same_path "$common" "$(git -C "$path" rev-parse --absolute-git-dir)"; then
    report "checkout $project" FAIL "$shown is a worktree of $(tilde "$(dirname "$(realpath -m -- "$common")")"), not a primary checkout" \
      "move it aside, then git clone $url $shown"
    return
  fi
  report "checkout $project" PASS "$shown, a primary checkout"

  # origin
  origin=$(git -C "$path" remote get-url origin 2>/dev/null) || origin=''
  if [[ $origin == "$url" ]]; then
    report "origin $project" PASS "$url"
  elif [[ -z $origin ]]; then
    report "origin $project" FAIL "no remote origin" "git -C $shown remote add origin $url"
  elif moved=$(moved_origin "$url") && on=$(origin_repo "$origin") && [[ -n $moved && ${on,,} == "${moved,,}" && -z $(moved_origin "$origin") ]]; then
    # The origin already followed the move, and the registry has yet to: a set-url would put it
    # back on the old owner.
    report "origin $project" FAIL "origin is $origin, on $moved, where the registry's $repo moved (bin/lib/repo-moves.json)" \
      "set $project's repo = \"$moved\" in projects.toml, as team project --check names it, and leave the origin as it is"
  elif [[ $provider == treehouse && -n $(moved_origin "$origin") ]]; then
    report "origin $project" FAIL "origin is $origin, not $url" "$(pool_move_fix "$project" "$repo")"
  else
    report "origin $project" FAIL "origin is $origin, not $url" "git -C $shown remote set-url origin $url"
  fi

  # task dir: with its trailing slash, so a pattern for folders only matches one not made yet.
  if git -C "$path" check-ignore -q -- "$task_dir/"; then
    report "task dir $project" PASS "git ignores $task_dir/"
  else
    exclude=$(git -C "$path" rev-parse --path-format=absolute --git-path info/exclude)
    report "task dir $project" FAIL "git does not ignore $task_dir/" "echo /$task_dir/ >> $(tilde "$exclude")"
  fi

  # gate
  if [[ $delivery == no-mistakes ]]; then
    rc=0
    out=$(cd "$path" && bounded 30 no-mistakes status 2>&1 </dev/null) || rc=$?
    if ((rc == 127)); then
      report "gate $project" FAIL "no-mistakes is not installed" "the tool no-mistakes line's fix, then cd $shown && no-mistakes init"
    elif grep -qE '^[[:space:]]*gate:[[:space:]]' <<<"$out"; then
      report "gate $project" PASS "no-mistakes has a gate for it"
    elif [[ $out == *"not initialized"* ]]; then
      report "gate $project" FAIL "no-mistakes has no gate for $shown" "cd $shown && no-mistakes init"
    else
      report "gate $project" FAIL "\`no-mistakes status\` printed no gate: $(grep -m1 . <<<"$out" || echo "exit $rc")" \
        "cd $shown && no-mistakes init"
    fi
  fi

  # slots: a treehouse slot is <root>/<pool>/<n>/<folder>.
  if [[ $provider == treehouse ]]; then
    if [[ -z $origin ]]; then
      report "slots $project" FAIL "unknown, since treehouse names the pool from origin, which is missing" "the origin line's fix"
    else
      pool=$(pool_name "$path" "$origin")
      mapfile -t registered < <(jq -r '.pool.slots[]' <<<"$facts")
      for slot in "${registered[@]}"; do
        [[ $(basename "$(dirname "$(dirname "$slot")")") == "$pool" ]] || wrong+=("$(tilde "$slot")")
      done
      if ((${#wrong[@]} == 0)); then
        check_slot_owners "$project" "$path" "$pool" "${registered[@]}"
      elif [[ $origin != "$url" ]]; then
        report "slots $project" FAIL "not in the pool $pool, as treehouse names it from origin $origin: $(printf '%s, ' "${wrong[@]}" | sed 's/, $//')" \
          "the origin line's fix"
      else
        report "slots $project" FAIL "not in the pool $pool, as treehouse names it from origin: $(printf '%s, ' "${wrong[@]}" | sed 's/, $//')" \
          "put $project's pool.slots in projects.toml under the pool's directory, ~/.treehouse/$pool/ unless its treehouse.toml sets another root"
      fi
    fi
  fi

  # leases: each slot the pool leases is an open task's worktree in this project.
  if [[ $provider == treehouse ]]; then
    check_leases "$project" "$path" "$return_cmd" "$task_dir"
  fi

  probe_trust "$project" "$path"

  # branches: commits no remote-tracking branch of origin has, as of the last fetch. A checkpoint's
  # wip/<project>/T<n> is none, since the next checkpoint replaces it and team-close deletes it:
  # team-open --resume fetches it into refs/remotes/team-home/, and origin/wip/* is left out for a
  # project whose origin is the team home's (or a snapshot from before they moved there). An
  # open ticket worktree's branch (team-open --ticket's) is none either: the team neither pushes
  # it at a stow nor reads it on origin at a stow or a resume (its builder pushes it only for CI's
  # run, on a project with branch_ci), and its checkpoint keeps it as wip/<project>/T<n>--NN.
  ledger=$TEAM_HOME/ledger.jsonl
  [[ -f $ledger ]] || ledger=/dev/null
  ticket_branches=$(ledger_jq 'ledger_events as $events
    | open_worktrees($events | open_task_events | .[]; $home)
    | select(.project == $project and .ticket != null) | .branch' \
    -nRr --arg project "$project" "$ledger")
  while IFS= read -r branch; do
    grep -qxF -e "$branch" <<<"$ticket_branches" && continue
    count=$(git -C "$path" rev-list --count "refs/heads/$branch" --not --exclude='origin/wip/*' --remotes=origin)
    ((count == 0)) || unpushed+=("$branch ($count commit$( ((count == 1)) || echo s))")
  done < <(git -C "$path" for-each-ref --format='%(refname:lstrip=2)' refs/heads)
  if ((${#unpushed[@]} == 0)); then
    report "branches $project" PASS "every local branch is on origin"
  else
    report "branches $project" WARN "$(printf '%s, ' "${unpushed[@]}" | sed 's/, $//') on no origin branch" \
      "push each (git -C $shown push -u origin <branch>) or delete it"
  fi

  # changes: worktree_changes' two kinds, in its words and from its two git commands, read here
  # one path per line so each kind names at most 10 paths and counts the rest, a path with a blank
  # in it as one.
  mapfile -t found < <(
    git -C "$path" diff --name-only HEAD | capped_paths "changes to tracked files"
    git -C "$path" ls-files --others --exclude-standard | capped_paths "untracked files"
  )
  if ((${#found[@]} == 0)); then
    report "changes $project" PASS "the primary checkout is clean"
  else
    report "changes $project" WARN "$(printf '%s; ' "${found[@]}" | sed 's/; $//')" "commit, stash or remove them in $shown"
  fi
}

if project_registry --list 2>"$err"; then
  projects=$registry_reply
  while IFS= read -r project; do check_project "$project"; done <<<"$projects"
else
  report projects FAIL "$(first_error)" "fix what team project names (team project --check), then run team-doctor again"
fi
