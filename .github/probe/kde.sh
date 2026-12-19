#!/usr/bin/env bash
# KDE wallet (ksecretd) probes, run inside dbus-run-session. $1 = step.
set -uo pipefail
K="timeout 75 node /tmp/kr/k.mjs"
export DISPLAY=:99 QT_QPA_PLATFORM=xcb
mkdir -p shots
kw() { timeout 10 gdbus call --session --dest org.kde.ksecretd --object-path /ksecretd --method "org.kde.KWallet.$1" "${@:2}" 2>&1; }
wininfo() {
  echo "xdotool --name .:"; xdotool search --onlyvisible --name "." 2>/dev/null | while read -r w; do echo "  $w $(xdotool getwindowname "$w")"; done
  echo "wmctrl -l:"; wmctrl -l 2>&1 | sed 's/^/  /'
  echo "xwininfo tree (named):"; xwininfo -root -tree 2>/dev/null | grep -E '^\s+0x' | grep -v "has no name" | sed 's/^/  /' | head -20
  for w in $(wmctrl -l 2>/dev/null | cut -d' ' -f1); do
    echo "  props $w: $(xprop -id "$w" WM_NAME _NET_WM_NAME WM_CLASS 2>&1 | tr '\n' ';')"
    echo "  xdotool getwindowname $w: [$(xdotool getwindowname "$w" 2>&1)]"
  done
  echo "xdotool --class ksecretd: $(xdotool search --onlyvisible --class ksecretd 2>&1 | tr '\n' ' ')"
  echo "xdotool --name Wallet (not onlyvisible): $(xdotool search --name Wallet 2>&1 | tr '\n' ' ')"
}
dialog() { # seconds: the id of the wallet's window, however it can be found
  local w=""
  for _ in $(seq 1 $(($1 * 2))); do
    w=$(wmctrl -l 2>/dev/null | grep -i -E "wallet" | head -1 | cut -d' ' -f1)
    [ -n "$w" ] && break
    sleep 0.5
  done
  echo "$w"
}
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
waitfile() { for _ in $(seq 1 $(($2 * 2))); do [ -s "$1" ] && return 0; sleep 0.5; done; return 1; }

case "$1" in
wizard)
  # No wallet yet: a write raises the creation wizard. Why does xdotool not find it by name?
  rm -rf ~/.local/share/kwalletd
  (ksecretd >/tmp/ksecretd-w.log 2>&1 &)
  sleep 3
  (echo -n x | timeout 20 secret-tool store --label=probe service probe account a >/dev/null 2>&1 &)
  sleep 6
  wininfo
  echo "xdotool --name . (not onlyvisible): $(xdotool search --name "." 2>&1 | tr '\n' ' ')"
  for w in $(xwininfo -root -tree 2>/dev/null | grep -i "wallet" | grep -o -E "0x[0-9a-f]+" | sort -u); do
    echo "  $w: $(xwininfo -id "$w" 2>/dev/null | grep -E "Map State|Override" | tr -s ' ' | tr '\n' ';') $(xprop -id "$w" WM_NAME _NET_WM_NAME WM_STATE 2>&1 | tr '\n' ';' | cut -c1-200)"
  done
  echo "LC_ALL=${LC_ALL:-unset} LANG=${LANG:-unset}"
  pkill ksecretd; pkill secret-tool
  ;;
pamlogin)
  # What pam_kwallet does at login, without PAM: hand ksecretd the password's hash on a pipe and the
  # session's environment on a socket (ksecretd --pam-login <pipe fd> <socket fd>).
  rm -rf ~/.local/share/kwalletd
  python3 - <<'PY'
import hashlib, os, socket, subprocess
d = os.path.expanduser("~/.local/share/kwalletd")
os.makedirs(d, exist_ok=True)
salt = os.urandom(56)
open(d + "/kdewallet.salt", "wb").write(salt)
h = hashlib.pbkdf2_hmac("sha512", b"throwaway", salt, 50000, 56)
r, w = os.pipe()
sp = "/tmp/kwallet-env.sock"
if os.path.exists(sp):
    os.unlink(sp)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(sp)
s.listen(1)
p = subprocess.Popen(
    ["ksecretd", "--pam-login", str(r), str(s.fileno())],
    pass_fds=(r, s.fileno()),
    stdout=open("/tmp/ksecretd.log", "w"),
    stderr=subprocess.STDOUT,
    start_new_session=True,
)
os.write(w, h)
os.close(w)
c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
c.connect(sp)
c.sendall("".join("%s=%s\n" % (k, v) for k, v in os.environ.items() if "\n" not in v).encode())
c.close()
print("ksecretd --pam-login started, pid", p.pid)
PY
  sleep 4
  echo "ksecretd log:"; cat /tmp/ksecretd.log
  echo "wallets: $(kw wallets)  isOpen kdewallet: $(kw isOpen kdewallet)"
  ls -la ~/.local/share/kwalletd/
  echo "--- L1 shape: set, get, read by secret-tool, delete: no dialog expected"
  $K set gxy:probe fake-user tok-1
  $K get gxy:probe fake-user
  echo "secret-tool reads: [$(timeout 10 secret-tool lookup service gxy:probe username fake-user)]"
  wininfo
  import -window root shots/kde-1-open.png || true
  ;;
dbuspam)
  # The same through D-Bus, if ksecretd offers pamOpen there.
  rm -rf ~/.local/share/kwalletd
  (ksecretd >/tmp/ksecretd.log 2>&1 &)
  sleep 3
  gdbus introspect --session --dest org.kde.ksecretd --object-path /ksecretd 2>&1 | grep -i -A4 "pamOpen" || echo "no pamOpen on D-Bus"
  HASH=$(python3 -c '
import hashlib, os
d = os.path.expanduser("~/.local/share/kwalletd"); os.makedirs(d, exist_ok=True)
salt = os.urandom(56); open(d + "/kdewallet.salt", "wb").write(salt)
h = hashlib.pbkdf2_hmac("sha512", b"throwaway", salt, 50000, 56)
print("[" + ",".join("0x%02x" % b for b in h) + "]")')
  echo "pamOpen: $(kw pamOpen kdewallet "$HASH" 0)"
  echo "wallets: $(kw wallets)  isOpen kdewallet: $(kw isOpen kdewallet)"
  $K set gxy:probe2 fake-user tok-2
  $K get gxy:probe2 fake-user
  ;;
locked-type | locked-escape)
  # L3b / L3f shape: the wallet closed (the rig's "locked"), a write raises the password dialog.
  echo "close: $(kw close kdewallet true)  isOpen: $(kw isOpen kdewallet)"
  rm -f /tmp/k.out
  ($K set gxy:probe fake-user "tok-$1" >/tmp/k.out 2>&1) &
  w=$(dialog 15)
  echo "dialog window: ${w:-none}"
  wininfo
  import -window root "shots/kde-$1-dialog.png" || true
  [ -n "$w" ] && wmctrl -i -a "$w"
  sleep 1
  t1=$(date +%s.%N)
  if [ "$1" = locked-type ]; then xdotool type --delay 50 throwaway; xdotool key Return; else xdotool key Escape; fi
  if waitfile /tmp/k.out 70; then
    echo "$1: the call returned $(since "$t1") s after: $(cat /tmp/k.out)"
  else
    echo "$1: the call is STILL WAITING 70 s after"
  fi
  import -window root "shots/kde-$1-after.png" || true
  echo "isOpen: $(kw isOpen kdewallet)"
  pkill -f "k.mjs set" || true
  echo "a second write straight after: $(timeout 8 node /tmp/kr/k.mjs set gxy:probe fake-user again || echo "no answer in 8 s")"
  import -window root "shots/kde-$1-second-write.png" || true
  wmctrl -l 2>&1 | sed "s/^/  window: /"
  echo "ksecretd log tail:"; tail -5 /tmp/ksecretd.log
  ;;
esac
