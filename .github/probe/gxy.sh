#!/usr/bin/env bash
# The real gxy binary against the real unlock dialog. $1 = gnome | kde.
# From the vitest wrapper: GXY, URL, TOK_A, TOK_B, WORK, DBUS_SESSION_BUS_ADDRESS, HOME.
set -uo pipefail
D=$1
export DISPLAY=:99
PW=throwaway
if [ "$D" = gnome ]; then RE="Unlock"; else RE="KDE Wallet"; fi
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
wins() { xdotool search --onlyvisible --name "$RE" 2>/dev/null | sort -u | tr '\n' ' '; }
act() { # window, type|escape
  xdotool windowactivate --sync "$1" 2>/dev/null || true
  if [ "$2" = type ]; then xdotool type --delay 40 "$PW"; xdotool key Return; else xdotool key Escape; fi
}
clear_dialogs() { for _ in 1 2 3 4; do local w; w=$(wins); [ -z "$w" ] && return; for x in $w; do act "$x" escape; sleep 0.7; done; done; }
lock() {
  if [ "$D" = gnome ]; then
    gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
      --method org.freedesktop.Secret.Service.Lock "['/org/freedesktop/secrets/collection/login']" >/dev/null
  else
    timeout 10 gdbus call --session --dest org.kde.ksecretd --object-path /ksecretd --method org.kde.KWallet.close kdewallet true >/dev/null
  fi
}
unlock() { # through the dialog, raised by a throwaway write
  clear_dialogs
  (timeout 30 node /tmp/kr/k.mjs set gxy:unlock u x >/dev/null 2>&1 &)
  local w=""
  for _ in $(seq 1 20); do w=$(wins); [ -n "$w" ] && break; sleep 0.5; done
  [ -n "$w" ] && act "${w%% *}" type
  sleep 2
}
gx() { GXY_CONFIG_DIR="$WORK/$1" $GXY "${@:2}"; }
scenario() { # name, type|escape|none, token, config dir name
  local name=$1 action=$2 cfg="$WORK/$4"
  printf %s "$3" >"$WORK/tok"
  echo "--- $name"
  local t0 prev="" n=0 acted=""
  t0=$(date +%s.%N)
  GXY_CONFIG_DIR=$cfg script -qec "$GXY auth login --host $URL --with-token < $WORK/tok" /dev/null >"$WORK/$name.out" 2>&1 &
  local pid=$!
  while kill -0 $pid 2>/dev/null; do
    local now; now=$(wins)
    for w in $now; do
      case " $prev " in *" $w "*) ;; *)
        n=$((n + 1)); echo "  dialog $n (window $w) up at $(since "$t0") s"
        if [ -z "$acted" ] && [ "$action" != none ]; then sleep 1; act "$w" "$action"; acted=1; echo "  $action sent at $(since "$t0") s"; now=""; fi ;;
      esac
    done
    prev=$now
    sleep 0.3
  done
  wait $pid; local rc=$?
  echo "  exit $rc after $(since "$t0") s; dialogs raised: $n; still on screen after exit: $(wins | wc -w)"
  sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g; s/\r/\n/g' "$WORK/$name.out" | grep -v '^\s*$' | sed 's/^/    | /'
  echo "    hosts.yml: $(grep -E "storage:" "$cfg/hosts.yml" 2>/dev/null | tr -s ' ' | tr '\n' ';') token lines: $(grep -c "token:" "$cfg/hosts.yml" 2>/dev/null)"
  clear_dialogs
}

echo "=== $D: gxy $($GXY --version 2>&1 | head -1)"
echo "--- unlocked: login, token, logout (L1 shape)"
printf %s "$TOK_A" | gx c0 auth login --host "$URL" --with-token 2>&1 | sed 's/^/    | /'
echo "    token reads back: $([ "$(gx c0 auth token 2>/dev/null)" = "$TOK_A" ] && echo yes || echo NO); secret-tool: $([ "$(timeout 10 secret-tool lookup service "gxy:$URL" username fake-user)" = "$TOK_A" ] && echo yes || echo NO)"
gx c0 auth logout 2>&1 | sed 's/^/    | /'

lock
scenario "L3b: locked, the password typed into the dialog" type "$TOK_A" c1
echo "    in the keyring: $([ "$(timeout 10 secret-tool lookup service "gxy:$URL" username fake-user)" = "$TOK_A" ] && echo yes || echo NO)"
gx c1 auth logout >/dev/null 2>&1

lock
scenario "L3f: locked, Escape on the dialog" escape "$TOK_A" c2

unlock
printf %s "$TOK_A" | gx c3 auth login --host "$URL" --with-token >/dev/null 2>&1
echo "seeded for L3g: $(grep -E "storage:" "$WORK/c3/hosts.yml" | tr -s ' ')"
lock
scenario "L3g: a login over a keyring login, Escape on the dialog" escape "$TOK_B" c3
unlock
echo "    old entry still in the keyring: $([ -n "$(timeout 10 secret-tool lookup service "gxy:$URL" username fake-user)" ] && echo yes || echo no)"
gx c3 auth logout >/dev/null 2>&1
timeout 10 secret-tool clear service "gxy:$URL" username fake-user 2>/dev/null

lock
scenario "L3a: locked, nobody answers" none "$TOK_A" c4
echo "=== done"
