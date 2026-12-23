# linger        Arch Linux only. Whether systemd starts the user's services at boot, with nobody
#               logged in (the file loginctl enable-linger writes): it fails on a headless host
#               whose user does not linger, the fix `sudo loginctl enable-linger <user>`, and
#               passes otherwise, on a desktop host too.
# shellcheck shell=bash
# shellcheck disable=SC2154 # os, from the os check
# reads state from: 010-os.sh

if [[ $os == arch ]]; then
  linger_user=$(id -un)
  if [[ -e ${TEAM_SYSTEM_ROOT:-}/var/lib/systemd/linger/$linger_user ]]; then
    report linger PASS "systemd starts $linger_user's services at boot, with nobody logged in"
  elif host_headless; then
    report linger FAIL "$linger_user does not linger, so teamd, the Discord door and the heartbeat stop when the last login ends and do not start at boot" \
      "Daniel: sudo loginctl enable-linger $linger_user"
  else
    report linger PASS "$linger_user does not linger: on a desktop host the team's services run while Daniel is logged in"
  fi
fi
