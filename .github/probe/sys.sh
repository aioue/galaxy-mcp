#!/usr/bin/env bash
# Sessions, KVM and the system opener on a hosted runner. $1 = step.
set -uo pipefail
case "$1" in
logind)
  # L7 shape: the rig's "second login session" is `systemd-run --machine=<user>@.host --user --pty`,
  # a unit of the user's own service manager, on the user bus, with no display.
  echo "XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-unset} DBUS=${DBUS_SESSION_BUS_ADDRESS:-unset}"
  loginctl list-sessions --no-pager 2>&1 | head -5
  sudo loginctl enable-linger "$USER"; sleep 3
  loginctl show-user "$USER" -p State -p Linger -p RuntimePath 2>&1
  ls -la "/run/user/$UID/" 2>&1 | head
  NODE=$(command -v node)
  run() { sudo systemd-run --machine="$USER@.host" --user --pipe --wait --collect --quiet "$@"; }
  run bash -c 'echo "in the user manager: uid=$(id -u) bus=$DBUS_SESSION_BUS_ADDRESS display=${DISPLAY:-none} session=${XDG_SESSION_ID:-none}"'
  echo "--- L7b shape: no GUI session at all; the keyring on the user bus is locked from the start (the seed step's file)"
  run busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/collection/login org.freedesktop.Secret.Collection Locked 2>&1
  run "$NODE" /tmp/kr/k.mjs set gxy:l7b fake-user tok-l7b 2>&1
  echo "--- L7a shape: a display is up and the user manager knows it; the write comes from the unit with no DISPLAY of its own"
  run dbus-update-activation-environment --systemd DISPLAY=:99 2>&1
  run pkill -f gcr-prompter 2>/dev/null
  rm -f /tmp/l7a.out
  (run "$NODE" /tmp/kr/k.mjs set gxy:l7a fake-user tok-l7a >/tmp/l7a.out 2>&1) &
  w=""
  for _ in $(seq 1 30); do w=$(DISPLAY=:99 xdotool search --onlyvisible --name "Unlock" 2>/dev/null | head -1); [ -n "$w" ] && break; sleep 0.5; done
  echo "prompt on the GUI display: ${w:-none}"
  DISPLAY=:99 import -window root shots/l7a.png || true
  [ -n "$w" ] && { DISPLAY=:99 xdotool windowactivate --sync "$w"; DISPLAY=:99 xdotool type --delay 50 throwaway; DISPLAY=:99 xdotool key Return; }
  for _ in $(seq 1 40); do [ -s /tmp/l7a.out ] && break; sleep 0.5; done
  cat /tmp/l7a.out 2>/dev/null || echo "L7a write still waiting after 20 s"
  ;;
kvm)
  ls -l /dev/kvm; nproc; grep -m1 "model name" /proc/cpuinfo
  sudo apt-get install -y -qq --no-install-recommends qemu-system-x86 >/dev/null
  sudo chmod 666 /dev/kvm
  sudo cp "/boot/vmlinuz-$(uname -r)" /tmp/vmlinuz && sudo chmod 644 /tmp/vmlinuz
  start=$(date +%s)
  timeout 60 qemu-system-x86_64 -accel kvm -cpu host -smp 2 -m 2048 -nographic -no-reboot -kernel /tmp/vmlinuz \
    -append "console=ttyS0 panic=-1" >/tmp/qemu.log 2>&1
  echo "qemu exit $? after $(($(date +%s) - start)) s"
  grep -m8 -E "Linux version|Hypervisor detected|kvm-clock|smpboot: CPU0|Kernel panic|VFS: Unable|qemu-system" /tmp/qemu.log || { echo "no kernel output:"; head -5 /tmp/qemu.log; }
  ;;
xdg)
  # D1 and D12 shape: the system opener for real (xdg-open and the desktop's handler lookup), with a handler that records.
  command -v xdg-open xdg-mime google-chrome firefox 2>&1
  mkdir -p ~/.local/share/applications ~/bin
  printf '#!/bin/sh\necho "$#: $*" >> /tmp/stub-urls.log\ncurl -s -o /dev/null -A "Mozilla/5.0 (stub)" "$1"\n' >~/bin/stub-browser
  chmod +x ~/bin/stub-browser
  printf '[Desktop Entry]\nType=Application\nName=Stub\nExec=%s %%u\nMimeType=x-scheme-handler/http;x-scheme-handler/https;\n' "$HOME/bin/stub-browser" >~/.local/share/applications/stub-browser.desktop
  xdg-mime default stub-browser.desktop x-scheme-handler/http
  echo "handler: $(xdg-mime query default x-scheme-handler/http)"
  (cd /tmp && python3 -m http.server 8765 >/tmp/http.log 2>&1 &)
  sleep 1
  DISPLAY=:99 xdg-open "http://127.0.0.1:8765/oauth/device?user_code=FAKE-0001&next=a%20b"
  echo "xdg-open exit $?"; sleep 2
  echo "stub saw: $(cat /tmp/stub-urls.log 2>&1)"
  echo "server saw: $(grep GET /tmp/http.log)"
  ;;
esac
