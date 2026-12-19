#!/usr/bin/env bash
# Which keyring call raises each unlock dialog after an Escape? $1 = gnome | kde.
# From probe.int.test.ts: GXY, URL, TOK_A, TOK_B, WORK, DBUS_SESSION_BUS_ADDRESS, HOME. DISPLAY=:99.
set -uo pipefail
D=$1
PW=throwaway
export DISPLAY=:99
since() { python3 -c "import sys,time; print(round(time.time()-float(sys.argv[1]),1))" "$1"; }
if [ "$D" = gnome ]; then RE="Unlock"; else RE="KDE Wallet"; fi
K="timeout 30 node /tmp/kr/k.mjs"
wins() { xdotool search --onlyvisible --name "$RE" 2>/dev/null | sort -u | tr '\n' ' '; }
act() { # window, type|escape
  xdotool windowactivate --sync "$1" 2>/dev/null || true
  if [ "$2" = type ]; then xdotool type --delay 40 "$PW"; xdotool key Return; else xdotool key Escape; fi
}
clear_dialogs() { for _ in 1 2 3 4 5; do local w; w=$(wins); [ -z "$w" ] && return; for x in $w; do act "$x" escape; sleep 0.8; done; done; }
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
  ($K set gxy:unlock u x >/dev/null 2>&1 &)
  local w=""
  for _ in $(seq 1 20); do w=$(wins); [ -n "$w" ] && break; sleep 0.5; done
  [ -n "$w" ] && act "${w%% *}" type
  sleep 2
  clear_dialogs
}
entry() { $K get "gxy:$URL" fake-user 2>/dev/null; }
scenario() { # name, first|every, token, config dir
  local name=$1 mode=$2 cfg="$WORK/$4"
  printf %s "$3" >"$WORK/tok"
  echo "--- $name"
  local t0 seen="" n=0
  t0=$(date +%s.%N)
  GXY_CONFIG_DIR=$cfg GXY_DEBUG=1 script -qec "$GXY auth login --host $URL --with-token < $WORK/tok" /dev/null >"$WORK/$name.out" 2>&1 &
  local pid=$!
  (sleep 3; echo "  windows at 3 s: $(xdotool search --onlyvisible --name . 2>&1 | while read -r w; do printf '%s ' "[$(xdotool getwindowname "$w" 2>&1)]"; done)") &
  while kill -0 $pid 2>/dev/null; do
    for w in $(wins); do
      case " $seen " in *" $w "*) ;; *)
        seen="$seen $w"; n=$((n + 1)); echo "  dialog $n up at $(since "$t0") s"
        if [ "$mode" = every ] || [ $n = 1 ]; then sleep 1; act "$w" escape; echo "  Escape on dialog $n at $(since "$t0") s"; fi ;;
      esac
    done
    sleep 0.2
  done
  wait $pid
  echo "  exit $? after $(since "$t0") s; dialogs raised: $n; still on screen: $(wins | wc -w)"
  sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g; s/\r/\n/g' "$WORK/$name.out" | grep -v '^\s*$' | sed 's/^/    | /'
  clear_dialogs
}

echo "=== $D"
# E1: L3f with nothing in the keyring for this host.
lock
scenario "E1 L3f, no entry for the host" first "$TOK_A" e1

# E2: L3f with an entry already there for this host and user (one an earlier login left behind).
unlock
$K set "gxy:$URL" fake-user old-token
echo "  entry before E2: [$(entry)]"
lock
scenario "E2 L3f, an old entry for the host and user" first "$TOK_A" e2
unlock; echo "  entry after E2: [$(entry)]"; $K delete "gxy:$URL" fake-user >/dev/null

# E3 and E4: L3g, a login over a keyring login.
for m in first every; do
  unlock
  printf %s "$TOK_A" | GXY_CONFIG_DIR="$WORK/e3$m" $GXY auth login --host "$URL" --with-token >/dev/null 2>&1
  echo "  seeded: $(grep -E "storage:" "$WORK/e3$m/hosts.yml" | tr -s ' ')"
  lock
  scenario "E3 L3g, Escape on the $m dialog(s)" "$m" "$TOK_B" "e3$m"
  unlock; echo "  entry after: [$(entry)]"; $K delete "gxy:$URL" fake-user >/dev/null
done
echo "=== done"
