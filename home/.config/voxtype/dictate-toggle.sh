#!/bin/sh
# ALT+SPACE (hypr-nix/hyprland.lua): toggle voxtype dictation and, alongside it,
# record a raw 16 kHz mono WAV for on-demand analysis (by a separate script,
# not part of this repo).
# PipeWire lets voxtype and pw-record share the mic.
vox="$HOME/.nix-profile/bin/voxtype"
dir="$HOME/.local/share/voxtype/audio"
pidf="${XDG_RUNTIME_DIR:-/tmp}/voxtype-rawrec.pid"

if pid=$(cat "$pidf" 2>/dev/null) && kill -0 "$pid" 2>/dev/null; then
  "$vox" record stop
  kill -TERM "$pid"   # TERM, not INT: background jobs of sh ignore SIGINT
  rm -f "$pidf"
else
  "$vox" record start
  mkdir -p "$dir"
  # Cap at audio.max_duration_secs (600) so a missed stop can't record forever.
  timeout 600 "$HOME/.nix-profile/bin/pw-record" --rate 16000 --channels 1 \
    "$dir/$(date +%Y%m%d-%H%M%S).wav" &
  echo $! > "$pidf"
fi
