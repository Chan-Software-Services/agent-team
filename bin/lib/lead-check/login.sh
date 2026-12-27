# shellcheck shell=bash
# The lead's own script of team-load-check --setup lead: asks gh for a login and leaves its exit
# status in lead-login beside itself.
status=0
gh auth status || status=$?
echo "$status" >"$(dirname "${BASH_SOURCE[0]}")/lead-login"
exit "$status"
