# 1password     Warns while op (the tool op line) or the 1Password app is missing, both found
#               without asking the vault: without them, team-secrets restore can only ask for
#               each secret to be pasted. On a headless host it looks for op alone, restore
#               using op signin there; but in an account that may not administer the machine
#               (bin/lib/own-user), which never signs in there, it looks only for the place of
#               Daniel's approver, and warns while there is none.
# shellcheck shell=bash
# shellcheck disable=SC2154 # os, from the os check
# reads state from: 010-os.sh 030-tools.sh

if host_headless && ! "$TEAM_LIB/own-user" admin; then
  # Daniel's own account does the reading, so nothing of 1Password's is needed here.
  if "$TEAM_LIB/op-ask" --place; then
    report 1password PASS "on a headless host team-secrets restore asks Daniel's approver, and Daniel says yes in their own account"
  else
    report 1password WARN "Daniel's 1Password approver has no place on this machine, which an administrator makes: sops/own-user.md, \"Make the way for 1Password\"" \
      "Daniel: make it in their own account, as that step says"
  fi
else
  # op as its tool line found it, and the app by its path.
  app=/opt/1Password/1password
  app_fix="install the native 1password package from the AUR (not the Snap or Flatpak), then turn on its Settings > Developer > Integrate with 1Password CLI"
  if [[ $os == macos ]]; then
    app=/Applications/1Password.app
    app_fix="brew install --cask 1password, then turn on its Settings > Developer > Integrate with 1Password CLI"
  fi
  app=${TEAM_1PASSWORD_APP:-$app}
  missing=() fixes=()
  [[ -n ${installed[op]:-} ]] || { missing+=("op is not installed"); fixes+=("the tool op line's fix"); }
  present="op and the 1Password app are installed (the vault is not asked)"
  if host_headless; then
    present="op is installed; on a headless host team-secrets restore uses op signin, with no 1Password app"
  elif [[ ! -e $app ]]; then
    missing+=("the 1Password app is not at $app")
    fixes+=("$app_fix")
  fi
  if ((${#missing[@]} == 0)); then
    report 1password PASS "$present"
  else
    report 1password WARN "$(printf '%s and ' "${missing[@]}" | sed 's/ and $//'), so team-secrets restore can only ask for each secret to be pasted" \
      "$(printf '%s; ' "${fixes[@]}" | sed 's/; $//')"
  fi
fi
