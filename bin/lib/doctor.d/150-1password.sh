# 1password     Warns while op (the tool op line) or the 1Password app is missing, both found
#               without asking the vault: without them, team-secrets restore can only ask for
#               each secret to be pasted. On a headless host it looks for op alone, restore
#               using op signin there.
# shellcheck shell=bash
# shellcheck disable=SC2154 # os, from the os check
# reads state from: 010-os.sh 030-tools.sh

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
