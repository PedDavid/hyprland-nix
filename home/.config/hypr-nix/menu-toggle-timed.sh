#!/bin/sh
# TEMPORARY diagnostic wrapper for SUPER+SPACE (see hyprland.lua `menu`).
# Toggles the Quickshell menu exactly like before, and logs per press:
#   ipc    = how long `qs ipc call menu toggle` took (Quickshell main thread)
#   mapped = keypress-ish -> command-menu layer visible in Hyprland
# Slow presses (>400ms) also snapshot hyprctl latency, ESET scand CPU and top.
# Log: $XDG_RUNTIME_DIR/menu-timing.log. Remove once diagnosed.
LOG="${XDG_RUNTIME_DIR:-/tmp}/menu-timing.log"
QS="$HOME/.nix-profile/bin/qs"
CFG="$HOME/.config/hypr-nix/quickshell/shell.qml"
ms() { echo $(( ($(date +%s%N) - $1) / 1000000 )); }

t0=$(date +%s%N)
"$QS" -p "$CFG" ipc call menu toggle 2>>"$LOG"
ipc=$(ms "$t0")

# Only measure opens (closing has no layer to wait for).
n=0; mapped=-1
while [ $n -lt 300 ]; do
  if hyprctl layers 2>/dev/null | grep -q command-menu; then mapped=$(ms "$t0"); break; fi
  n=$((n + 1))
done
[ "$mapped" = -1 ] && exit 0

echo "$(date +%T.%3N) ipc=${ipc}ms mapped=${mapped}ms" >> "$LOG"
if [ "$mapped" -gt 400 ]; then
  t=$(date +%s%N); hyprctl -j version >/dev/null 2>&1; h=$(ms "$t")
  {
    echo "  SLOW: hyprctl-now=${h}ms scand=$(ps -o %cpu= -C scand | head -1) load=$(cut -d' ' -f1-3 /proc/loadavg)"
    echo "  psi-cpu: $(head -1 /proc/pressure/cpu)  psi-io: $(head -1 /proc/pressure/io)"
    top -b -n 1 -o %CPU | sed -n '8,13p' | sed 's/^/  /'
  } >> "$LOG"
fi
