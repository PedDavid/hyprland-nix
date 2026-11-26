# Handoff: "Background tasks" bar widget (Quickshell)

Add a widget to the Hyprland-nix Quickshell bar
(`~/.config/hypr-nix/quickshell/shell.qml`) that shows the status of the
session's custom background tasks — a compact bar glyph that opens a popup
listing each task with a running/stopped indicator. Model it on the existing
**VPN** and **Kiro usage** widgets in the same file (bar glyph + click-toggles a
per-monitor popup with a backdrop that dismisses on outside-click). Reuse those
patterns; do not invent a new popup mechanism.

## Tasks to show (fixed list)

All are launched from the Hyprland autostart block in
`~/.config/hypr-nix/hyprland.lua` (`hl.on("hyprland.start", ...)`).

| Label            | What it is                          | Detect running by |
|------------------|-------------------------------------|-------------------|
| Bar (Quickshell) | The bar shell itself                | a process whose args contain `quickshell -p .../hypr-nix/quickshell/shell.qml` |
| Kiro poller      | kitty OSC 7501 agent poller           | **NOT a resident process** — see gotcha 1 |
| voxtype          | voice-to-text daemon                | a process matching `voxtype … daemon` (main daemon; it also spawns `voxtype-audio-bridge` and its own OSD quickshell — match the daemon) |
| nm-applet        | NetworkManager secret agent         | a process matching `nm-applet` |

## Gotchas (these are why a naive `pgrep` widget is wrong)

1. **Kiro poller is not a daemon.** `,agent-states` is invoked by the bar
   every 5s as a short-lived script (see the `agents` Item's Timer/Process in
   `shell.qml`), so it's almost never present in the process table even when
   "working." Do **not** detect it by process presence. Options:
   - Treat it as "healthy if the bar is running" (it runs *inside* the bar's
     timer), OR
   - Have it touch a heartbeat file each run (e.g.
     `~/.kiro/state/agent-poller/heartbeat`, mtime) and show healthy if the
     mtime is < ~15s old. Preferred if you want a real signal.

2. **Two quickshell instances exist.** The bar (`-p .../quickshell/shell.qml`)
   and voxtype's OSD (`-p .../voxtype-osd/quickshell`). Match the **full `-p`
   path**, not just `quickshell`, or you'll conflate them.

3. **nm-applet may legitimately be stopped** (it's only needed for VPN secret
   prompts). "Stopped" is not necessarily an error for it — consider a neutral
   rather than red indicator, or note it's optional.

## Suggested implementation

- A small poller (shell script in `~/.local/bin/`, e.g. `,bg-tasks-states`)
  that emits JSON: `[{"label":"voxtype","running":true}, ...]`, one entry per
  fixed task, using the detection rules above. The bar runs it on a Timer
  (5s is fine) exactly like the `agents` Item runs `,agent-states`, OR
  compute it inline in QML via `Process` calls if simpler.
- Bar glyph: pick a Nerd Font icon (the bar already uses "Symbols Nerd Font";
  see `vpnIcon`/`kiroIcon` for the pattern). Color it to summarize health
  (e.g. accent when all-up, amber/red when something expected-up is down —
  excluding optional ones like nm-applet).
- Popup: one row per task — a status dot (green=running, grey=stopped/optional)
  + the label. Match the Kiro-usage popup's row styling for consistency.
- Place the glyph in the bar Row next to `kiroIcon`/`vpnIcon`.

## Process-detection reference (verified 2026-09-30)

Exact forms seen in `ps`:
- Bar:        `quickshell -p ~/.config/hypr-nix/quickshell/shell.qml`
- voxtype:    `~/.nix-profile/bin/voxtype -vv daemon`
- nm-applet:  `nm-applet --indicator`
- Kiro poller: (ephemeral; not in ps between polls)

## Style / constraints (from the repo's conventions)

- The file is the Hyprland-nix bar shell; edits are picked up by Quickshell's
  file-watch on save (no restart/signal needed). A QML syntax error makes the
  whole shell fail to load, so validate after editing.
- Custom tooltips in this shell are hand-rolled (`HoverHandler` + a `Rectangle`)
  because only `QtQuick` is imported, not `QtQuick.Controls` — follow that if
  you add tooltips.
- Tokyo Night palette (already used throughout): green `#9ece6a`, amber
  `#e0af68`, red `#f7768e`, accent `#7aa2f7`, dim `#787c99`, fg `#c0caf5`,
  bg `#1a1b26`, hover `#24283b`, border `#414868`.

## Current state / relationship to existing work

The bar already has an **agent widget** (kiro sessions: idle/working/blocked)
in the Kiro-usage popup, fed by `,agent-states` (OSC 7501 program status
via `kitty @ ls`). This new "background tasks" widget is **separate**: it's about the *health of the daemons/services
themselves*, not about kiro chat sessions. Keep them distinct.
