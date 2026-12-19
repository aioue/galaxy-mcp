#!/usr/bin/env bash
# A real gnome-shell (headless, virtual monitor) on the runner, with no VM: does gxy's locked
# keyring raise gnome-shell's OWN unlock dialog (the one the rig's GNOME guest shows, not
# gcr-prompter), and can a job see it, answer it and press keys into it? Inside dbus-run-session.
set -uo pipefail
trap 'pkill -f fake-galaxy-server; pkill -f gcr-prompter; pkill -f chrome-probe; pkill -x xterm; [ "${KEEP_KEYRING:-}" ] || pkill -f gnome-keyring-daemon; pkill -x ksecretd; true' EXIT
P=$(cd "$(dirname "$0")" && pwd)
CLI=$GITHUB_WORKSPACE/typescript/packages/galaxy-cli
GXY=$CLI/dist/gxy.js
export NO_COLOR=1 GXY_NO_PROGRESS=1 XDG_CURRENT_DESKTOP=GNOME XDG_SESSION_DESKTOP=ubuntu XDG_SESSION_TYPE=wayland
unset GXY_NO_KEYRING DISPLAY
TOK_A=fake-smoke-token-A-0123456789abcdef
SHOTS=$GITHUB_WORKSPACE/shots
mkdir -p "$SHOTS"
ck() { if eval "$2"; then echo "  CHECK PASS: $1"; else echo "  CHECK FAIL: $1"; fi; }
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
ev() { gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell --method org.gnome.Shell.Eval "$1" 2>&1; }
shot() { gdbus call --session --dest org.gnome.Shell --object-path /org/gnome/Shell/Screenshot --method org.gnome.Shell.Screenshot.Screenshot false false "$SHOTS/$1.png" 2>&1; }
locked() { busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked 2>&1; }
lock() { gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets --method org.freedesktop.Secret.Service.Lock "['/org/freedesktop/secrets/collection/login']" >/dev/null 2>&1; }
PROMPT="Main.componentManager._allComponents['keyring']?._currentPrompt"
NDLG="Main.layoutManager.modalDialogGroup.get_children().filter(a=>a.visible).length"
prompt_up() { ! ev "$NDLG" | grep -q "'0'"; }

gnome-shell --version
gnome-shell --headless --unsafe-mode --virtual-monitor 1280x800 >/tmp/gs.log 2>&1 &
GS=$!
for _ in $(seq 1 60); do ev "1+1" | grep -q "'2'" && break; sleep 0.5; done
echo "Eval works: $(ev '1+1')  mode: $(ev 'Main.sessionMode.currentMode')"
echo "components: $(ev 'Object.keys(Main.componentManager._allComponents).join(",")')"
echo "prompter owner: $(gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.GetNameOwner org.gnome.keyring.SystemPrompter 2>&1)"
shot gs-0-desktop

rm -rf ~/.local/share/keyrings
eval "$(printf throwaway | gnome-keyring-daemon --unlock --components=secrets)"
sleep 1
node "$P/fake-galaxy-server.mjs" --interval 1 "$CLI/test/support/fake-galaxy.ts" "$TOK_A:fake-user" >/tmp/fake3.json 2>/dev/null &
for _ in $(seq 1 50); do [ -s /tmp/fake3.json ] && break; sleep 0.2; done
URL=$(python3 -c 'import json;print(json.load(open("/tmp/fake3.json"))["baseUrl"])')

echo "=== L3b on gnome-shell's own dialog: answered through the prompt object"
export GXY_CONFIG_DIR=$(mktemp -d)/cfg
lock; echo "  locked: $(locked)"
(printf '%s\n' "$TOK_A" | python3 "$P/tty_stderr.py" --timeout 100 -- node "$GXY" auth login --host "$URL" --with-token >/tmp/gs1.out 2>/tmp/gs1.err) &
bg=$!
t0=$(date +%s.%N)
for _ in $(seq 1 50); do prompt_up && break; sleep 0.2; done
echo "  gnome-shell prompt up after $(since "$t0") s: $(ev "!!$PROMPT")  modal: $(ev 'Main.modalCount')"
echo "  prompt text: $(ev "$PROMPT.description + ' | ' + $PROMPT.message")"
shot gs-1-prompt
ev "$PROMPT.password_actor.set_text('throwaway'); $PROMPT.complete(); 'done'"
wait $bg
tr -d '\r' </tmp/gs1.err | sed 's/^/  | /'
ck "exit 0" 'grep -q "exit=0" /tmp/gs1.err'
ck "stored in the keyring" 'grep -q "storage: keyring" "$GXY_CONFIG_DIR/hosts.yml"'
ck "unlocked" '[ "$(locked)" = "b false" ]'

echo "=== DR2 on gnome-shell: doctor with the keyring locked raises no dialog"
lock
(printf '' | python3 "$P/tty_stderr.py" --timeout 60 -- node "$GXY" doctor --json --host "$URL" >/tmp/gs2.out 2>/tmp/gs2.err) &
bg=$!
seen=0
for _ in $(seq 1 40); do prompt_up && seen=1; sleep 0.2; done
wait $bg
ck "no gnome-shell prompt during doctor" '[ $seen = 0 ]'
grep -o 'exit=[0-9]* elapsed=[0-9.]*s' /tmp/gs2.err

echo "=== L5a shape: keys from a virtual keyboard (Clutter, as a real keypress reaches the shell): Ctrl+C then Escape"
export GXY_CONFIG_DIR=$(mktemp -d)/cfg
(printf '%s\n' "$TOK_A" | python3 "$P/tty_stderr.py" --timeout 100 -- node "$GXY" auth login --host "$URL" --with-token >/tmp/gs3.out 2>/tmp/gs3.err) &
bg=$!
for _ in $(seq 1 50); do prompt_up && break; sleep 0.2; done
KEYS="const C=imports.gi.Clutter; const s=C.get_default_backend().get_default_seat(); const k=s.create_virtual_device(C.InputDeviceType.KEYBOARD_DEVICE); const t=()=>global.get_current_time()*1000;"
ev "$KEYS k.notify_keyval(t(), C.KEY_Control_L, C.KeyState.PRESSED); k.notify_keyval(t(), C.KEY_c, C.KeyState.PRESSED); k.notify_keyval(t(), C.KEY_c, C.KeyState.RELEASED); k.notify_keyval(t(), C.KEY_Control_L, C.KeyState.RELEASED); 'sent'"
sleep 2
echo "  after Ctrl+C: dialogs up: $(ev "$NDLG")  gxy running: $(pgrep -f 'gxy.js auth login' | wc -l)"
shot gs-3-after-ctrl-c
t1=$(date +%s.%N)
ev "$KEYS k.notify_key(t(), 1, C.KeyState.PRESSED); k.notify_key(t(), 1, C.KeyState.RELEASED); 'sent'"
sleep 2
echo "  2 s after an evdev Escape (keycode 1) from the virtual keyboard: dialogs up: $(ev "$NDLG")  focus: $(ev 'global.stage.get_key_focus()?.toString()')"
if prompt_up; then echo "  keypress did not close it; cancel() on the prompt instead"; ev "$PROMPT.cancel(); 'cancelled'"; fi
wait $bg
echo "  gxy ended $(since "$t1") s after Escape: $(grep -o 'exit=[0-9]* elapsed=[0-9.]*s' /tmp/gs3.err)"
tr -d '\r' </tmp/gs3.err | grep -v '^\s*$' | sed 's/^/  | /' | head -8
echo "--- gnome-shell log tail"; tail -15 /tmp/gs.log
kill $GS
