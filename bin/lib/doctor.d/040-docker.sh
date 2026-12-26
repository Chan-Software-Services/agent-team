# docker        `docker info` answers: the daemon runs and this user may reach it, and the line
#               says when it is a rootless one. On Linux an account that may administer the machine
#               gets Daniel's fix, the daemon enabled and the docker group (sudo, then a new
#               login), and any other account a rootless daemon of its own, which it sets up with
#               rootless-docker install; on macOS Daniel opens Docker Desktop once and accepts its
#               license.
# shellcheck shell=bash
# shellcheck disable=SC2034 # docker_rootless, for the docker veth check
# reads state from: 010-os.sh 030-tools.sh
docker_rootless=''

# Asked only of an installed docker, on an OS the tools were checked for.
if [[ -n $os && -z ${installed[docker]:-} ]]; then
  report docker FAIL "docker is not installed" "the tool docker line's fix"
elif [[ -n $os ]]; then
  rc=0
  out=$(bounded 30 docker info --format '{{.ServerVersion}} {{.SecurityOptions}}' 2>&1 </dev/null) ||
    rc=$?
  if ((rc == 0)); then
    server=$(grep -m1 . <<<"$out" || true)
    server=${server%% [*}
    if [[ $out == *name=rootless* ]]; then
      docker_rootless=1
      server+=", rootless"
    fi
    report docker PASS "the Docker daemon answers (server $server)"
  else
    reason=$(grep -m1 . <<<"$out" || echo "exit $rc")
    if [[ $os == macos ]]; then
      docker_fix="Daniel opens Docker Desktop once and accepts its license"
    elif ! "$TEAM_LIB/own-user" admin; then
      docker_fix="$(tilde "$TEAM_LIB")/rootless-docker install"
    elif [[ $out == *"permission denied"* ]]; then
      docker_fix="Daniel runs sudo usermod -aG docker \$USER, then logs out and in"
    else
      docker_fix="Daniel runs sudo systemctl enable --now docker.service"
    fi
    report docker FAIL "\`docker info\` cannot reach the daemon: $reason" "$docker_fix"
  fi
fi
