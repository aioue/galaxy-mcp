#!/usr/bin/env bash
# L6 (PAM unlock) and L7a/L7b (a second login session) shapes with the built gxy. $1 = L6 | L7.
set -uo pipefail
trap 'pkill -f fake-galaxy-server; pkill -f gcr-prompter; pkill -f chrome-probe; pkill -x xterm; [ "${KEEP_KEYRING:-}" ] || pkill -f gnome-keyring-daemon; pkill -x ksecretd; true' EXIT
P=$(cd "$(dirname "$0")" && pwd)
CLI=$GITHUB_WORKSPACE/typescript/packages/galaxy-cli
GXY=$CLI/dist/gxy.js
PW=throwaway
TOK_A=fake-smoke-token-A-0123456789abcdef
SHOTS=$GITHUB_WORKSPACE/shots
mkdir -p "$SHOTS"
export NO_COLOR=1 GXY_NO_PROGRESS=1
ck() { if eval "$2"; then echo "  CHECK PASS: $1"; else echo "  CHECK FAIL: $1"; fi; }
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
node "$P/fake-galaxy-server.mjs" --interval 1 "$CLI/test/support/fake-galaxy.ts" "$TOK_A:fake-user" >/tmp/fake2.json 2>/dev/null &
for _ in $(seq 1 50); do [ -s /tmp/fake2.json ] && break; sleep 0.2; done
URL=$(python3 -c 'import json;print(json.load(open("/tmp/fake2.json"))["baseUrl"])')

case "$1" in
L6)
  # Inside dbus-run-session. The login keyring on disk has password $PW (made by gnome.sh).
  pkill -f gnome-keyring-daemon; sleep 1
  ls -la ~/.local/share/keyrings
  echo "$USER:$PW" | sudo chpasswd
  printf 'auth required pam_unix.so\nauth optional pam_gnome_keyring.so\naccount required pam_permit.so\nsession optional pam_gnome_keyring.so auto_start\n' | sudo tee /etc/pam.d/gxyprobe >/dev/null
  echo "$PW" | pamtester gxyprobe "$USER" authenticate open_session
  echo "pamtester exit $?"
  pgrep -a -f gnome-keyring-daemon
  L=$(busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked 2>&1)
  echo "locked after PAM: $L"
  ck "PAM unlocked the existing login keyring" '[ "$L" = "b false" ]'
  export GXY_CONFIG_DIR=$(mktemp -d)/cfg
  t=$(date +%s.%N)
  printf '%s\n' "$TOK_A" | node "$GXY" auth login --host "$URL" --with-token 2>/tmp/L6.err
  rc=$?
  el=$(since "$t")
  cat /tmp/L6.err
  ck "login exit 0" '[ $rc = 0 ]'
  ck "within 15 s ($el)" 'awk "BEGIN{exit !($el <= 15)}"'
  ck "stored in the keyring" 'grep -q "Token stored in the system keyring" /tmp/L6.err'
  ck "secret-tool reads it" '[ "$(secret-tool lookup service "gxy:$URL" username fake-user)" = "$TOK_A" ]'
  ;;
L7)
  # The rig's second session is `systemd-run --machine=<user>@.host --user`: a unit of the user's
  # own service manager, on the user bus. The login keyring on disk is locked (no PAM here).
  sudo loginctl enable-linger "$USER"; sleep 2
  loginctl list-sessions --no-pager
  NODE=$(command -v node)
  run() { sudo systemd-run --machine="$USER@.host" --user --pipe --wait --collect --quiet -E NO_COLOR=1 -E GXY_NO_PROGRESS=1 -E "GXY_CONFIG_DIR=$1" "${@:2}"; }
  run /tmp bash -c 'echo "unit env: bus=$DBUS_SESSION_BUS_ADDRESS display=${DISPLAY:-none} session=${XDG_SESSION_ID:-none}"'
  run /tmp busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked
  echo "--- L7b shape: no display anywhere the keyring can use"
  d=$(mktemp -d)/cfg
  t=$(date +%s.%N)
  printf '%s\n' "$TOK_A" | run "$d" "$NODE" "$GXY" auth login --host "$URL" --with-token
  echo "  exit=$? elapsed=$(since "$t") hosts: $(tr '\n' ' ' <"$d/hosts.yml")"
  echo "--- L7a shape: the GUI display (:99) is up, and the user manager knows it"
  run /tmp dbus-update-activation-environment --systemd DISPLAY=:99
  run /tmp pkill -f gcr-prompter
  d=$(mktemp -d)/cfg
  t=$(date +%s.%N)
  (printf '%s\n' "$TOK_A" | run "$d" "$NODE" "$GXY" auth login --host "$URL" --with-token >/tmp/L7a.out 2>&1; echo "exit=$?" >>/tmp/L7a.out) &
  bg=$!
  w=""
  for _ in $(seq 1 25); do w=$(DISPLAY=:99 xdotool search --onlyvisible --name "Unlock" 2>/dev/null | head -1); [ -n "$w" ] && break; sleep 0.2; done
  echo "  prompt on the GUI display after $(since "$t") s: ${w:-none}"
  DISPLAY=:99 import -window root "$SHOTS/L7a.png"
  wait $bg
  cat /tmp/L7a.out
  echo "  elapsed=$(since "$t") hosts: $(tr '\n' ' ' <"$d/hosts.yml")"
  ;;
esac
