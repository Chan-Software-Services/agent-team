# How a role's settings are rendered from a checkout's settings/, which team-worker's launch and
# team-load-check --startup both take.

# layered($base; $own): the role's settings $own over the shared worker settings $base. Permission
# lists, each event's hook list and each autoMode list are concatenated, the shared ones first, so a
# role's hooks add to the shared hooks and its autoMode lines to the team's; an empty permission
# list is dropped, and an autoMode list keeps "$defaults" (the built-in rules) once, where it first
# stands.
def layered($base; $own):
  ($base * $own)
  | .permissions.deny = (($base.permissions.deny // []) + ($own.permissions.deny // []))
  | .permissions.allow = (($base.permissions.allow // []) + ($own.permissions.allow // []))
  | .permissions.ask = (($base.permissions.ask // []) + ($own.permissions.ask // []))
  | .permissions |= with_entries(select(.value != []))
  | if $base.hooks or $own.hooks then
      .hooks = reduce ((($base.hooks // {}) + ($own.hooks // {})) | keys[]) as $event ({};
        .[$event] = (($base.hooks[$event] // []) + ($own.hooks[$event] // [])))
    else . end
  | if $base.autoMode or $own.autoMode then
      .autoMode = reduce ((($base.autoMode // {}) + ($own.autoMode // {})) | keys[]) as $list ({};
        .[$list] = reduce (($base.autoMode[$list] // []) + ($own.autoMode[$list] // []))[] as $line ([];
          if $line == "$defaults" and any(.[]; . == "$defaults") then . else . + [$line] end))
    else . end;

# launch_values(...): the placeholders of a role's settings and toolkit files and their values,
# $facts the registry's projects' repos, visibility, bases and origins, each empty when unknown.
def launch_values($code; $task; $taskdir; $worktree; $role; $session; $facts):
  {TEAM_CODE: $code, TASK: $task, TASK_DIR: $taskdir, WORKTREE: $worktree, ROLE: $role, SESSION: $session,
   PROJECT_REPOS: ($facts.repos // ""), PROJECT_VISIBILITY: ($facts.visibility // ""),
   PROJECT_BASES: ($facts.bases // ""), PROJECT_ORIGINS: ($facts.origins // "")};

# filled($values): every string of the input with each placeholder @<KEY>@ replaced by
# $values.<KEY>, the keys taken in the order $values holds them.
def filled($values):
  walk(if type == "string" then
    reduce ($values | to_entries[]) as $value (.; gsub("@\($value.key)@"; $value.value))
  else . end);
