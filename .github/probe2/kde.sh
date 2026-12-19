#!/usr/bin/env bash
# The rig's KDE cases, with the built gxy against ksecretd (KF6 6.24, the Secret Service of
# Plasma 6) on Xvfb. Run inside dbus-run-session. The wallet is made and opened through
# ksecretd's own pamOpen (what pam_kwallet does at login), so no first-use wizard.
set -uo pipefail
trap 'pkill -f fake-galaxy-server; pkill -f gcr-prompter; pkill -f chrome-probe; pkill -x xterm; [ "${KEEP_KEYRING:-}" ] || pkill -f gnome-keyring-daemon; pkill -x ksecretd; true' EXIT
P=$(cd "$(dirname "$0")" && pwd)
CLI=$GITHUB_WORKSPACE/typescript/packages/galaxy-cli
GXY=$CLI/dist/gxy.js
export DISPLAY=:99 QT_QPA_PLATFORM=xcb NO_COLOR=1 GXY_NO_PROGRESS=1
unset GXY_NO_KEYRING
PW=throwaway
TOK_A=fake-smoke-token-A-0123456789abcdef
TOK_B=fake-smoke-token-B-0123456789abcdef
TOK_C=fake-smoke-token-C-0123456789abcdef
SHOTS=$GITHUB_WORKSPACE/shots
mkdir -p "$SHOTS"
dbus-update-activation-environment DISPLAY=:99 QT_QPA_PLATFORM=xcb 2>/dev/null

node "$P/fake-galaxy-server.mjs" --interval 1 "$CLI/test/support/fake-galaxy.ts" \
  "$TOK_A:fake-user" "$TOK_B:fake-user" "$TOK_C:fake-user2" >/tmp/fake.json 2>/tmp/fake.err &
for _ in $(seq 1 50); do [ -s /tmp/fake.json ] && break; sleep 0.2; done
URL=$(python3 -c 'import json;print(json.load(open("/tmp/fake.json"))["baseUrl"])')

kw() { gdbus call --session --dest org.kde.ksecretd --object-path /ksecretd --method "org.kde.KWallet.$1" "${@:2}" 2>&1; }
locked() {
  busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default \
    org.freedesktop.Secret.Collection Locked 2>&1 | tr -d '\n'
}
lock() { kw close kdewallet true >/dev/null; }
# Every way of finding the wallet's window, since a name search missed it in an earlier probe.
dialogs() {
  {
    wmctrl -l 2>/dev/null | grep -i -E "wallet" | cut -d' ' -f1
    xdotool search --onlyvisible --name "[Ww]allet" 2>/dev/null
  } | sort -u
}
ndialogs() { dialogs | wc -l; }
wins() {
  echo "  wmctrl: $(wmctrl -l 2>&1 | tr '\n' ';')"
  echo "  xdotool name: $(for w in $(xdotool search --onlyvisible --name . 2>/dev/null); do printf '%s=%s; ' "$w" "$(xdotool getwindowname "$w")"; done)"
  echo "  xwininfo: $(xwininfo -root -tree 2>/dev/null | grep -i -E 'wallet|ksecretd' | head -5 | tr -s ' ' | tr '\n' ';')"
}
waitdialog() {
  local w
  for _ in $(seq 1 $(($1 * 5))); do
    w=$(dialogs | head -1)
    [ -n "$w" ] && { echo "$w"; return 0; }
    sleep 0.2
  done
  return 1
}
activate() { wmctrl -i -a "$1" 2>/dev/null || xdotool windowactivate --sync "$1" 2>/dev/null; sleep 0.5; }
answer() { activate "$1"; xdotool type --delay 30 "$PW"; xdotool key Return; }
escape() { activate "$1"; xdotool key Escape; }
fresh() { GXY_CONFIG_DIR=$(mktemp -d)/cfg; export GXY_CONFIG_DIR; }
kr() { timeout 10 secret-tool lookup service "gxy:$URL" username "$1" 2>/dev/null; }
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
helpers() { pgrep -f keyring-child | wc -l; }
ck() { if eval "$2"; then echo "  CHECK PASS: $1"; else echo "  CHECK FAIL: $1"; fi; }
fl() { awk "BEGIN{exit !($1)}"; }
bg_tty() {
  local label=$1 tok=$2
  shift 2
  (printf '%s\n' "$tok" | python3 "$P/tty_stderr.py" --timeout 100 -- node "$GXY" "$@" >"/tmp/$label.out" 2>"/tmp/$label.err") &
  BGPID=$!
  T0=$(date +%s.%N)
}
res() { grep -a -o 'exit=[0-9]* elapsed=[0-9.]*s' "/tmp/$1.err" | tail -1; }
ex() { res "$1" | sed -E 's/exit=([0-9]+).*/\1/'; }
el() { res "$1" | sed -E 's/.*elapsed=([0-9.]+)s/\1/'; }
show() { echo "  --- $1:"; tr -d '\r' <"/tmp/$1.err" | grep -a -v '^\s*$' | sed 's/^/  | /' | head -20; sed 's/^/  > /' "/tmp/$1.out" | head -20; }
pipe() {
  local label=$1 tok=$2 t
  shift 2
  t=$(date +%s.%N)
  printf '%s\n' "$tok" | node "$GXY" "$@" >"/tmp/$label.out" 2>"/tmp/$label.err"
  RC=$?
  EL=$(since "$t")
}
unlock() {
  [ "$(kw isOpen kdewallet)" = "(true,)" ] && return 0
  local w
  w=$(dialogs | head -1)
  if [ -z "$w" ]; then
    (printf dummy | timeout 40 secret-tool store --label=dummy svc dummy >/dev/null 2>&1 &)
    w=$(waitdialog 15)
  fi
  [ -n "$w" ] && answer "$w"
  sleep 2
  echo "  (unlock: open=$(kw isOpen kdewallet) dialogs=$(ndialogs))"
}

echo "=================== setup"
rm -rf ~/.local/share/kwalletd
mkdir -p ~/.config
printf '[Wallet]\nClose When Idle=false\nClose on Screensaver=false\nDefault Wallet=kdewallet\nEnabled=true\nFirst Use=false\nIdle Timeout=10\nLaunch Manager=false\nLeave Manager Open=false\nPrompt on Open=false\nUse One Wallet=true\n\n[org.freedesktop.secrets]\napiEnabled=true\n' >~/.config/kwalletrc
ksecretd >/tmp/ksecretd.log 2>&1 &
sleep 3
HASH=$(python3 -c '
import hashlib, os
d = os.path.expanduser("~/.local/share/kwalletd"); os.makedirs(d, exist_ok=True)
salt = os.urandom(56); open(d + "/kdewallet.salt", "wb").write(salt)
h = hashlib.pbkdf2_hmac("sha512", b"throwaway", salt, 50000, 56)
print("[" + ",".join("0x%02x" % b for b in h) + "]")')
echo "pamOpen: $(kw pamOpen kdewallet "$HASH" 0)  wallets: $(kw wallets)  isOpen: $(kw isOpen kdewallet)"
echo "ksecretd $(ksecretd --version 2>&1 | tail -1); Locked via busctl: $(locked)"

echo "=================== L1 (KDE)"
fresh
pipe L1 "$TOK_A" auth login --host "$URL" --with-token
cat /tmp/L1.err
ck "login exit 0" '[ $RC = 0 ]'
ck "says stored in keyring" 'grep -q "Token stored in the system keyring" /tmp/L1.err'
ck "secret-tool reads the token" '[ "$(kr fake-user)" = "$TOK_A" ]'
pipe L1t "" auth token
ck "token reads it" '[ "$(cat /tmp/L1t.out)" = "$TOK_A" ]'
pipe L1s "" auth status
ck "status exit 0" '[ $RC = 0 ]'
pipe L1l "" auth logout
ck "logout exit 0" '[ $RC = 0 ]'
ck "logout leaves no entry" '[ -z "$(kr fake-user)" ]'
ck "no dialog at any point" '[ "$(ndialogs)" = 0 ]'

echo "=================== L2a (KDE)"
fresh
pipe x "$TOK_A" auth login --host "$URL" --with-token
pipe L2a "$TOK_B" auth login --host "$URL" --with-token
ck "exit 0" '[ $RC = 0 ]'
ck "one entry, the new token" '[ "$(kr fake-user)" = "$TOK_B" ]'
ck "no may-remain warning" '! grep -q "may remain\|may still be" /tmp/L2a.err'
pipe L2at "" auth token
ck "token is the new one" '[ "$(cat /tmp/L2at.out)" = "$TOK_B" ]'
pipe x "" auth logout

echo "=================== L2b (KDE)"
fresh
pipe x "$TOK_A" auth login --host "$URL" --with-token
pipe L2b "$TOK_C" auth login --host "$URL" --with-token
ck "exit 0" '[ $RC = 0 ]'
ck "entry moved to fake-user2" '[ "$(kr fake-user2)" = "$TOK_C" ] && [ -z "$(kr fake-user)" ]'
pipe L2bl "" auth logout
ck "logout empties it" '[ $RC = 0 ] && [ -z "$(kr fake-user2)" ]'

echo "=================== DB1 (KDE)"
fresh
printf '%s\n' "$TOK_A" | GXY_DEBUG=1 node "$GXY" auth login --host "$URL" --with-token >/tmp/DB1.out 2>/tmp/DB1.err
rc=$?
ck "login exit 0" '[ $rc = 0 ]'
ck "keyring line in the trace" 'grep -q -E "\[debug \+[0-9]+ms\] keyring: set -> ok" /tmp/DB1.err'
ck "token in no form in the trace" '! grep -q -F -e "$TOK_A" -e "$(printf %s "$TOK_A" | base64)" /tmp/DB1.err /tmp/DB1.out'
GXY_DEBUG=1 node "$GXY" auth token >/tmp/DB1t.out 2>/tmp/DB1t.err
ck "token only on stdout" '[ "$(cat /tmp/DB1t.out)" = "$TOK_A" ] && ! grep -q -F "$TOK_A" /tmp/DB1t.err'

echo "=================== DR1 (KDE)"
node "$GXY" doctor --json --host "$URL" >/tmp/DR1.out 2>/tmp/DR1.err
rc=$?
python3 -c 'import json;print("  ",[(c["id"],c["status"]) for c in json.load(open("/tmp/DR1.out"))])'
ck "doctor exit 0" '[ $rc = 0 ]'
ck "logins ok" 'python3 -c "import json,sys; d=json.load(open(\"/tmp/DR1.out\")); sys.exit(0 if [c for c in d if c[\"id\"]==\"logins\"][0][\"status\"]==\"ok\" else 1)"'

echo "=================== DR2 (KDE): doctor with the wallet closed"
lock
echo "  open=$(kw isOpen kdewallet) busctl Locked: $(locked)"
bg_tty DR2 "" doctor --json --host "$URL"
max=0
for _ in $(seq 1 40); do n=$(ndialogs); [ "$n" -gt "$max" ] && max=$n; sleep 0.2; done
import -window root "$SHOTS/kde-DR2.png"
wait $BGPID
show DR2
ck "no wallet dialog during doctor (max $max)" '[ $max = 0 ]'
ck "logins warns" 'python3 -c "import json,sys; d=json.load(open(\"/tmp/DR2.out\")); sys.exit(0 if [c for c in d if c[\"id\"]==\"logins\"][0][\"status\"]==\"warn\" else 1)"'
ck "within 10 s" 'fl "$(el DR2) <= 10"'

echo "=================== L3b (KDE): wallet closed, password typed into the real dialog"
pipe x "" auth logout
fresh
lock
bg_tty L3b "$TOK_A" auth login --host "$URL" --with-token
w=$(waitdialog 20)
echo "  dialog after $(since "$T0") s: ${w:-none}"
wins
import -window root "$SHOTS/kde-L3b-dialog.png"
[ -n "$w" ] && answer "$w"
wait $BGPID
show L3b
ck "exit 0" '[ "$(ex L3b)" = 0 ]'
ck "elapsed < 30 ($(el L3b))" 'fl "$(el L3b) < 30"'
ck "stored in the keyring" 'grep -q "storage: keyring" "$GXY_CONFIG_DIR/hosts.yml"'
ck "wallet open after" '[ "$(kw isOpen kdewallet)" = "(true,)" ]'
ck "secret-tool reads the token" '[ "$(kr fake-user)" = "$TOK_A" ]'
ck "no helper left" '[ "$(helpers)" = 0 ]'
pipe x "" auth logout

echo "=================== L3c (KDE): wallet closed, no terminal (the 5 s wait)"
fresh
lock
pipe L3c "$TOK_A" auth login --host "$URL" --with-token
echo "  exit=$RC elapsed=$EL"; sed 's/^/  | /' /tmp/L3c.err
ck "exit 0" '[ $RC = 0 ]'
ck "elapsed 4..9" 'fl "$EL >= 4 && $EL <= 9"'
ck "fell back to the file" 'grep -q "storage: file" "$GXY_CONFIG_DIR/hosts.yml"'
echo "  RECORD dialogs left: $(ndialogs)"
unlock

echo "=================== L3f (KDE): Escape on the dialog"
fresh
lock
bg_tty L3f "$TOK_A" auth login --host "$URL" --with-token
w=$(waitdialog 20)
echo "  dialog: ${w:-none}"
t1=$(date +%s.%N)
[ -n "$w" ] && escape "$w"
sleep 1
echo "  RECORD dialogs 1 s after Escape: $(ndialogs)"
wait $BGPID
show L3f
echo "  RECORD exit=$(ex L3f) elapsed=$(el L3f) (ended $(since "$t1") s after Escape; the rig records a hang that gxy's 60 s ends)"
ck "ended by gxy's 60 s at worst (elapsed <= 100)" 'fl "$(el L3f) <= 100"'
ck "no helper left" '[ "$(helpers)" = 0 ]'
unlock
echo "ksecretd log tail:"; tail -5 /tmp/ksecretd.log
