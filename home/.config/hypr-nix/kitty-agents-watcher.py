# kitty global watcher: publish every window's OSC 7501 program status to a file.
#
# Loaded by kitty itself (`watcher` in hypr-nix/kitty.conf), so it runs inside
# kitty's process: anything slow here stalls every kitty window. It therefore
# only copies what kitty already holds -- no lookups, no subprocesses. Making
# sense of it (which chat, which Hyprland window, notifications) is the job of
# ~/.local/bin/,agent-states, which the Quickshell bar runs when the stamp
# file below changes.
#
# Writes, per kitty instance (single-instance kitty -> normally one file), under
# $XDG_STATE_HOME/agent-states/published/ (default ~/.local/state):
#   kitty-<kitty pid>.json
#     {"kitty_pid", "socket", "windows": [{"id", "pid", "wm_class", "cwd",
#      "fg": [{"pid", "cmdline"}], "program_status": [...]}]}
#   changed   (stamp the bar watches; any instance)
# Both are replaced by write-then-rename, so readers see the old or the new
# file, never a partial one. A crashed kitty leaves its file behind; readers
# skip files whose kitty pid is gone.
#
# kitty attaches watchers to a window when it creates it, so windows that were
# already open when this was loaded only report after a kitty restart.

import json
import os
from pathlib import Path

from kitty.fast_data_types import add_timer

DIR = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "agent-states" / "published"
OUT = DIR / f"kitty-{os.getpid()}.json"
STAMP = DIR / "changed"
_pending = False
_closing: set[int] = set()


def _replace(path: Path, text: str) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(text)
    os.replace(tmp, path)


def _publish(boss) -> None:
    windows = []
    for w in boss.all_windows:
        if w.destroyed or w.id in _closing:
            continue
        tm = boss.os_window_map.get(w.os_window_id)
        windows.append({
            "id": w.id,
            "pid": w.child.root_pid,
            "wm_class": tm.wm_class if tm else "",
            "cwd": w.child.current_cwd or w.child.cwd,
            "fg": [{"pid": p.get("pid"), "cmdline": p.get("cmdline", [])[:1]}
                   for p in w.child.foreground_processes],
            "program_status": w.program_status.as_list(),
        })
    DIR.mkdir(parents=True, exist_ok=True)
    _replace(OUT, json.dumps({"kitty_pid": os.getpid(), "socket": boss.listening_on,
                              "windows": windows}))
    _replace(STAMP, f"{os.getpid()} {OUT.stat().st_mtime_ns}\n")


def _schedule(boss) -> None:
    # One action fires several events (a prompt ends a command and changes the
    # status); coalesce them into one write on the next loop tick.
    global _pending
    if _pending:
        return
    _pending = True

    def run(_timer_id) -> None:
        global _pending
        _pending = False
        try:
            _publish(boss)
        finally:
            _closing.clear()

    add_timer(run, 0.05, False)


def on_load(boss, data) -> None:
    _schedule(boss)


def on_program_status_change(boss, window, data) -> None:
    _schedule(boss)


def on_cmd_startstop(boss, window, data) -> None:
    # kiro-cli starting or exiting in a window that has no status record yet.
    _schedule(boss)


def on_title_change(boss, window, data) -> None:
    # tab-title.sh renames the window; the resolver re-reads the chat's title.
    _schedule(boss)


def on_close(boss, window, data) -> None:
    _closing.add(window.id)
    _schedule(boss)
