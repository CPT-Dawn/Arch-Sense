#!/usr/bin/env bash
# Checks the installed arch-sense package on a CI machine without Acer hardware:
# pacman and systemd accept every file, the group and the state folder exist, the
# TUI draws and quits (on the simulated laptop of --demo), the Doctor explains
# that Linuwu-Sense isn't there, and Boot Restore has nothing to restore.
#
# It can't show that anything works on a laptop: no fan, battery, Thermal Profile
# or key is ever written, no udev rule meets its device, and the kernel module is
# never loaded. CONTRIBUTING.md, Releases, has the whole list.
#
#   start_installed.sh VERSION
set -euo pipefail

# --apply writes to real hardware, so this never runs on somebody's laptop.
if [ "${GITHUB_ACTIONS:-}" != true ] || [ -e /sys/devices/platform/acer-wmi ]; then
  echo "This runs the real arch-sense, so only on a GitHub runner without Acer hardware." >&2
  exit 1
fi

step() { echo "== $*"; }

step "version"
[ "$(arch-sense --version)" = "arch-sense $1" ]

step "every packaged file is in place, unchanged"
pacman -Qkk arch-sense

step "the group and the state folder exist"
getent group arch-sense
[ "$(stat -c '%a %U:%G' /var/lib/arch-sense)" = "2775 root:arch-sense" ]

step "systemd and udev accept the installed files"
systemd-analyze verify /usr/lib/systemd/system/arch-sense.service
udevadm verify --resolve-names=early /usr/lib/udev/rules.d/71-arch-sense.rules
[ ! -e /etc/systemd/system/multi-user.target.wants/arch-sense.service ] # opt-in

step "the Doctor runs and names what is missing"
status=0
doctor=$(arch-sense doctor) || status=$?
echo "$doctor"
[ "$status" = 1 ]
grep -qxF "Arch-Sense Doctor (v$1)" <<< "$doctor"
grep -q 'Linuwu-Sense' <<< "$doctor"

step "Boot Restore has nothing to restore"
restore=$(arch-sense --apply 2>&1)
echo "$restore"
grep -q 'nothing to restore' <<< "$restore"

step "the TUI draws and quits"
dir=$(mktemp -d)
eventually() { # COMMAND...
  for _ in $(seq 60); do
    if "$@" > /dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  echo "never happened: $*" >&2
  tmux capture-pane -p -t arch-sense >&2 || true
  return 1
}
shows() { grep -qF -- "$1" <<< "$(tmux capture-pane -p -t arch-sense)"; }
export LC_ALL=C.UTF-8
tmux new-session -d -s arch-sense -x 120 -y 40 "arch-sense --demo; echo \$? > '$dir/exit'"
eventually shows "Thermal Profile"
tmux capture-pane -p -t arch-sense
tmux send-keys -t arch-sense q
eventually test -s "$dir/exit"
[ "$(cat "$dir/exit")" = 0 ]
echo "arch-sense $1 installs, draws and quits"
