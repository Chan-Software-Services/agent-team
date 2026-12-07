# hardware-clock
#               Linux only. Warns when the hardware clock keeps local time (timedatectl show
#               -p LocalRTC says yes), the fix `sudo timedatectl set-local-rtc 0`; when this
#               boot's clock was stepped back by over 10 minutes, as the first 20,000 entries of
#               journalctl -b 0 show it (an entry's realtime minus its monotonic time falling
#               from the entry before), naming the step and how to keep the hardware clock in
#               UTC, under Windows or in the firmware; and when it cannot read either. It passes
#               otherwise.
# shellcheck shell=bash
# shellcheck disable=SC2154 # os, from the os check
# reads state from: 010-os.sh

# The largest step back of this boot's clock, in whole seconds, 0 for none. A suspend only raises
# an entry's realtime minus its monotonic time, so a fall is the clock set back. head ends
# journalctl by SIGPIPE (141) at the 20,000th entry, which pipefail would otherwise take for a
# failure. It fails when journalctl or jq does, or no entry is read.
hardware_clock_step() {
  {
    bounded 30 journalctl -b 0 -o json --output-fields=__REALTIME_TIMESTAMP,__MONOTONIC_TIMESTAMP \
      --no-pager 2>/dev/null </dev/null || (($? == 141))
  } |
    head -n 20000 |
    jq -n 'reduce (inputs | (.__REALTIME_TIMESTAMP | tonumber) - (.__MONOTONIC_TIMESTAMP | tonumber)) as $offset
      ({before: null, drop: 0}; {before: $offset, drop: ([.drop, (.before // $offset) - $offset] | max)})
      | if .before == null then error("no entry") else .drop / 1000000 | floor end' 2>/dev/null
}

if [[ $os == arch ]]; then
  if ! hardware_local_rtc=$(bounded 10 timedatectl show -p LocalRTC --value 2>"$err" </dev/null); then
    report hardware-clock WARN "cannot read whether the hardware clock keeps local time: $(grep . "$err" | tail -n 1 || echo "timedatectl failed and said nothing")" "check that timedatectl answers, then run team-doctor again"
  elif [[ $hardware_local_rtc == yes ]]; then
    report hardware-clock WARN "the hardware clock keeps local time (LocalRTC=yes), so each boot starts off by the zone's offset until NTP steps it" "sudo timedatectl set-local-rtc 0"
  elif ! hardware_step=$(hardware_clock_step); then
    report hardware-clock WARN "cannot read this boot's journal" "check that journalctl -b 0 reads, then run team-doctor again"
  elif ((hardware_step > 600)); then
    report hardware-clock WARN "this boot's clock was stepped back $((hardware_step / 3600)) h $((hardware_step % 3600 / 60)) min after boot: the hardware clock was ahead, as Windows leaves it when it keeps the hardware clock in local time" \
      'on a machine that also boots Windows, run once in an admin Windows prompt: reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f; otherwise set the firmware clock to UTC'
  else
    report hardware-clock PASS "the hardware clock keeps UTC and this boot's clock was not stepped back over 10 minutes"
  fi
fi
