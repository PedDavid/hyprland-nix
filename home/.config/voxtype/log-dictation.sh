#!/bin/sh
# post_output_command hook: append each finished dictation to a JSONL log.
# VOXTYPE_TRANSCRIPT is only set once per session by the locally patched
# voxtype (~/src/voxtype, branch transcript-hook); per-segment runs skip.
echo "$(date -Is) called len=${#VOXTYPE_TRANSCRIPT}" >> /tmp/vx-hook.log  # DEBUG
[ -n "$VOXTYPE_TRANSCRIPT" ] || exit 0
log="$HOME/.local/share/voxtype/dictation.jsonl"
jq -nc --arg t "$VOXTYPE_TRANSCRIPT" '{ts: (now|floor), text: $t}' >> "$log"
