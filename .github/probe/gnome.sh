#!/usr/bin/env bash
# GNOME keyring probes with the napi keyring module as the client. $1 = step.
set -uo pipefail
K="node /tmp/kr/k.mjs"
export DISPLAY=:99
mkdir -p shots
locked() {
  gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets/collection/login \
    --method org.freedesktop.DBus.Properties.Get org.freedesktop.Secret.Collection Locked 2>&1
}
wins() { xdotool search --onlyvisible --name "." 2>/dev/null | while read -r w; do echo "  $w $(xdotool getwindowname "$w")"; done; }
waitwin() { # name-regex, seconds
  local w=""
  for _ in $(seq 1 $(($2 * 2))); do
    w=$(xdotool search --onlyvisible --name "$1" 2>/dev/null | head -1)
    [ -n "$w" ] && break
    sleep 0.5
  done
  echo "$w"
}
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
waitfile() { for _ in $(seq 1 $(($2 * 2))); do [ -s "$1" ] && return 0; sleep 0.5; done; return 1; }

case "$1" in
seed)
  # A login keyring on disk, made by a daemon that then goes away.
  rm -rf ~/.local/share/keyrings
  echo -n throwaway | gnome-keyring-daemon --unlock --components=secrets >/dev/null
  $K set gxy:seed fake-user seed-token
  sleep 1
  pkill -u "$USER" -f gnome-keyring-daemon
  sleep 1
  ls -la ~/.local/share/keyrings
  ;;
autologin)
  # L10 shape: a daemon started with no password, so the collection is locked from the start.
  echo "locked from the start: $(locked)"
  rm -f /tmp/a.out
  ($K set gxy:probe fake-user tok-1 >/tmp/a.out 2>&1) &
  w=$(waitwin "Unlock" 15)
  echo "prompt window: ${w:-none}"
  import -window root shots/autologin-prompt.png || true
  [ -n "$w" ] && { xdotool windowactivate --sync "$w"; xdotool type --delay 50 throwaway; xdotool key Return; }
  waitfile /tmp/a.out 20 && cat /tmp/a.out || echo "set still waiting after 20 s"
  echo "locked after: $(locked)"
  echo "secret-tool reads: [$(secret-tool lookup service gxy:probe username fake-user)]"
  echo "windows now:"; wins
  ;;
escape | cancel | closewin)
  # L3f shape: lock, a write raises the prompt, the prompt is dismissed three different ways.
  gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
    --method org.freedesktop.Secret.Service.Lock "['/org/freedesktop/secrets/collection/login']" >/dev/null
  echo "locked: $(locked)"
  rm -f /tmp/e.out
  start=$(date +%s.%N)
  ($K set gxy:probe fake-user "tok-$1" >/tmp/e.out 2>&1) &
  w=$(waitwin "Unlock" 15)
  echo "prompt window: ${w:-none} after $(since "$start") s"
  xdotool windowactivate --sync "$w"
  sleep 1
  t1=$(date +%s.%N)
  case "$1" in
  escape) xdotool key Escape ;;
  cancel) xdotool mousemove --window "$w" 433 130 click 1 ;;
  closewin) xdotool windowclose "$w" ;;
  esac
  if waitfile /tmp/e.out 20; then
    echo "$1: the call returned $(since "$t1") s after: $(cat /tmp/e.out)"
  else
    echo "$1: the call is STILL WAITING 20 s after"
  fi
  import -window root "shots/after-$1.png" || true
  echo "windows now:"; wins
  echo "locked: $(locked)"
  pkill -f "k.mjs set" || true
  # put it back for the next step: unlock through the prompt
  ($K get gxy:probe fake-user >/dev/null 2>&1) &
  w=$(waitwin "Unlock" 10)
  [ -n "$w" ] && { xdotool windowactivate --sync "$w"; xdotool type --delay 50 throwaway; xdotool key Return; }
  sleep 2
  echo "unlocked again: $(locked)"
  ;;
pam)
  # L6 shape without a greeter: pam_gnome_keyring starts and unlocks the daemon from the login password.
  rm -rf ~/.local/share/keyrings
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg-$UID}"
  mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
  echo "XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR"
  echo throwaway | pamtester -v gxyprobe "$USER" authenticate open_session
  echo "pamtester exit $?"
  pgrep -u "$USER" -a -f gnome-keyring-daemon || echo "no daemon"
  gnome-keyring-daemon --start --components=secrets
  echo "locked after PAM: $(locked)"
  ls -la ~/.local/share/keyrings 2>&1
  $K set gxy:pam fake-user tok-pam
  $K get gxy:pam fake-user
  echo "windows:"; wins
  ;;
esac
