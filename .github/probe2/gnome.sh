#!/usr/bin/env bash
# The rig's GNOME cases, with the built gxy against the real gnome-keyring 50 and its real
# gcr-prompter dialog on Xvfb. Run inside dbus-run-session. $@ = cases to run (default: all).
set -uo pipefail
trap 'pkill -f fake-galaxy-server; pkill -f gcr-prompter; pkill -f chrome-probe; pkill -x xterm; [ "${KEEP_KEYRING:-}" ] || pkill -f gnome-keyring-daemon; pkill -x ksecretd; true' EXIT
P=$(cd "$(dirname "$0")" && pwd)
CLI=$GITHUB_WORKSPACE/typescript/packages/galaxy-cli
GXY=$CLI/dist/gxy.js
export DISPLAY=:99 NO_COLOR=1 GXY_NO_PROGRESS=1
unset GXY_NO_KEYRING
PW=throwaway
TOK_A=fake-smoke-token-A-0123456789abcdef
TOK_B=fake-smoke-token-B-0123456789abcdef
TOK_C=fake-smoke-token-C-0123456789abcdef
SHOTS=$GITHUB_WORKSPACE/shots
mkdir -p "$SHOTS"
dbus-update-activation-environment DISPLAY=:99 2>/dev/null

# ---- helpers -----------------------------------------------------------------------------------
fake() {
  node "$P/fake-galaxy-server.mjs" --interval 1 --approve-on-visit --approve-delay 2 \
    "$CLI/test/support/fake-galaxy.ts" "$TOK_A:fake-user" "$TOK_B:fake-user" "$TOK_C:fake-user2" >/tmp/fake.json 2>/tmp/fake.err &
  for _ in $(seq 1 50); do [ -s /tmp/fake.json ] && break; sleep 0.2; done
  URL=$(python3 -c 'import json;print(json.load(open("/tmp/fake.json"))["baseUrl"])')
  CTL=$(python3 -c 'import json;print(json.load(open("/tmp/fake.json"))["ctlUrl"])')
  echo "fake Galaxy at $URL"
}
start_keyring() {
  rm -rf ~/.local/share/keyrings
  eval "$(printf %s "$PW" | gnome-keyring-daemon --unlock --components=secrets)"
  sleep 1
}
locked() {
  busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default \
    org.freedesktop.Secret.Collection Locked 2>&1 | awk '{print $2}'
}
lock() {
  gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
    --method org.freedesktop.Secret.Service.Lock "['/org/freedesktop/secrets/collection/login']" >/dev/null 2>&1
}
dialogs() { xdotool search --onlyvisible --name "Unlock|[Kk]eyring|Authentication" 2>/dev/null; }
ndialogs() { dialogs | wc -l; }
waitdialog() {
  local w
  for _ in $(seq 1 $(($1 * 5))); do
    w=$(dialogs | head -1)
    [ -n "$w" ] && { echo "$w"; return 0; }
    sleep 0.2
  done
  return 1
}
activate() { xdotool windowactivate --sync "$1" 2>/dev/null || xdotool windowfocus --sync "$1" 2>/dev/null; sleep 0.3; }
answer() { activate "$1"; xdotool type --delay 30 "$PW"; xdotool key Return; }
escape() { activate "$1"; xdotool key Escape; }
unlock() {
  [ "$(locked)" = false ] && return 0
  local w
  w=$(dialogs | head -1)
  if [ -z "$w" ]; then
    (timeout 40 secret-tool lookup svc dummy >/dev/null 2>&1 &)
    w=$(waitdialog 10)
  fi
  [ -n "$w" ] && answer "$w"
  sleep 1.5
  echo "  (unlock: locked=$(locked) dialogs=$(ndialogs))"
}
fresh() { GXY_CONFIG_DIR=$(mktemp -d)/cfg; export GXY_CONFIG_DIR; }
hosts() { tr '\n' ' ' <"$GXY_CONFIG_DIR/hosts.yml" 2>/dev/null; }
kr() { timeout 10 secret-tool lookup service "gxy:$URL" username "$1" 2>/dev/null; }
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
helpers() { pgrep -f keyring-child | wc -l; }
ck() { if eval "$2"; then echo "  CHECK PASS: $1"; else echo "  CHECK FAIL: $1"; fi; }
fl() { awk "BEGIN{exit !($1)}"; }
# A gxy run with stdin a pipe (the token) and stderr a terminal, in the background.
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
show() {
  echo "  --- $1 stderr:"
  tr -d '\r' <"/tmp/$1.err" | grep -a -v '^\s*$' | sed 's/^/  | /' | head -25
  echo "  --- $1 stdout:"
  sed 's/^/  | /' "/tmp/$1.out" | head -25
}
# A gxy run with every stream a pipe; sets RC and EL.
pipe() {
  local label=$1 tok=$2 t
  shift 2
  t=$(date +%s.%N)
  printf '%s\n' "$tok" | node "$GXY" "$@" >"/tmp/$label.out" 2>"/tmp/$label.err"
  RC=$?
  EL=$(since "$t")
}

# ---- cases -------------------------------------------------------------------------------------
c_L1() {
  fresh
  pipe L1 "$TOK_A" auth login --host "$URL" --with-token
  ck "login exit 0" '[ $RC = 0 ]'
  ck "says stored in keyring" 'grep -q "Token stored in the system keyring" /tmp/L1.err'
  ck "secret-tool reads the token" '[ "$(kr fake-user)" = "$TOK_A" ]'
  pipe L1t "" auth logout
  ck "logout leaves no entry" '[ -z "$(kr fake-user)" ]'
}

c_L3b() {
  fresh; lock
  echo "  locked before: $(locked)"
  bg_tty L3b "$TOK_A" auth login --host "$URL" --with-token
  w=$(waitdialog 20)
  echo "  dialog after $(since "$T0") s: ${w:-none} '$(xdotool getwindowname "$w" 2>/dev/null)'"
  import -window root "$SHOTS/L3b-dialog.png"
  [ -n "$w" ] && answer "$w"
  wait $BGPID
  show L3b
  ck "exit 0" '[ "$(ex L3b)" = 0 ]'
  ck "elapsed < 30 s ($(el L3b))" 'fl "$(el L3b) < 30"'
  ck "stored in the keyring" 'grep -q "storage: keyring" "$GXY_CONFIG_DIR/hosts.yml"'
  ck "unlocked after" '[ "$(locked)" = false ]'
  ck "secret-tool reads the token" '[ "$(kr fake-user)" = "$TOK_A" ]'
  ck "no dialog left" '[ "$(ndialogs)" = 0 ]'
  ck "no helper left" '[ "$(helpers)" = 0 ]'
  pipe x "" auth logout
}

c_L3a() {
  fresh; lock
  bg_tty L3a "$TOK_A" auth login --host "$URL" --with-token
  sleep 4
  echo "  dialogs at 4 s: $(ndialogs)"
  import -window root "$SHOTS/L3a-4s.png"
  wait $BGPID
  show L3a
  ck "exit 0" '[ "$(ex L3a)" = 0 ]'
  ck "elapsed 58..66 s ($(el L3a))" 'fl "$(el L3a) >= 58 && $(el L3a) <= 66"'
  ck "says Waiting for the system keyring" 'grep -a -q "Waiting for the system keyring" /tmp/L3a.err'
  ck "fell back to the file" 'grep -q "storage: file" "$GXY_CONFIG_DIR/hosts.yml"'
  ck "no helper left" '[ "$(helpers)" = 0 ]'
  echo "  RECORD dialogs still up after gxy exited: $(ndialogs)"
  unlock
}

c_L3c() {
  fresh; lock
  pipe L3c "$TOK_A" auth login --host "$URL" --with-token
  echo "  exit=$RC elapsed=$EL"; sed 's/^/  | /' /tmp/L3c.err
  ck "exit 0" '[ $RC = 0 ]'
  ck "elapsed 4..9 s" 'fl "$EL >= 4 && $EL <= 9"'
  ck "no Waiting notice" '! grep -q "Waiting for the system keyring" /tmp/L3c.err'
  ck "fell back to the file" 'grep -q "storage: file" "$GXY_CONFIG_DIR/hosts.yml"'
  ck "no helper left" '[ "$(helpers)" = 0 ]'
  echo "  RECORD dialogs left after the 5 s kill: $(ndialogs)"
  unlock
}

c_L3d() {
  fresh
  pipe x "$TOK_A" auth login --host "$URL" --with-token
  lock
  pipe L3dt "" auth token
  echo "  token exit=$RC elapsed=$EL"
  ck "token exit 77" '[ $RC = 77 ]'
  ck "token within 9 s" 'fl "$EL <= 9"'
  pipe L3ds "" auth status
  ck "status exit 1" '[ $RC = 1 ]'
  ck "status says token unavailable" 'grep -q "token unavailable" /tmp/L3ds.out /tmp/L3ds.err'
  echo "  RECORD dialogs after token+status: $(ndialogs)"
  for w in $(dialogs); do escape "$w"; done
  sleep 1; lock
  pipe L3dl "" auth logout
  ck "logout exit 1" '[ $RC = 1 ]'
  ck "logout says may remain" 'grep -q "may remain" /tmp/L3dl.err'
  ck "logout names the entry" "grep -q \"gxy:\$URL\" /tmp/L3dl.err"
  unlock
}

c_L3e() {
  fresh
  pipe x "$TOK_A" auth login --host "$URL" --with-token
  lock
  pipe L3e "$TOK_B" auth login --host "$URL" --with-token
  sed 's/^/  | /' /tmp/L3e.err
  ck "exit 0" '[ $RC = 0 ]'
  ck "says may still be in the system keyring" 'grep -q "may still be in the system keyring" /tmp/L3e.err'
  ck "names the entry" "grep -q \"gxy:\$URL\" /tmp/L3e.err"
  echo "  RECORD dialogs: $(ndialogs) elapsed=$EL"
  unlock
  echo "  RECORD orphan after unlock: [$(kr fake-user)]"
}

c_L3f() {
  fresh; lock
  bg_tty L3f "$TOK_A" auth login --host "$URL" --with-token
  w=$(waitdialog 20)
  echo "  dialog after $(since "$T0") s: ${w:-none}"
  t1=$(date +%s.%N)
  [ -n "$w" ] && escape "$w"
  sleep 1
  import -window root "$SHOTS/L3f-after-escape.png"
  echo "  RECORD dialogs 1 s after Escape: $(ndialogs)"
  wait $BGPID
  show L3f
  echo "  RECORD exit=$(ex L3f) elapsed=$(el L3f) (gxy ended $(since "$t1") s after the Escape)"
  ck "ended well inside gxy's own 60 s (elapsed < 30)" 'fl "$(el L3f) < 30"'
  ck "plaintext fallback said" 'grep -a -q -i "plain text\|plaintext" /tmp/L3f.err'
  ck "no helper left" '[ "$(helpers)" = 0 ]'
  echo "  RECORD locked after: $(locked)"
  unlock
}

c_L3g() {
  fresh
  pipe x "$TOK_A" auth login --host "$URL" --with-token
  lock
  bg_tty L3g "$TOK_B" auth login --host "$URL" --with-token
  w=$(waitdialog 20)
  echo "  dialog: ${w:-none}"
  [ -n "$w" ] && escape "$w"
  wait $BGPID
  show L3g
  echo "  RECORD exit=$(ex L3g) elapsed=$(el L3g)"
  ck "no silent orphan: the warning names the old entry" 'grep -a -q "may remain\|may still be in the system keyring" /tmp/L3g.err'
  ck "no helper left" '[ "$(helpers)" = 0 ]'
  unlock
  echo "  RECORD entries for fake-user after: [$(kr fake-user)]"
}

c_DR2() {
  fresh
  pipe x "$TOK_A" auth login --host "$URL" --with-token
  lock
  echo "  busctl says locked: $(locked)"
  bg_tty DR2 "" doctor --json --host "$URL"
  max=0
  for _ in $(seq 1 40); do n=$(ndialogs); [ "$n" -gt "$max" ] && max=$n; sleep 0.2; done
  import -window root "$SHOTS/DR2-8s.png"
  wait $BGPID
  show DR2
  ck "no unlock dialog during doctor (max seen $max)" '[ $max = 0 ]'
  ck "logins check warns" 'python3 -c "import json,sys; d=json.load(open(\"/tmp/DR2.out\")); sys.exit(0 if [c for c in d if c[\"id\"]==\"logins\"][0][\"status\"]==\"warn\" else 1)"'
  ck "within 10 s ($(el DR2))" 'fl "$(el DR2) <= 10"'
  ck "keyring still locked" '[ "$(locked)" = true ]'
  # The regression DR2 caught on the rig (pr260): doctor reading a locked keyring. Defeat the lock
  # probe (busctl fails) and the same run must raise the dialog, or this check proves nothing.
  mkdir -p /tmp/nobusctl && printf '#!/bin/sh\nexit 1\n' >/tmp/nobusctl/busctl && chmod +x /tmp/nobusctl/busctl
  (printf '' | PATH=/tmp/nobusctl:$PATH python3 "$P/tty_stderr.py" --timeout 60 -- node "$GXY" doctor --json --host "$URL" >/tmp/DR2neg.out 2>/tmp/DR2neg.err) &
  pid=$!
  max=0
  for _ in $(seq 1 40); do n=$(ndialogs); [ "$n" -gt "$max" ] && max=$n; sleep 0.2; done
  import -window root "$SHOTS/DR2-negative-control.png"
  wait $pid
  ck "negative control: with the lock probe broken, doctor DOES raise the dialog (max $max)" '[ $max -ge 1 ]'
  for w in $(dialogs); do escape "$w"; done
  unlock
}

c_L10() {
  # Auto-login shape: a login keyring on disk, and a daemon that never got the password.
  pkill -f gnome-keyring-daemon; sleep 1
  gnome-keyring-daemon --start --components=secrets >/dev/null; sleep 1
  echo "  locked from the start: $(locked)"
  ck "locked from the start" '[ "$(locked)" = true ]'
  fresh
  bg_tty L10 "$TOK_A" auth login --host "$URL" --with-token
  w=$(waitdialog 20)
  echo "  dialog after $(since "$T0") s: ${w:-none}"
  import -window root "$SHOTS/L10-dialog.png"
  [ -n "$w" ] && answer "$w"
  wait $BGPID
  show L10
  ck "exit 0" '[ "$(ex L10)" = 0 ]'
  ck "unlocked after" '[ "$(locked)" = false ]'
  ck "secret-tool reads the token" '[ "$(kr fake-user)" = "$TOK_A" ]'
  ck "no helper left" '[ "$(helpers)" = 0 ]'
  pipe x "" auth logout
}

c_L9d() {
  fresh
  rm -f /tmp/L9d.rc /tmp/L9d.typescript
  xterm -geometry 110x20+0+0 -e script -q -f -c "node $GXY auth login --host $URL --with-token; echo \$? > /tmp/L9d.rc" /tmp/L9d.typescript &
  for _ in $(seq 1 50); do grep -q "Paste your Galaxy API key" /tmp/L9d.typescript 2>/dev/null && break; sleep 0.2; done
  w=$(xdotool search --onlyvisible --class xterm | head -1)
  echo "  xterm window: ${w:-none}; prompt shown: $(grep -c "Paste your Galaxy API key" /tmp/L9d.typescript 2>/dev/null)"
  activate "$w"
  xdotool type --delay 40 "fake-smoke-token-A-0123456789abX"
  xdotool key BackSpace
  xdotool type --delay 40 "cdef"
  sleep 0.5
  import -window root "$SHOTS/L9d-typed.png"
  xdotool key Return
  for _ in $(seq 1 50); do [ -s /tmp/L9d.rc ] && break; sleep 0.2; done
  echo "  --- terminal transcript:"; tr -d '\r' </tmp/L9d.typescript | sed 's/^/  | /'
  ck "exit 0" '[ "$(cat /tmp/L9d.rc 2>/dev/null)" = 0 ]'
  ck "stored as meant (backspace applied)" '[ "$(kr fake-user)" = "$TOK_A" ]'
  ck "never echoed" '! grep -q "fake-smoke-token" /tmp/L9d.typescript'
  pipe x "" auth logout
}

c_L8() {
  node -e "const {createRequire}=require('node:module');const r=createRequire('$CLI/package.json');r('@napi-rs/keyring');console.log(process.arch, Object.keys(require.cache).filter(k=>k.endsWith('.node')).join(' '))"
}

c_D1() {
  # D1: the system opener (xdg-open, no desktop environment) and a real browser as the default.
  mkdir -p ~/.local/share/applications
  printf '[Desktop Entry]\nType=Application\nName=Probe Chrome\nExec=google-chrome --no-first-run --no-default-browser-check --disable-gpu --user-data-dir=/tmp/chrome-probe %%U\nMimeType=x-scheme-handler/http;x-scheme-handler/https;text/html;\n' >~/.local/share/applications/probe-chrome.desktop
  xdg-mime default probe-chrome.desktop x-scheme-handler/http x-scheme-handler/https
  echo "  default http handler: $(xdg-mime query default x-scheme-handler/http)"
  for v in D1 D12; do
    fresh
    n0=$(curl -s "$CTL/requests" | python3 -c 'import json,sys;print(len(json.load(sys.stdin)))')
    if [ $v = D1 ]; then envs=(env -u BROWSER GXY_NO_KEYRING=1); else envs=(env BROWSER=false GXY_NO_KEYRING=1); fi
    python3 "$P/ptyrun.py" --step "wait:Press Enter to open" --step "sleep:0.5" --step 'send:\r' --step "sleep:6" --timeout 60 -- "${envs[@]}" node "$GXY" auth login --host "$URL" >/tmp/$v.pty 2>&1
    import -window root "$SHOTS/$v-browser.png"
    grep -a -o '\[pty\] exit=.*' /tmp/$v.pty
    hits=$(curl -s "$CTL/requests?since=$n0" | python3 -c 'import json,sys;print([r["userAgent"][:60] for r in json.load(sys.stdin) if r["path"]=="/oauth/device" and r["method"]=="GET"])')
    echo "  $v browser visits to /oauth/device: $hits"
    ck "$v exit 0" 'grep -q "\[pty\] exit=0" /tmp/$v.pty'
    ck "$v a browser (Mozilla UA) visited /oauth/device" '[[ "$hits" == *Mozilla* ]]'
    ck "$v no 'Could not open a browser'" '! grep -q "Could not open a browser" /tmp/$v.pty'
  done
  pkill -f chrome-probe || true
}

fake
start_keyring
echo "keyring: locked=$(locked)  (busctl --user sees the session bus: $(busctl --user status >/dev/null 2>&1 && echo yes || echo no))"
cases=("$@")
[ ${#cases[@]} = 0 ] && cases=(L8 L1 L3b L3c L3d L3e L3f L3g DR2 L3a L9d D1 L10)
for c in "${cases[@]}"; do
  echo "=================== $c"
  "c_$c"
done
