//@ pragma IconTheme Yaru
// Minimal Quickshell bar for the "Hyprland (Nix)" session: workspaces + clock,
// plus an outline around the screen-share region while it's being shared.
// Started from ../hyprland.lua with `quickshell -p`. Kept outside
// ~/.config/quickshell so it can't collide with Omarchy's shell.
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Notifications
import Quickshell.Services.Pipewire
import Quickshell.Wayland
import QtQuick
import QtQuick.Effects

ShellRoot {
  id: root

  // Hold SUPER: keys for each window drawn around its frame (TilingHints.qml,
  // driven by the SUPER hold bind at the end of hyprland.lua).
  TilingHints {}

  // Watchdog for Quickshell's Hyprland IPC. Quickshell (0.3.2) doesn't
  // reconnect when Hyprland closes its event socket ("Hyprland event socket
  // error: PeerClosedError" in the log); the workspace list, focus and window
  // title then freeze (e.g. new workspaces never appear). We hold our own
  // connection to socket2; if it drops while Hyprland is still alive, relaunch
  // the bar (same -p path, inherited nixGL env) and quit this instance.
  readonly property string hyprEventSock: Quickshell.env("XDG_RUNTIME_DIR") + "/hypr/"
    + Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") + "/.socket2.sock"
  property bool hyprEventSeen: false
  Socket {
    id: hyprEventWatch
    path: root.hyprEventSock
    connected: true
    parser: SplitParser { onRead: _ => {} } // drain events so Hyprland never sees us as slow
    onConnectedChanged: {
      if (connected) root.hyprEventSeen = true;
      else if (root.hyprEventSeen) hyprEventRelaunch.restart();
    }
  }
  Timer {
    id: hyprEventRelaunch
    interval: 2000 // let a dying Hyprland finish exiting before deciding
    onTriggered: {
      console.warn("Hyprland event socket dropped; relaunching bar");
      Quickshell.execDetached(["sh", "-c",
        "[ -S \"$1\" ] || exit 0; hyprctl version >/dev/null 2>&1 || exit 0; sleep 1; exec quickshell -p \"$2\"",
        "qs-relaunch", root.hyprEventSock, Quickshell.shellPath("shell.qml")]);
      Qt.quit();
    }
  }

  // Bar "islands" geometry, shared so the bar's own layout and the full-screen
  // popup/toast overlays (separate PanelWindows that can't see the bar's ids)
  // agree on where the strip ends. barStrip is the reserved height; popups
  // anchor barStrip + a small gap below the screen top.
  readonly property int barGap: 4     // gap above and below each pill
  readonly property int barIslandHeight: 30
  readonly property int barSide: 10    // gap from screen edges to the outer pills (matches gaps_out)
  readonly property int barStrip: barGap * 2 + barIslandHeight // reserved bar height
  readonly property int barPopupTop: barStrip + 4 // where popups/toasts start

  property bool vpnPopupVisible: false
  property bool kiroPopupVisible: false
  property bool bgPopupVisible: false
  property bool menuVisible: false
  property bool kbPopupVisible: false
  // Workspace context menu (right-click a number in the workspaces pill).
  // Empty name = closed. Shown only on the monitor that was clicked, under
  // the clicked number (x is window-relative; the bar spans the screen).
  property string wsMenuName: ""
  property string wsMenuScreen: ""
  property real wsMenuX: 0
  property bool wsSubOpen: false // the "Move to workspace" submenu
  // Named-workspace dropdown (the chevron chip after the numbers in the
  // workspaces pill). Empty screen = closed; x is window-relative like wsMenuX.
  property string wsListScreen: ""
  property real wsListX: 0
  // Numbered workspaces show as digits in the pill; everything else (named,
  // not special) is folded into the dropdown.
  function wsIsNumbered(name) { return /^-?\d+$/.test(name); }
  readonly property var namedWorkspaces: Hyprland.workspaces.values
    .filter(w => !w.name.startsWith("special:") && !wsIsNumbered(w.name) && !wsIsSidebar(w.name))
    .sort((a, b) => a.name.localeCompare(b.name))
  readonly property var numberedWorkspaces: Hyprland.workspaces.values
    .filter(w => wsIsNumbered(w.name))
    .sort((a, b) => parseInt(a.name) - parseInt(b.name))
  // Sidebar workspaces ("sidebar:1", "sidebar:2", ...; same rule as hyprland.lua's
  // `regions`): their own group in the pill, numbered 1, 2, ... SUPER+N in
  // the sidebar tile goes to sidebar N; elsewhere to workspace N.
  function wsIsSidebar(name) { return /^sidebar:\d+$/.test(name); }
  function wsSidebarNum(name) { return parseInt(name.slice(8)); }
  function wsLabel(name) { return wsIsSidebar(name) ? "Sidebar " + wsSidebarNum(name) : "Workspace " + name; }
  readonly property var sidebarWorkspaces: Hyprland.workspaces.values
    .filter(w => wsIsSidebar(w.name))
    .sort((a, b) => wsSidebarNum(a.name) - wsSidebarNum(b.name))
  // Show a workspace in its own region (sidebar ones in the sidebar tile, the
  // rest in the main one), whichever tile has focus: hyprland.lua's regions.show.
  function wsShow(name) { wsRun(["regions.show(" + luaStr(name) + ")"]); }
  // What each Hymission tile shows, per monitor: { "DP-1": { side: "sidebar:2",
  // main: "4" } }. Empty without the plugin. Hyprland's own IPC only knows the
  // focused tile's workspace, so this is how the bar marks the other visible
  // one. Refreshed (debounced) on workspace/focus events.
  property var tileView: ({})
  Process {
    id: tilesProc
    command: ["hyprctl", "-j", "hymission-tiles-state"]
    stdout: StdioCollector { id: tilesOut; waitForEnd: true }
    onExited: () => {
      const v = {};
      try {
        const st = JSON.parse(String(tilesOut.text || ""));
        if (st.enabled) (st.tiles || []).forEach(t => {
          const name = t.activeWorkspace && t.activeWorkspace.name;
          if (!name) return;
          const m = v[t.monitor] || (v[t.monitor] = { side: "", main: "", mainWidth: -1 });
          if (root.wsIsSidebar(name)) m.side = name;
          else if (t.width > m.mainWidth) { m.main = name; m.mainWidth = t.width; }
        });
      } catch (e) { /* plugin not loaded: no tiles */ }
      root.tileView = v;
    }
  }
  Timer { id: tilesRefresh; interval: 60; running: true; onTriggered: tilesProc.running = true } // also once at start

  // Pomodoro / focus timer. Opened by a natural-language prompt ("25m Fix the
  // lists issue", see the overlay near the command menu): the duration becomes
  // the countdown, the rest the title shown in the bar pill. State lives here
  // (not in the per-monitor bar) so every bar shows the same thing. Wall-clock
  // based: `endMs` is the deadline while running, `leftSec` the frozen
  // remainder while paused, so a laggy/suspended 1s tick never drifts.
  readonly property int pomoDefaultSec: 25 * 60
  property bool pomoPromptVisible: false
  property bool pomoDrawerVisible: false
  // Left edge of the pill on each monitor's bar (screen name -> x), reported
  // by the bar so the drawer (a separate overlay window) can start under it.
  property var pomoPillLeft: ({})
  function setPomoPillLeft(name, x) {
    const o = Object.assign({}, pomoPillLeft); o[name] = x; pomoPillLeft = o;
  }
  property int pomoPromptSec: pomoDefaultSec // the duration "pill" in the prompt
  property string pomoPromptText: ""
  property string pomoPromptScreen: ""   // monitor that shows the prompt (the focused one)
  property string pomoPromptPrefill: ""  // heuristic suggestion from the previously focused window
  onPomoPromptVisibleChanged: { pomoPromptText = pomoPromptPrefill; pomoPromptSec = pomoDefaultSec; }

  // Guess a task title from the window that had focus before the prompt:
  // drop browser/editor app suffixes and leading status glyphs (✳ ◑ …), and
  // ignore titles that are just a shell prompt/path/class name.
  function pomoGuess(tl) {
    if (!tl) return "";
    let t = (tl.title || "").trim();
    t = t.replace(/\s+[-\u2013\u2014|\u00B7]\s+(Google Chrome|Chromium|Brave|Mozilla Firefox|LibreWolf|Microsoft Edge|Vivaldi|Visual Studio Code|Cursor|Kiro|Zed)$/i, "");
    t = t.replace(/^Meet - /, "");
    t = t.replace(/^[^A-Za-z0-9\u00C0-\u024F]+/, "");
    let cls = "";
    try { cls = (tl.lastIpcObject && tl.lastIpcObject["class"]) || ""; } catch (e) {}
    if (/^(kitty|foot|ghostty|alacritty)/i.test(cls) && /^([~\/]|.*@)/.test(t)) return "";
    if (t === "" || t.toLowerCase() === cls.toLowerCase() || /^(New Tab|Untitled)/i.test(t)) return "";
    return t.length > 60 ? t.slice(0, 60).trim() : t;
  }
  function openPomoPrompt() {
    pomoPromptScreen = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "";
    pomoPromptPrefill = pomoGuess(Hyprland.activeToplevel); // read BEFORE the overlay steals focus
    pomoDrawerVisible = false;
    pomoPromptVisible = true;
  }

  // "Long-running activity" auto-detection: while no task is tracked, an
  // open call window counts as being busy, so the pill shows "In a meeting"
  // instead of nagging "No focus". Title-based over *all* toplevels (not just
  // the focused one), since you're often in another window mid-call. Add a
  // regex here to cover another app.
  readonly property var meetingTitleRules: [
    /^Meet - /,                  // Google Meet in a browser ("Meet - <name> - Google Chrome")
    /^Zoom Meeting/,             // Zoom
    /\| Microsoft Teams/,        // Teams (web/desktop window title)
  ]
  readonly property bool inMeeting: {
    const ts = Hyprland.toplevels.values;
    for (let i = 0; i < ts.length; i++) {
      const t = ts[i].title || "";
      for (let j = 0; j < meetingTitleRules.length; j++)
        if (meetingTitleRules[j].test(t)) return true;
    }
    return false;
  }

  // Elapsed time in the current call. Starts when a meeting window appears;
  // a gap shorter than 30s (title flicker, rejoining) continues the same
  // call. After a shell reload mid-call it restarts from the reload.
  property real meetStartMs: 0
  property real meetEndMs: 0
  property real meetNowMs: Date.now()
  onInMeetingChanged: {
    meetNowMs = Date.now();
    if (inMeeting) { if (meetStartMs === 0 || meetNowMs - meetEndMs > 30000) meetStartMs = meetNowMs; }
    else meetEndMs = meetNowMs;
  }
  Timer { interval: 60000; running: root.inMeeting; repeat: true; onTriggered: root.meetNowMs = Date.now() } // minute resolution
  readonly property string meetElapsed: {
    const min = Math.max(1, Math.ceil((meetNowMs - meetStartMs) / 60000)); // ceil: first minute reads 1m, never 0m
    const h = Math.floor(min / 60), m = min % 60;
    return h > 0 ? h + "h" + (m > 0 ? m + "m" : "") : m + "m";
  }

  IpcHandler {
    target: "pomodoro"
    function prompt() { if (root.pomoPromptVisible) root.pomoPromptVisible = false; else root.openPomoPrompt(); }
    function toggle() { if (pomo.active) pomo.toggle(); else root.openPomoPrompt(); }
    function drawer() { root.pomoDrawerVisible = !root.pomoDrawerVisible; }
    function extend(minutes: int) { pomo.extend(Math.max(1, minutes) * 60); }
    function stop() { pomo.stop(); }            // abandon: outcome "cancelled"
    function done() { pomo.finish("finished_early"); } // finished before the timer ran out
    function start(minutes: int, title: string) { pomo.start(Math.max(1, minutes) * 60, title === "" ? "Focus" : title); }
  }

  Item {
    id: pomo
    property bool active: false     // a task is loaded (running or paused)
    property bool running: false
    property string title: ""
    property real endMs: 0
    property int leftSec: 0
    readonly property string label: {
      var t = expired ? overSec : leftSec; // overtime counts up, shown as +m:ss
      var h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), s = t % 60;
      var mm = (m < 10 ? "0" : "") + m, ss = (s < 10 ? "0" : "") + s; // always mm:ss so the pill width stays steady
      return (expired ? "+" : "") + (h > 0 ? h + ":" : "") + mm + ":" + ss;
    }

    // "25m" / "1h30m" / "90s" style pill text.
    function fmtDur(sec) {
      if (sec < 60) return sec + "s";
      var h = Math.floor(sec / 3600), m = Math.round((sec % 3600) / 60);
      return h > 0 ? h + "h" + (m > 0 ? m + "m" : "") : Math.round(sec / 60) + "m";
    }
    // Countdown for the bar chip: minutes ("24m", "1h5m"), seconds in the last minute ("45s").
    function fmtLeft(sec) {
      if (sec < 60) return sec + "s";
      var m = Math.floor(sec / 60), h = Math.floor(m / 60);
      return h > 0 ? h + "h" + (m % 60 > 0 ? (m % 60) + "m" : "") : m + "m";
    }
    readonly property string shortLabel: expired ? fmtLeft(overSec) + " over" : fmtLeft(leftSec)

    function toSec(num, unit) {
      return Math.round(parseFloat(num.replace(",", ".")) * (/^h/i.test(unit) ? 3600 : 60));
    }
    // Leading duration token ("1m Fix x"): needs trailing whitespace so we
    // don't swallow "1" while the user is still typing "15m". Returns
    // {sec, rest} or null.
    function parseLead(text) {
      var c = /^\s*(\d+)\s*h(?:r|rs|ours?)?\s*(\d+)\s*m(?:ins?|inutes?)?\s+/i.exec(text); // 1h30m
      if (c) return { sec: parseInt(c[1]) * 3600 + parseInt(c[2]) * 60, rest: text.slice(c[0].length) };
      var m =/^\s*(\d+(?:[.,]\d+)?)\s*(h|hr|hrs|hours?|m|min|mins|minutes?)\s+/i.exec(text);
      return m ? { sec: toSec(m[1], m[2]), rest: text.slice(m[0].length) } : null;
    }
    // On Enter: also accept a leading token without trailing space ("10m")
    // or a trailing one ("Fix lists 10m"). Falls back to the pill's duration.
    function submit(text, pillSec) {
      var t = text.trim(), sec = pillSec;
      var lead = parseLead(t + " ");
      if (lead) { sec = lead.sec; t = lead.rest.trim(); }
      else {
        var m = /(?:^|\s)(\d+(?:[.,]\d+)?)\s*(h|hr|hrs|hours?|m|min|mins|minutes?)$/i.exec(t);
        if (m) { sec = toSec(m[1], m[2]); t = t.slice(0, m.index).trim(); }
      }
      start(Math.max(1, Math.min(sec, 12 * 3600)), t === "" ? "Focus" : t);
    }

    // Session log: one JSON line per finished session, appended to
    // $XDG_DATA_HOME/pomodoro/sessions.jsonl (default ~/.local/share/...).
    // Fields: start/end (local ISO with offset), title, planned_sec,
    // focus_sec (running time, pauses excluded), paused_sec, outcome
    // (completed | finished_early | cancelled | replaced), extended_sec
    // (time added via Extend; overtime before finishing is part of focus_sec). A session still open when the shell
    // restarts is not logged.
    property real sessionStartMs: 0
    property int plannedSec: 0      // original plan, as logged
    property int blockSec: 0        // length of the current block (ring / "of 25m"); changes on extend
    property int extendedSec: 0     // total added via Extend
    property bool expired: false    // timer hit zero; now counting overtime until extended or finished
    property int overSec: 0
    property real pausedAccumMs: 0
    property real pausedAtMs: 0     // 0 while running
    property var logQueue: []

    function iso(ms) { // local time with UTC offset, e.g. 2026-11-09T12:37:17+00:00
      var d = new Date(ms), o = -d.getTimezoneOffset(), a = Math.abs(o);
      var z = (o < 0 ? "-" : "+") + ("0" + Math.floor(a / 60)).slice(-2) + ":" + ("0" + (a % 60)).slice(-2);
      return Qt.formatDateTime(d, "yyyy-MM-ddTHH:mm:ss") + z;
    }
    function logEnd(outcome) {
      var now = Date.now();
      var pausedMs = pausedAccumMs + (pausedAtMs ? now - pausedAtMs : 0);
      logQueue.push(JSON.stringify({
        start: iso(sessionStartMs), end: iso(now), title: title,
        planned_sec: plannedSec, extended_sec: extendedSec,
        focus_sec: Math.max(0, Math.round((now - sessionStartMs - pausedMs) / 1000)),
        paused_sec: Math.round(pausedMs / 1000),
        outcome: outcome
      }));
      drainLog();
    }
    // Queue so two quick events (replace + new) never race on one Process.
    function drainLog() {
      if (logProc.running || logQueue.length === 0) return;
      logProc.command = ["sh", "-c",
        'd="${XDG_DATA_HOME:-$HOME/.local/share}/pomodoro"; mkdir -p "$d" && printf "%s\\n" "$1" >> "$d/sessions.jsonl"',
        "sh", logQueue.shift()];
      logProc.running = true;
    }

    function start(sec, t) {
      if (active) logEnd("replaced");
      title = t; leftSec = sec; endMs = Date.now() + sec * 1000; active = true; running = true;
      sessionStartMs = Date.now(); plannedSec = sec; pausedAccumMs = 0; pausedAtMs = 0;
      blockSec = sec; extendedSec = 0; expired = false; overSec = 0;
    }
    // Add time after the timer ran out (or while running). From overtime the
    // new block starts now, so "+5" always means five more minutes from the click.
    function extend(sec) {
      if (!active || sec <= 0) return;
      if (expired) { endMs = Date.now() + sec * 1000; leftSec = sec; blockSec = sec; expired = false; overSec = 0; }
      else { endMs += sec * 1000; leftSec += sec; blockSec += sec; }
      extendedSec += sec;
    }
    function toggle() {
      if (expired) return; // overtime has no pause: extend or finish
      if (running) { leftSec = Math.max(0, Math.round((endMs - Date.now()) / 1000)); running = false; pausedAtMs = Date.now(); }
      else { endMs = Date.now() + leftSec * 1000; running = true; pausedAccumMs += Date.now() - pausedAtMs; pausedAtMs = 0; }
    }
    function finish(outcome) {
      if (active) logEnd(outcome);
      running = false; active = false; title = ""; leftSec = 0; expired = false; overSec = 0;
    }
    function stop() { finish("cancelled"); }

    Timer {
      interval: 1000; running: pomo.running; repeat: true
      onTriggered: {
        if (pomo.expired) { pomo.overSec = Math.max(0, Math.round((Date.now() - pomo.endMs) / 1000)); return; }
        pomo.leftSec = Math.max(0, Math.round((pomo.endMs - Date.now()) / 1000));
        if (pomo.leftSec <= 0) {
          // Time's up: keep the session open (overtime) so it can be extended.
          pomo.expired = true; pomo.overSec = 0;
          notifyProc.send("Time's up", pomo.title + "  \u00B7  open the pill to extend or finish");
        }
      }
    }
    Process { id: logProc; onExited: pomo.drainLog() }
    Process {
      id: notifyProc
      function send(title, body) { command = ["notify-send", "-a", "Pomodoro", title, body]; running = true; }
    }
  }

  // Active keyboard layout (us,pt with grp:alt_shift_toggle — see hyprland.lua).
  // Hyprland's `activelayout` IPC event (handled in the Connections block below)
  // carries the full keymap name, e.g. "English (US)" / "Portuguese"; we map it
  // to a short bar badge. Seeded once at startup from `hyprctl devices` since
  // the event only fires on *changes*, not on our launch.
  //
  // The layout list mirrors hyprland.lua's `kb_layout = "us,pt"` order (index is
  // what `switchxkblayout` targets); each entry's `match` recognises the keymap
  // name the event/seed reports. Keep the two in sync if you add a layout.
  property string kbLayout: "English (US)"
  readonly property var kbLayouts: [
    { index: 0, badge: "US", name: "English (US)", match: "English (US)" },
    { index: 1, badge: "PT", name: "Portuguese",   match: "Portuguese" },
  ]
  readonly property int kbActiveIndex: {
    for (let i = 0; i < kbLayouts.length; i++)
      if (kbLayout.indexOf(kbLayouts[i].match) === 0) return kbLayouts[i].index;
    return 0; // unknown keymap → assume the first (us) layout
  }
  readonly property string kbBadge: kbLayouts[kbActiveIndex].badge
  Process {
    id: kbSeedProc
    command: ["hyprctl", "devices", "-j"]
    stdout: StdioCollector { id: kbSeedOut; waitForEnd: true }
    onExited: () => {
      try {
        const kbs = (JSON.parse(String(kbSeedOut.text || "")).keyboards) || [];
        // Prefer the `main` keyboard; else the first one that carries a keymap.
        const kb = kbs.find(k => k.main && k.active_keymap) || kbs.find(k => k.active_keymap);
        if (kb) root.kbLayout = kb.active_keymap;
      } catch (e) { /* leave the default badge */ }
    }
  }
  // Switch every keyboard to a layout by index. `switchxkblayout` is its own
  // top-level hyprctl subcommand (not a config `dispatch` string), so it's
  // unaffected by this config being Lua-scripted — a plain argv works, no
  // `hyprctl eval` needed. The `activelayout` event then updates the badge.
  Process { id: kbSwitchProc }
  function kbSwitch(index) {
    kbSwitchProc.command = ["hyprctl", "switchxkblayout", "all", String(index)];
    kbSwitchProc.running = true;
    root.kbPopupVisible = false;
  }

  // Command menu ("Spotlight"): opened by SUPER+SPACE via the IpcHandler
  // below (hyprland.lua runs `qs -p … ipc call menu toggle`). The list is
  // custom actions (below) merged inline with every .desktop application, so
  // one fuzzy list covers both — like macOS Spotlight.
  //
  // Apps are enumerated and launched by j4-dmenu-desktop (in the flake), so
  // QML never parses .desktop files: `--dmenu 'cat >&3'` streams the app-name
  // list on fd3 (nothing selected → nothing launched), and feeding one name
  // back via `--dmenu 'printf %s <name>'` makes j4 launch it (correct Exec
  // field-codes / terminal handling). Both run under the host env-strip since
  // j4 and the apps it spawns are host-context, not nixGL.
  //
  // Actions carry a `run` argv; the "exit" sentinel logs out via `hyprctl
  // eval` (a `hyprctl dispatch` string would be parsed as Lua by this config,
  // same reason focusWindow uses eval). Extend the menu by adding action rows.
  // Must strip every var nixGLIntel exports (see nix-env's nixGL wrapper),
  // or menu-launched host apps inherit Nix's Mesa and break — e.g. OBS's
  // eglGetDisplay fails via a leaked __EGL_VENDOR_LIBRARY_FILENAMES. Keep this
  // list in sync with hyprland.lua's `host` helper (same five vars).
  readonly property string hostEnvStrip:
    "env -u LD_LIBRARY_PATH -u LIBGL_DRIVERS_PATH -u LIBVA_DRIVERS_PATH"
    + " -u GBM_BACKENDS_PATH -u __EGL_VENDOR_LIBRARY_FILENAMES"
  readonly property string j4: Quickshell.env("HOME") + "/.nix-profile/bin/j4-dmenu-desktop"
  // Top level is groups (Omarchy-style submenus): Enter/click opens one,
  // Esc or Backspace-on-empty goes back. A plain { name, icon, run } entry
  // here would show at the top level directly.
  readonly property var menuActions: [
   // Children are root.menuApps, looked up when shown (not copied in here, so
   // an app-list refresh doesn't rebuild every group; see refreshApps' perf note).
   { name: "Apps", icon: "\u{f003b}", apps: true },                          // md-apps
   { name: "System", icon: "\u{f0493}", children: [                          // md-cog
    // Lock (host swaylock, via env-strip — see hyprland.lua's SUPER+ESCAPE)
    // before suspending. Suspend must NOT be gated on swaylock's exit code:
    // `swaylock -f` exits non-zero when a lock can't be grabbed (e.g. one is
    // already up — "Failed to lock session"), and an earlier `&&` form then
    // silently skipped the suspend ("select Suspend, nothing happens"). So:
    // skip launching swaylock if one's already running (no double-lock, which
    // could crash the compositor), then suspend regardless with `;`. `-f`
    // still backgrounds, so the lock is up before suspend begins.
    // Only the menu path locks; lid/CLI/low-battery suspend still won't.
    { name: "Suspend",  icon: "\u{f04b2}",                                     // md-power-sleep
      run: ["sh", "-c", root.hostEnvStrip
        + " sh -c 'pgrep -x swaylock >/dev/null || swaylock -f -C "
        + Quickshell.env("HOME") + "/.config/hypr-nix/swaylock.conf; systemctl suspend'"] },
    { name: "Logout",   icon: "\u{f0343}", run: ["exit"] },                    // md-logout
    { name: "Shutdown", icon: "\u{f0425}", run: ["systemctl", "poweroff"] },  // md-power
   ] },
   { name: "Regions", icon: "\u{f056e}", children: [                         // md-view-dashboard
    // Workspace regions (Hymission tiles): left sidebar + 1080p presenter
    // mode, see ~/.local/bin/,hyprland-regionctl. It strips nixGL's env
    // itself and reports failures via notify-send (no terminal here).
    { name: "Presenter mode", icon: "\u{f0428}",                               // md-presentation
      run: [Quickshell.env("HOME") + "/.local/bin/,hyprland-regionctl", "presenter", "toggle"] },
    // Presenter mode only: float the focused window into / out of the strip
    // under the shared box (regionctl spreads strip windows side by side).
    { name: "Move window to/from strip", icon: "\u{f0bcb}",                  // md-view-split-horizontal
      run: [Quickshell.env("HOME") + "/.local/bin/,hyprland-regionctl", "strip", "toggle"] },
    { name: "Toggle sidebar", icon: "\u{f10aa}",                               // md-dock-left
      run: [Quickshell.env("HOME") + "/.local/bin/,hyprland-regionctl", "sidebar", "toggle"] },
    // Act on the window that was active before the menu opened (SUPER+F /
    // SUPER+CTRL+F do the same from the keyboard).
    { name: "Fullscreen in region", icon: "\u{f0293}",                         // md-fullscreen
      run: [Quickshell.env("HOME") + "/.local/bin/,hyprland-regionctl", "fullscreen", "region"] },
    { name: "True fullscreen", icon: "\u{f0379}",                              // md-monitor
      run: [Quickshell.env("HOME") + "/.local/bin/,hyprland-regionctl", "fullscreen", "true"] },
    { name: "Reset regions",  icon: "\u{f099b}",                               // md-restore
      run: [Quickshell.env("HOME") + "/.local/bin/,hyprland-regionctl", "reset"] },
   ] },
  ]
  // Prefix commands: a query starting with one of these keys (top level only)
  // skips normal search and shows that prefix's rows instead. rows(arg) gets
  // the text after the key, trimmed; each row is { name, icon, act } (act runs
  // after the menu closes) or { hint: true } for help text. Add a prefix by
  // adding an entry here.
  readonly property var menuPrefixes: [
    { key: ">", label: "run", icon: "\u{f018d}", rows: arg => {              // md-console
        if (!arg) return [root.menuHint("\u{f018d}", "Type a shell command…")];
        return [
          { name: "Run: " + arg, icon: "\u{f018d}",
            act: () => Quickshell.execDetached(["sh", "-c", root.hostEnvStrip + " " + arg]) },
          { name: "Run in terminal: " + arg, icon: "\u{f018d}",
            act: () => Quickshell.execDetached(root.menuKitty.concat(["--hold", "sh", "-c", arg])) },
        ];
      } },
    { key: "=", label: "calc", icon: "\u{f00ec}", rows: arg => {             // md-calculator
        if (!arg) return [root.menuHint("\u{f00ec}", "Math: 2^10, sqrt(2)*pi, 17%5…")];
        const v = root.menuCalc(arg);
        if (v === null) return [root.menuHint("\u{f00ec}", "…")];
        const s = String(Number(v.toPrecision(12)));
        return [{ name: "= " + s + "   (Enter copies)", icon: "\u{f00ec}",
                  act: () => Quickshell.execDetached(["wl-copy", "--", s]) }];
      } },
    { key: "?", label: "web", icon: "\u{f0349}", rows: arg => {              // md-magnify
        if (!arg) return [root.menuHint("\u{f0349}", "Search the web…")];
        return [{ name: "Search: " + arg, icon: "\u{f0349}",
                  act: () => Quickshell.execDetached(["sh", "-c", root.hostEnvStrip
                    + " xdg-open \"$1\"", "sh",
                    "https://www.google.com/search?q=" + encodeURIComponent(arg)]) }];
      } },
    { key: "@", label: "windows", icon: "\u{f05b2}", rows: arg => {          // md-window-restore
        const q = arg.toLowerCase();
        return Hyprland.toplevels.values
          .filter(t => t.address && t.workspace && !t.workspace.name.startsWith("special:"))
          .map(t => {
            let cls = "";
            try { cls = (t.lastIpcObject && t.lastIpcObject["class"]) || ""; } catch (e) {}
            return { t: t, cls: cls };
          })
          .filter(x => (x.t.title + " " + x.cls).toLowerCase().includes(q))
          .map(x => ({ name: x.t.title || x.cls, crumb: x.t.workspace.name,
                       app: true, iconName: x.cls.toLowerCase(),
                       act: () => root.focusWindow("0x" + String(x.t.address).replace(/^0x/, ""), "", "") }));
      } },
  ]
  readonly property var menuKitty: [Quickshell.env("HOME") + "/.nix-profile/bin/nixGLIntel",
    "kitty", "--config", Quickshell.env("HOME") + "/.config/hypr-nix/kitty.conf"]
  function menuHint(icon, text) { return { name: text, icon: icon, hint: true }; }
  // Tiny calculator: digits, operators and Math's own functions/constants
  // only (sqrt, sin, log, pi, e, …); ^ is power. null when it doesn't parse.
  function menuCalc(expr) {
    if (!/^[0-9a-z+\-*\/%^().,\s]*$/i.test(expr)) return null;
    let bad = false;
    const js = expr.replace(/\^/g, "**").replace(/[a-z]+/gi, w => {
      const k = w.toLowerCase();
      if (k === "pi") return "Math.PI";
      if (k === "e") return "Math.E";
      if (typeof Math[k] === "function") return "Math." + k;
      bad = true; return w;
    });
    if (bad) return null;
    try {
      const v = Function('"use strict"; return (' + js + ");")();
      return typeof v === "number" && isFinite(v) ? v : null;
    } catch (e) { return null; }
  }
  property var menuApps: [] // [{ name, icon, app: true }], filled by appListProc
  // Every runnable action, each child tagged with its group (`crumb`, shown as
  // a dim "System ›" prefix), so a top-level search still reaches it in one
  // step ("susp" + Enter suspends).
  readonly property var menuLeaves: menuActions.reduce((acc, g) => acc.concat(g.apps ? []
    : g.children ? g.children.map(c => Object.assign({ crumb: g.name }, c)) : [g]), [])
  function menuIsGroup(e) { return !!(e && (e.children || e.apps)); }
  // What a top-level query searches: groups, then their actions, then apps
  // (apps stay searchable from the top: launching one is still one step).
  readonly property var menuItems: menuActions.filter(g => menuIsGroup(g))
    .concat(menuLeaves).concat(menuAppsTagged)
  // Apps as top-level search hits, prefixed "Apps ›" like the other groups.
  // Rebuilt only when menuApps actually changes (see refreshApps).
  readonly property var menuAppsTagged: menuApps.map(a => Object.assign({ crumb: "Apps" }, a))

  // Enumerate apps once at startup and refresh on open (throttled; catches
  // newly-installed apps). The helper emits "Name<TAB>Icon" per app — j4 gives
  // the authoritative, filtered name list, annotated with each app's Icon=
  // from its .desktop file (theme name or absolute path; Quickshell.iconPath
  // resolves both, see the row below). Runs under the host env-strip since j4
  // is host-context. Lives as a script (like the ~/.local/bin/,* helpers)
  // rather than inline, to avoid nested shell-quoting in QML.
  readonly property string appListHelper:
    Quickshell.env("HOME") + "/.config/hypr-nix/quickshell/list-apps"
  // j4 --wrapper for launches: Nix-built apps get nixGL's env back (see the script).
  readonly property string appLaunchWrapper:
    Quickshell.env("HOME") + "/.config/hypr-nix/quickshell/launch-app"
  //
  // Perf: the helper forks ~200 processes (~1s), and swapping menuApps rebuilds
  // every visible row (sync Quickshell.iconPath lookups on the GUI thread). Done
  // on every open it competed with the overlay's first frame and froze typing
  // ~1s in ("SUPER+SPACE sometimes slow"). So: refresh at most once a minute,
  // start it after the menu has drawn (appListDelay), and leave menuApps alone
  // when the output is unchanged.
  property string menuAppsRaw: ""
  property real menuAppsAt: 0
  function refreshApps() {
    if (appListProc.running || Date.now() - menuAppsAt < 60000) return;
    appListDelay.restart();
  }
  Timer { id: appListDelay; interval: 400; onTriggered: appListProc.running = true }
  Process {
    id: appListProc
    command: ["sh", "-c", root.hostEnvStrip + " " + root.appListHelper]
    stdout: StdioCollector { id: appListOut; waitForEnd: true }
    onExited: () => {
      root.menuAppsAt = Date.now();
      const raw = String(appListOut.text || "");
      if (raw === root.menuAppsRaw) return;
      root.menuAppsRaw = raw;
      const apps = [];
      for (const line of raw.split("\n")) {
        if (!line) continue;
        const tab = line.indexOf("\t");
        const name = (tab < 0 ? line : line.slice(0, tab)).trim();
        const icon = tab < 0 ? "" : line.slice(tab + 1).trim();
        if (name.length > 0) apps.push({ name: name, iconName: icon, app: true });
      }
      root.menuApps = apps;
    }
  }
  Component.onCompleted: { appListProc.running = true; kbSeedProc.running = true; if (inMeeting) meetStartMs = Date.now(); }

  // Run a menu item, then close. Apps launch by feeding their exact name back
  // to j4; the "exit" action logs out via eval; other actions run their argv.
  // Every launch is execDetached, NOT a shared Process: j4 execs the app in
  // place, so a reused Process stays "running" for the app's whole lifetime
  // and `running = true` is then a no-op: after opening one app (e.g. Chrome)
  // from the menu, every later pick silently did nothing.
  function runEntry(entry) {
    if (menuIsGroup(entry)) { menuOpenGroup(entry); return; }
    if (entry && entry.hint) return; // prefix help row: nothing to run yet
    root.menuVisible = false;
    if (!entry) return;
    if (entry.act) { entry.act(); return; } // prefix-command rows (menuPrefixes)
    let cmd;
    if (entry.app) {
      // Escape single quotes for the printf inside sh -c.
      const safe = entry.name.replace(/'/g, "'\\''");
      cmd = ["sh", "-c",
        hostEnvStrip + " " + j4 + " --wrapper='" + appLaunchWrapper + "'"
        + " --dmenu 'printf \"%s\\n\" '\\''" + safe + "'\\'''"];
    } else if (entry.run && entry.run.length > 0) {
      cmd = entry.run[0] === "exit"
        ? ["hyprctl", "eval", "hl.dispatch(hl.dsp.exit())"]
        : entry.run;
    } else return;
    Quickshell.execDetached(cmd);
  }

  // Show the menu on the focused monitor only (like the Pomodoro prompt): one
  // layer surface to create instead of one per screen, and no fight between
  // copies over exclusive keyboard focus (qt.qpa.wayland.textinput warnings).
  property string menuScreen: ""
  function openMenu() {
    menuScreen = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "";
    menuVisible = true;
    refreshApps();
  }

  // IPC surface for the keybind: `qs -p <shell.qml> ipc call menu toggle`.
  IpcHandler {
    target: "menu"
    function toggle() { if (root.menuVisible) root.menuVisible = false; else root.openMenu(); }
    function show() { root.openMenu(); }
    function close() { root.menuVisible = false; }
  }

  // Region share highlight, three signals:
  // - live: xdph's PipeWire video node is linked to a consumer (the browser).
  //   The node itself outlives the share (goes idle, unlinked), and
  //   Hyprland's `screencast` 1/0 event flips to 0 whenever frames stop
  //   flowing mid-share, so neither works on its own.
  // - what: the type in the last `screencast` "1,<type>" event. The picker's
  //   window/monitor previews come first, the real share's type last.
  // - where: ~/.local/bin/,share-region (the picker's region command) writes
  //   "<monitor>@x,y,w,h" to $XDG_RUNTIME_DIR/share-region.
  readonly property bool shareLive: Pipewire.linkGroups.values.some(
    g => g.source && g.source.name.includes("xdg-desktop-portal-hyprland"))
  property string shareType: ""
  // shot-ui screen recording (see ~/src/shot-ui): unix start time, 0 when idle
  property real recStart: 0
  property real recPausedAt: 0   // > 0 while paused
  property real recNow: Date.now() / 1000
  property var shareRegion: null // { output, x, y, w, h }
  // Presenter mode (,hyprland-regionctl): true while its state.json has a
  // `presenter` snapshot. Polled with the recording file below (regionctl
  // replaces the file by rename, which a FileView watch would lose).
  property bool presenterActive: false
  // Presenter mode's 1920x1080 box (,hyprland-regionctl), outlined amber while
  // armed and red once a region share is live. regionctl pushes it over IPC
  // (`presenter set/clear`); the file only seeds it when the shell (re)starts.
  property var presenterRegion: null // { output, x, y, w, h }
  readonly property bool shareRegionLive: shareLive && shareType === "region"
  readonly property var highlight: shareRegionLive ? shareRegion : presenterRegion
  readonly property color highlightColor: shareRegionLive ? "#f7768e" : "#e0af68"
  function parseRegion(str) {
    const m = String(str || "").trim().match(/^(.+)@(-?\d+),(-?\d+),(\d+),(\d+)$/);
    return m ? { output: m[1], x: +m[2], y: +m[3], w: +m[4], h: +m[5] } : null;
  }
  IpcHandler {
    target: "presenter"
    function set(region: string) { root.presenterRegion = root.parseRegion(region); }
    function clear() { root.presenterRegion = null; }
  }
  FileView {
    id: presenterRegionFile
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/presenter-region"
    blockLoading: true
    printErrors: false // absent unless presenter mode is on
    Component.onCompleted: root.presenterRegion = root.parseRegion(text())
  }

  onShareLiveChanged: if (!shareLive) shareType = ""

  // VPN: NetworkManager connection list + toggle, the same job GNOME's
  // quick-settings VPN section does, driven via nmcli (NM's own CLI, same
  // backend). Scope is deliberately the quick toggle only — creating/editing
  // a profile hands off to nm-connection-editor rather than re-implementing
  // the editor here. nmcli conventions (--escape yes, STATE parsing,
  // up/down uuid, poll + settle-refresh) follow the omarchy-plugin-vpn
  // widget, trimmed to NM VPN/wireguard (no Tailscale/import/creds).
  //
  // Known ceiling: state is polled on a timer (nmcli has no cheap push here);
  // toggles trigger an immediate settle-refresh so the UI doesn't wait a full
  // interval. Upgrade path if it ever matters: parse `nmcli monitor`.
  Item {
    id: vpn
    property var connections: [] // [{ uuid, name, active, connecting }]
    property bool busy: false
    property string lastError: ""
    readonly property bool anyActive: connections.some(c => c.active)

    function refresh() { if (!listProc.running) listProc.running = true }

    function toggle(conn) {
      if (vpn.busy || !conn) return;
      vpn.busy = true;
      toggleProc.command = ["nmcli", "connection", conn.active ? "down" : "up", "uuid", conn.uuid];
      toggleProc.running = true;
    }

    function configure() {
      editorProc.running = true;
    }

    Timer { interval: 10000; running: true; repeat: true; triggeredOnStart: true; onTriggered: vpn.refresh() }
    Timer { id: settle; interval: 700; onTriggered: vpn.refresh() } // after a toggle, before the connection has settled

    // NAME can contain ":"; --escape yes backslash-escapes it so the field
    // split stays correct, then we unescape "\:" back in the name.
    Process {
      id: listProc
      command: ["nmcli", "-t", "--escape", "yes", "-f", "UUID,NAME,TYPE,STATE", "connection", "show"]
      stdout: StdioCollector { id: listOut; waitForEnd: true }
      onExited: exitCode => {
        if (exitCode !== 0) { vpn.connections = []; return; }
        const out = [];
        for (const line of String(listOut.text || "").split("\n")) {
          if (!line) continue;
          const p = line.split(":");
          if (p.length < 4) continue;
          if (p[2] !== "vpn" && p[2] !== "wireguard") continue;
          out.push({ uuid: p[0], name: p[1].replace(/\\:/g, ":"),
                     active: p[3] === "activated", connecting: p[3] === "activating" });
        }
        vpn.connections = out;
      }
    }

    Process {
      id: toggleProc
      command: []
      stderr: StdioCollector { id: toggleErr; waitForEnd: true }
      onExited: exitCode => {
        vpn.busy = false;
        // A VPN needing credentials NM hasn't cached fails here — the editor
        // is where you'd fix that. Surface the reason in the popup rather
        // than swallowing it.
        vpn.lastError = exitCode !== 0 ? String(toggleErr.text || "").trim() : "";
        settle.restart();
      }
    }

    Process { id: editorProc; command: ["nm-connection-editor"] }
  }

  // Camera/mic privacy indicator: shows a glyph in the bar whenever something
  // is actively capturing audio-in or video-in.
  //
  // Mic: PipeWire is the hub for audio here, so we poll `pw-dump` for a
  // capture *stream* — media.class "Stream/Input/Audio". A stream node exists
  // only while an app holds the capture open, so its presence is the signal.
  //
  // Camera: a PipeWire video stream ("Stream/Input/Video") only appears for
  // apps that capture *through* PipeWire (the camera portal — browsers, etc.).
  // Most apps open the webcam directly via V4L2 (/dev/video*) and never create
  // a PipeWire stream, so pw-dump alone misses them (empirically: an OBSBOT in
  // a meeting shows an open /dev/video4 but no Stream/Input/Video). So camera
  // is the OR of two checks: the pw-dump stream (camPw) and `fuser /dev/video*`
  // reporting any process with a video node open (camV4l2). fuser is what the
  // kernel itself knows, so it catches the V4L2 path PipeWire can't see.
  // Output streams (playback) are ignored.
  //
  // Known ceiling: both polled every 2s (one-shot snapshots; no push without a
  // long-running `pw-mon`). So the indicator can lag reality by up to ~2s —
  // fine for a privacy tell-tale. Upgrade path if that matters: long-run
  // `pw-mon` for audio and inotify/udev on /dev/video* for the camera.
  Item {
    id: capture
    property bool micActive: false
    property bool camPw: false    // camera seen via a PipeWire video stream
    property bool camV4l2: false  // camera seen via an open /dev/video* (fuser)
    readonly property bool camActive: camPw || camV4l2
    readonly property bool anyActive: micActive || camActive

    function refresh() {
      if (!dumpProc.running) dumpProc.running = true
      if (!v4l2Proc.running) v4l2Proc.running = true
    }

    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true; onTriggered: capture.refresh() }

    Process {
      id: dumpProc
      command: ["pw-dump"]
      stdout: StdioCollector { id: dumpOut; waitForEnd: true }
      onExited: exitCode => {
        if (exitCode !== 0) { capture.micActive = false; capture.camPw = false; return; }
        let mic = false, cam = false;
        try {
          const arr = JSON.parse(String(dumpOut.text || "[]"));
          for (const o of arr) {
            const props = (o.info && o.info.props) || {};
            const mc = props["media.class"] || "";
            if (mc === "Stream/Input/Audio") mic = true;
            else if (mc === "Stream/Input/Video") cam = true;
          }
        } catch (e) { /* malformed snapshot: leave last known state */ return; }
        capture.micActive = mic;
        capture.camPw = cam;
      }
    }

    // V4L2 path: fuser prints a line (PIDs) only when some process holds a
    // /dev/video* node open, and exits 1 when none do. So "produced any
    // stdout" is the signal; we don't parse the PIDs. The glob is shell-
    // expanded, hence `sh -c`. 2>/dev/null drops fuser's device-name banner
    // (which it writes to stderr).
    Process {
      id: v4l2Proc
      command: ["sh", "-c", "fuser /dev/video* 2>/dev/null"]
      stdout: StdioCollector { id: v4l2Out; waitForEnd: true }
      onExited: () => { capture.camV4l2 = String(v4l2Out.text || "").trim().length > 0 }
    }
  }

  // Kiro usage, after Omarchy's "agents" bar widget: a bar glyph that turns
  // red near a limit, and a popup with the plan, a meter per usage limit and
  // the reset date. kiro-cli has no usage subcommand or API, so this runs the
  // /usage slash command headless (`kiro-cli chat --v2 --output-format
  // stream-json /usage`: ~2s, no model turn; v3 would forward it to the model
  // as a prompt) and parses the text it prints, which is the
  // same text /usage shows in a chat:
  //   Estimated Usage | resets on 2026-10-01 | KIRO POWER
  //   Credits (5609.38 of 10000 covered in plan), 56.1%
  //   Your plan is managed by your organization's administrator.
  // Lines the parser doesn't recognise are shown verbatim, so a format change
  // degrades to plain text rather than breaking the widget.
  //
  // Each run creates an empty chat session, deleted right after by the id in
  // the stream so they don't pile up in /chat. It runs from $XDG_RUNTIME_DIR:
  // not $HOME (the fast agent's home-check hook objects to that) and not a
  // project, whose /chat list a leaked session (reload mid-run) would clutter.
  //
  // Known ceiling: polled (every 15 min, and when the popup opens on data older
  // than a minute) and scraped from human-readable output. Upgrade path: a
  // machine-readable usage command, if kiro-cli ever ships one.
  onKiroPopupVisibleChanged: if (kiroPopupVisible && Date.now() - kiro.updatedMs > 60000) kiro.refresh()

  Item {
    id: kiro
    property bool available: false // kiro-cli has answered once; the bar icon hides until then
    property string plan: ""
    property var limits: [] // [{ name, used, limit, pct }]; pct -1 = no cap (pooled credits)
    property var notes: [] // lines the parser didn't recognise, verbatim
    property string resetText: ""
    property string lastError: "" // last refresh failed; the numbers are from the one before
    property double updatedMs: 0
    readonly property bool busy: usageProc.running
    readonly property bool alarming: limits.some(l => l.pct >= 90) // Omarchy's threshold

    // Host-built binary: same nixGL env strip as the fuzzel entry.
    readonly property var host: root.hostEnvStrip.split(" ")
    readonly property string bin: Quickshell.env("HOME") + "/.local/bin/kiro-cli"

    function refresh() { if (!usageProc.running) usageProc.running = true }
    function fmt(n) { return String(Math.round(n * 100) / 100) }

    function parse(text) {
      const num = s => Number(s.replace(/,/g, ""));
      const out = { plan: "", reset: null, limits: [], notes: [] };
      for (const raw of String(text || "").split("\n")) {
        const line = raw.trim();
        let m;
        if (!line) continue;
        if (/^Estimated Usage\b/.test(line)) {
          for (const part of line.split(" | ").slice(1)) {
            if ((m = part.match(/^resets on (\d{4})-(\d\d)-(\d\d)$/)))
              out.reset = new Date(+m[1], m[2] - 1, +m[3]); // local midnight: a day-level countdown
            else // "KIRO POWER" -> "Kiro Power"; mixed-case names are left alone
              out.plan = part !== part.toUpperCase() ? part
                : part.toLowerCase().replace(/(^|\s)\S/g, c => c.toUpperCase());
          }
        } else if ((m = line.match(/^(.+?) \(([\d.,]+) of ([\d.,]+) covered in plan\)/))) {
          const used = num(m[2]), limit = num(m[3]);
          out.limits.push({ name: m[1], used, limit, pct: limit > 0 ? used / limit * 100 : 0 });
        } else if ((m = line.match(/^(.+?) \(([\d.,]+) used\)/))) {
          out.limits.push({ name: m[1], used: num(m[2]), limit: 0, pct: -1 });
        } else {
          out.notes.push(line);
        }
      }
      return out;
    }

    function resetLabel(date) {
      if (!date) return "";
      const today = new Date();
      today.setHours(0, 0, 0, 0);
      const days = Math.round((date - today) / 86400000); // round: DST days aren't 24h
      return "Resets " + Qt.formatDate(date, "ddd d MMM")
        + (days === 0 ? " \u00b7 today" : days === 1 ? " \u00b7 tomorrow"
           : days > 1 ? " \u00b7 in " + days + " days" : "");
    }

    // stdout is JSON Lines: every event carries the session id, and
    // runFinished carries the text /usage printed.
    function finish(exitCode, out, err) {
      let sid = "", text = "";
      for (const line of out.split("\n")) {
        let ev = null;
        try { ev = JSON.parse(line); } catch (e) {}
        if (!ev || typeof ev !== "object") continue;
        kiro.available = true;
        const d = ev.data || {};
        if (!sid && /^(sess_)?[0-9a-f-]{36}$/i.test(String(d.sessionId))) sid = d.sessionId; // sess_ = v3 ids
        if (ev.type === "runFinished") text = String(d.finalText || "");
      }
      // Detached, so a shell reload can't cut the cleanup short.
      if (sid) Quickshell.execDetached(kiro.host.concat([kiro.bin, "chat", "--delete-session", sid]));

      const u = kiro.parse(text);
      if (u.limits.length === 0) {
        kiro.lastError = u.notes[0] || (exitCode === 124 ? "kiro-cli timed out"
          : err.trim().split("\n").pop() || "kiro-cli exited with code " + exitCode);
        return;
      }
      kiro.plan = u.plan;
      kiro.limits = u.limits;
      kiro.notes = u.notes;
      kiro.resetText = kiro.resetLabel(u.reset);
      kiro.lastError = "";
      kiro.updatedMs = Date.now();
    }

    Timer { interval: 15 * 60 * 1000; running: true; repeat: true; triggeredOnStart: true; onTriggered: kiro.refresh() }

    Process {
      id: usageProc
      // --v2: the v3 engine (default since kiro-cli 3.x) sends a headless
      // "/usage" to the model as a plain prompt instead of running it.
      command: kiro.host.concat(["timeout", "60", kiro.bin, "chat", "--v2", "--output-format", "stream-json", "/usage"])
      workingDirectory: Quickshell.env("XDG_RUNTIME_DIR")
      stdout: StdioCollector { id: usageOut; waitForEnd: true }
      stderr: StdioCollector { id: usageErr; waitForEnd: true }
      onExited: exitCode => kiro.finish(exitCode, String(usageOut.text || ""), String(usageErr.text || ""))
    }

    // Parser self-check on every load, against real /usage output plus the
    // no-cap form from Kiro's docs. Fails as "Assertion failed" in the log.
    Component.onCompleted: {
      const u = kiro.parse("Estimated Usage | resets on 2026-10-01 | KIRO POWER\n"
        + "Credits (5609.38 of 10000 covered in plan), 56.1%\n"
        + "Agentic requests (320.00 used)\n"
        + "Your plan is managed by your organization's administrator.\n");
      console.assert(u.plan === "Kiro Power" && +u.reset === +new Date(2026, 9, 1)
        && u.limits.length === 2 && u.limits[0].used === 5609.38 && u.limits[0].limit === 10000
        && u.limits[1].pct === -1 && u.notes.length === 1, "kiro: /usage parser self-check failed");
    }
  }

  // `qs -p <shell.qml> ipc call kiro toggle|refresh|status`; status is the
  // parsed state the popup renders, as JSON.
  IpcHandler {
    target: "kiro"
    function toggle() { root.kiroPopupVisible = !root.kiroPopupVisible; }
    function refresh() { kiro.refresh(); }
    function status(): string {
      return JSON.stringify({ plan: kiro.plan, limits: kiro.limits, reset: kiro.resetText,
                              notes: kiro.notes, error: kiro.lastError, updatedMs: kiro.updatedMs });
    }
  }

  // shot-ui writes the recording's start time here and resets it to 0 on stop.
  FileView {
    id: recFile
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/shot-recording"
    blockLoading: true
    printErrors: false // absent until the first recording
  }
  Timer {
    interval: 1000; running: true; repeat: true; triggeredOnStart: true
    onTriggered: {
      recFile.reload();
      // "<start> running" | "<start> paused <pausedAt>" | "0"
      const tok = recFile.text().trim().split(/\s+/);
      const t = parseInt(tok[0]);
      root.recStart = t > 0 ? t : 0;
      root.recPausedAt = (root.recStart > 0 && tok[1] === "paused") ? (parseInt(tok[2]) || 0) : 0;
      root.recNow = Date.now() / 1000;

      regionStateFile.reload();
      try { root.presenterActive = !!JSON.parse(regionStateFile.text() || "{}").presenter; }
      catch (e) { /* mid-write: keep last value */ }
    }
  }

  FileView {
    id: regionStateFile
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/hypr-regionctl/state.json"
    blockLoading: true
    printErrors: false // absent until regionctl first runs
  }

  FileView {
    id: shareRegionFile
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/share-region"
    blockLoading: true
    printErrors: false // absent until the first region share
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (/^(workspace|focusedmon|createworkspace|destroyworkspace|renameworkspace|activewindow|moveworkspace)/.test(event.name))
        tilesRefresh.restart();
      if (event.name === "activelayout") {
        // data is "KEYBOARDNAME,LAYOUTNAME"; the layout name itself may contain
        // commas (e.g. "English (US), intl."), so split once and keep the rest.
        const comma = event.data.indexOf(",");
        if (comma !== -1) root.kbLayout = event.data.slice(comma + 1);
        return;
      }
      if (event.name !== "screencast") return;
      const [on, type] = event.data.split(",");
      if (on !== "1") return;
      root.shareType = type;
      if (type !== "region") return;
      shareRegionFile.reload();
      const m = shareRegionFile.text().trim().match(/^(.+)@(-?\d+),(-?\d+),(\d+),(\d+)$/);
      root.shareRegion = m ? { output: m[1], x: +m[2], y: +m[3], w: +m[4], h: +m[5] } : null;
    }
  }

  // Four thin layer surfaces just outside the region (not one full-screen
  // transparent overlay), so nothing of ours sits on top of the captured
  // pixels. Region coords are global (slurp), layer margins monitor-local.
  Variants {
    model: ["top", "bottom", "left", "right"]

    PanelWindow {
      required property string modelData
      readonly property var region: root.highlight
      readonly property var output: region ? Quickshell.screens.find(s => s.name === region.output) : null
      readonly property int outline: 3
      readonly property int rx: region && output ? region.x - output.x : 0
      readonly property int ry: region && output ? region.y - output.y : 0
      readonly property bool horizontal: modelData === "top" || modelData === "bottom"

      visible: output !== null && output !== undefined
      screen: output ?? Quickshell.screens[0]
      anchors { top: true; left: true }
      margins {
        left: !region ? 0 : modelData === "right" ? rx + region.w : rx - outline
        top: !region ? 0 : modelData === "top" ? ry - outline : modelData === "bottom" ? ry + region.h : ry
      }
      implicitWidth: horizontal ? (region ? region.w : 0) + 2 * outline : outline
      implicitHeight: horizontal ? outline : (region ? region.h : 1)
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "share-highlight"
      color: root.highlightColor // red while sharing, amber = presenter armed
      mask: Region {} // click-through
    }
  }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: bar
      required property var modelData
      screen: modelData
      anchors { top: true; left: true; right: true }
      // "Islands" look: the bar window itself is transparent and reserves a
      // strip; each content group floats in its own rounded pill inside it.
      // Geometry is shared on root (see barGap/barIslandHeight/barSide there)
      // so the popup overlays anchor to the same strip height.
      implicitHeight: root.barStrip
      color: "transparent"

      SystemClock {
        id: clock
        precision: SystemClock.Minutes
      }

      // Left island: workspaces.
      Rectangle {
        id: leftIsland
        anchors.left: parent.left
        anchors.leftMargin: root.barSide
        anchors.verticalCenter: parent.verticalCenter
        height: root.barIslandHeight
        width: wsRow.implicitWidth + 40 // 20px padding each side
        radius: 10
        color: "#d9000000" // black at ~85% — wallpaper faintly shows through (Islands look)
        border.width: 1
        border.color: "#c0caf540" // cool hairline (Tokyo Night fg @ ~25%): subtle but neutral, not warm

        Row {
          id: wsRow
          anchors.centerIn: parent
          spacing: 10

          // One workspace number. Shared by the sidebar group and the main
          // numbers. Blue + bold = focused; dim blue = visible in the other
          // tile (Hymission). Click shows it in its own region (wsShow),
          // right-click opens its context menu (the popup overlay further down).
          Component {
            id: wsNumDelegate

            Text {
              id: wsNum
              required property var modelData
              readonly property var view: root.tileView[bar.modelData.name] || null
              readonly property bool shown: view !== null && (view.side === modelData.name || view.main === modelData.name)
              text: root.wsIsSidebar(modelData.name) ? root.wsSidebarNum(modelData.name) : modelData.name
              readonly property bool hot: wsNumMouse.containsMouse
                || (root.wsMenuName === modelData.name && root.wsMenuScreen === bar.modelData.name)
              color: modelData.focused ? "#7aa2f7" : hot ? "#c0caf5" : shown ? "#997aa2f7" : "#787c99"
              Behavior on color { ColorAnimation { duration: 120 } }
              font.pixelSize: 15
              font.bold: modelData.focused

              // Hover chip: a soft rounded tile behind the number (z < 0 draws
              // under the text), so hover reads even with the cursor on top.
              Rectangle {
                z: -1
                anchors.centerIn: parent
                width: Math.max(parent.width + 12, 22)
                height: 22
                radius: 6
                color: "#292e42"
                opacity: wsNum.hot ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
              }

              // Underline while hovered, and while this workspace's context
              // menu is open (the menu overlay takes the hover away).
              Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                // From the baseline, not the text box: digits have no
                // descenders, so the box bottom leaves a gap under them.
                anchors.top: parent.baseline
                anchors.topMargin: 2
                width: parent.width + 4
                height: 2
                radius: 1
                color: "#7aa2f7"
                opacity: wsNum.hot ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
              }

              MouseArea {
                id: wsNumMouse
                hoverEnabled: true
                anchors.fill: parent
                anchors.margins: -5 // a bit of slack around the glyph
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: Qt.PointingHandCursor
                onClicked: mouse => {
                  if (mouse.button === Qt.RightButton) {
                    root.wsMenuX = wsNum.mapToItem(null, 0, 0).x;
                    root.wsMenuScreen = bar.modelData.name;
                    root.wsSubOpen = false;
                    root.wsMenuName = wsNum.modelData.name;
                  } else root.wsShow(wsNum.modelData.name);
                }
              }
            }
          }

          // Sidebar group: dock-left mark, the sidebar workspaces as 1, 2, ...,
          // and "+" for a new one (only with a sidebar tile on this monitor),
          // then a divider before the main numbers.
          Text {
            visible: root.sidebarWorkspaces.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f10aa}" // md-dock-left
            font.family: "Symbols Nerd Font"
            font.pixelSize: 14
            color: "#565f89"
          }
          Repeater {
            model: root.sidebarWorkspaces
            delegate: wsNumDelegate
          }
          Text {
            id: wsSidePlus
            readonly property var view: root.tileView[bar.modelData.name] || null
            visible: view !== null && view.side !== ""
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f0415}" // md-plus
            font.family: "Symbols Nerd Font"
            font.pixelSize: 13
            color: wsSidePlusMouse.containsMouse ? "#c0caf5" : "#565f89"
            Behavior on color { ColorAnimation { duration: 120 } }
            MouseArea {
              id: wsSidePlusMouse
              anchors.fill: parent
              anchors.margins: -5
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.wsRun(["regions.new_sidebar()"])
            }
          }
          Rectangle {
            visible: root.sidebarWorkspaces.length > 0 && root.numberedWorkspaces.length > 0
            anchors.verticalCenter: parent.verticalCenter
            width: 1
            height: 14
            color: "#3b4261"
          }

          Repeater {
            model: root.numberedWorkspaces
            delegate: wsNumDelegate
          }

          // Named workspaces, folded into one chip after the numbers: just a
          // chevron. No name or focus tint, since focus-follows-mouse over the
          // sidebar would flash it. Click opens the dropdown overlay further down.
          Item {
            id: wsNamedChip
            readonly property bool open: root.wsListScreen === bar.modelData.name
            readonly property bool hot: wsNamedMouse.containsMouse || open
            readonly property color tint: hot ? "#c0caf5" : "#787c99"
            visible: root.namedWorkspaces.length > 0
            implicitWidth: wsNamedRow.implicitWidth
            implicitHeight: wsNamedRow.implicitHeight
            anchors.verticalCenter: parent.verticalCenter

            // Hover chip, same as the numbers'.
            Rectangle {
              anchors.centerIn: parent
              width: Math.max(parent.width + 12, 22)
              height: 22
              radius: 6
              color: "#292e42"
              opacity: wsNamedChip.hot ? 1 : 0
              Behavior on opacity { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
            }

            Row {
              id: wsNamedRow
              anchors.centerIn: parent
              spacing: 4

              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: wsNamedChip.open ? "\u{f0143}" : "\u{f0140}" // md-chevron-up / -down
                font.family: "Symbols Nerd Font"
                font.pixelSize: 15
                color: wsNamedChip.tint
                Behavior on color { ColorAnimation { duration: 120 } }
              }
            }

            MouseArea {
              id: wsNamedMouse
              anchors.fill: parent
              anchors.margins: -5
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: {
                if (wsNamedChip.open) { root.wsListScreen = ""; return; }
                root.wsListX = wsNamedChip.mapToItem(null, 0, 0).x;
                root.wsListScreen = bar.modelData.name;
              }
            }
          }
        }
      }

      // Window-title island: sits just right of the workspaces pill, shows
      // the focused window's title (Hyprland.activeToplevel, may be null when
      // nothing is focused — then the pill hides). Fixed width so it doesn't
      // jitter as focus-follows-mouse changes the title; the text elides.
      Rectangle {
        id: titleIsland
        readonly property string winTitle: Hyprland.activeToplevel ? Hyprland.activeToplevel.title : ""
        visible: winTitle !== ""
        anchors.left: leftIsland.right
        anchors.leftMargin: root.barGap
        anchors.verticalCenter: parent.verticalCenter
        height: root.barIslandHeight
        // Hugs its content (14px padding each side), capped at maxWidth.
        readonly property int maxWidth: 320
        width: Math.min(maxWidth, 28 + leadWidth + titleText.implicitWidth)
        Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
        radius: 10
        color: "#d9000000" // black at ~85% — wallpaper faintly shows through (Islands look)
        border.width: 1
        border.color: "#c0caf540" // cool hairline (Tokyo Night fg @ ~25%): subtle but neutral, not warm

        // App icon of the focused window, rendered as a flat muted silhouette
        // (minimal look). Claude (also Claude Code in a terminal, matched on the
        // title), Kiro and Google Chat get their brand logo. Logos aren't in the
        // repo: install.sh downloads them to ~/.local/share/hyprland-nix/icons.
        // Optional local files listed before the download win (clawd.svg,
        // kiro.png). If none loads: the app's own icon (.desktop Icon=), then its
        // name as a label. `tint` = monochrome glyph, flattened to the brand
        // colour; full-colour art keeps its own (Kiro's icon.svg is a filled
        // square, so tinting would erase the ghost).
        // Other windows: window class -> .desktop Icon= -> lowercased class as
        // theme name.
        readonly property string winClass: Hyprland.activeToplevel && Hyprland.activeToplevel.lastIpcObject
          ? (Hyprland.activeToplevel.lastIpcObject.class || "").replace(/-\d{10,}$/, "") : ""
        readonly property string brandIconDir: "file://" + (Quickshell.env("XDG_DATA_HOME")
          || Quickshell.env("HOME") + "/.local/share") + "/hyprland-nix/icons/"
        readonly property var brands: ({
          claude: { app: "claude", label: "Claude", color: "#d97757",
            files: [{ name: "clawd.svg", wide: true }, { name: "claude.svg", tint: true }] },
          kiro: { app: "kiro", label: "Kiro", color: "#9046ff",
            files: [{ name: "kiro.png", tint: true }, { name: "kiro.svg" }] },
          googlechat: { app: "Google Chat", label: "Chat", color: "#00ac47",
            files: [{ name: "googlechat.svg", tint: true }] }
        })
        // Google Chat retitles the tab per space/DM ("<space> - Chat - Google
        // Chrome", optionally "(3) " unread prefix).
        function isChatTitle(t) { return /\s-\sChat\s-\sGoogle Chrome$|^Chat\s-\sGoogle Chrome$/.test(t); }
        readonly property string winBrand: {
          if (winClass === "" && winTitle === "") return "";
          const hay = winClass + " " + winTitle;
          if (/claude/i.test(hay) || /^[✳◐◑◒◓]\s/.test(winTitle)) return "claude";
          if (/kiro/i.test(hay)) return "kiro";
          if (isChatTitle(winTitle)) return "googlechat";
          return "";
        }
        // Themed icon of an app's .desktop entry (by id/class, then by Name=),
        // or "" if it has none.
        function appIcon(name) {
          let e = DesktopEntries.heuristicLookup(name);
          if (!e || !e.icon) {
            e = null;
            const all = DesktopEntries.applications.values;
            for (let i = 0; i < all.length; i++)
              if ((all[i].name || "").toLowerCase() === name.toLowerCase() && all[i].icon) { e = all[i]; break; }
          }
          return e ? (Quickshell.iconPath(e.icon, true) || "") : "";
        }
        // Kiro session name: the agents poller already resolves each kiro
        // window's chat title (keyed by Hyprland window address); reuse it.
        readonly property string agentTitle: {
          const a = Hyprland.activeToplevel ? String(Hyprland.activeToplevel.address || "").replace(/^0x/, "") : "";
          if (a === "") return "";
          const l = agents.list || [];
          for (let i = 0; i < l.length; i++)
            if (String(l[i].addr || "").replace(/^0x/, "") === a && l[i].title) return l[i].title;
          return "";
        }
        // Icon candidates, best first, "\n"-joined: a string, so title churn
        // (Claude Code's spinner) doesn't count as a change and restart the
        // fallback. The Image steps to the next candidate when one fails to load.
        readonly property string winIconList: {
          if (winBrand !== "") {
            const b = brands[winBrand];
            const l = b.files.map(f => brandIconDir + f.name);
            const a = appIcon(b.app);
            if (a !== "") l.push(a);
            return l.join("\n");
          }
          if (winClass === "") return "";
          const e = DesktopEntries.heuristicLookup(winClass);
          const name = e && e.icon ? e.icon : winClass.toLowerCase();
          return Quickshell.iconPath(name, true) || "";
        }
        property int winIconIdx: 0
        onWinIconListChanged: winIconIdx = 0
        readonly property string winIcon: {
          const l = winIconList === "" ? [] : winIconList.split("\n");
          return winIconIdx < l.length ? l[winIconIdx] : "";
        }
        // The brands[].files entry being shown (null for app/theme icons, which
        // always keep their own colours).
        readonly property var winIconFile: winBrand === "" || !winIcon.startsWith(brandIconDir) ? null
          : brands[winBrand].files.find(f => brandIconDir + f.name === winIcon) || null
        readonly property bool winFlat: !!(winIconFile && winIconFile.tint)
        // Clawd is wide (12x9 pixel art): bigger box.
        readonly property bool winWide: !!(winIconFile && winIconFile.wide)
        readonly property color winColor: winBrand !== "" ? brands[winBrand].color : "#9046ff"
        // A brand window with no loadable icon at all shows its name instead.
        readonly property bool showBrandLabel: winBrand !== "" && winIcon === ""
        readonly property real leadWidth: titleIcon.visible ? titleIcon.width + 8
          : brandLabel.visible ? brandLabel.implicitWidth + 8 : 0

        Row {
          anchors.left: parent.left
          anchors.leftMargin: 14
          anchors.verticalCenter: parent.verticalCenter
          spacing: 8

          Image {
            id: titleIcon
            anchors.verticalCenter: parent.verticalCenter
            visible: titleIsland.winIcon !== "" && status === Image.Ready
            source: titleIsland.winIcon
            // Missing or broken (e.g. a logo install.sh couldn't fetch): next
            // candidate. Deferred: a missing file fails synchronously, and
            // bumping the index from inside this handler is a binding loop
            // (Qt aborts it and candidates get skipped). Only advance if the
            // failed source is still the current one.
            onStatusChanged: if (status === Image.Error) {
              const failed = source.toString();
              Qt.callLater(() => { if (titleIsland.winIcon === failed) titleIsland.winIconIdx++; });
            }
            width: titleIsland.winWide ? 20 : 14
            height: titleIsland.winWide ? 15 : 14
            sourceSize: Qt.size(width * 2, height * 2)
            fillMode: Image.PreserveAspectFit
            opacity: 0.9
            layer.enabled: true
            layer.effect: MultiEffect {
              brightness: titleIsland.winFlat ? 1.0 : 0.0
              colorization: titleIsland.winFlat ? 1.0 : 0.0
              colorizationColor: titleIsland.winColor
            }
          }

          Text {
            id: brandLabel
            anchors.verticalCenter: parent.verticalCenter
            visible: titleIsland.showBrandLabel
            text: titleIsland.winBrand !== "" ? titleIsland.brands[titleIsland.winBrand].label : ""
            color: titleIsland.winColor
            font.pixelSize: 12
            font.bold: true
          }

          Text {
            id: titleText
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, titleIsland.maxWidth - 28 - titleIsland.leadWidth)
            // Claude's icon (or label) replaces Claude Code's spinner glyph
            // prefix; Google Chat's per-space titles get a stable label.
            text: titleIsland.agentTitle !== "" ? titleIsland.agentTitle
              : titleIsland.winBrand === "claude" ? titleIsland.winTitle.replace(/^[✳◐◑◒◓]\s+/, "")
              : titleIsland.winBrand === "googlechat" ? "Google Chat"
              : titleIsland.winTitle
            color: "#a9b1d6"
            font.pixelSize: 15
            elide: Text.ElideRight
          }
        }
      }

      // Camera/mic privacy island: a dedicated pill immediately right of the
      // center clock, shown only while something is actively capturing (see
      // the capture Item). Camera glyph (f05a0 md-webcam) and/or mic glyph
      // (f036c md-microphone) in attention red. A tell-tale, not a control
      // (no click), except the shot-ui screen-recording item, which has
      // pause/resume and stop buttons, and the presenter-mode glyph (click
      // exits). The whole island hides when idle so there's no empty pill.
      Rectangle {
        id: captureIsland
        visible: capture.anyActive || root.recStart > 0 || root.presenterActive
        anchors.left: centerIsland.right
        anchors.leftMargin: root.barGap
        anchors.verticalCenter: parent.verticalCenter
        height: root.barIslandHeight
        width: captureRow.implicitWidth + 40 // 20px padding each side, like the others
        radius: 10
        color: "#d9000000"
        border.width: 1
        border.color: "#c0caf540"

        Row {
          id: captureRow
          anchors.centerIn: parent
          spacing: 8

          // Screen recording (shot-ui): pulsing red dot (amber when paused) + elapsed
          // time + pause/resume and stop buttons. Only visible while recording.
          Row {
            id: recIndicator
            visible: root.recStart > 0
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            readonly property bool paused: root.recPausedAt > 0
            readonly property color tint: paused ? "#e0af68" : "#f7768e"
            Rectangle {
              id: recDot
              anchors.verticalCenter: parent.verticalCenter
              width: 9; height: 9; radius: 4.5; color: recIndicator.tint
              SequentialAnimation on opacity {
                running: recIndicator.visible && !recIndicator.paused
                loops: Animation.Infinite
                NumberAnimation { to: 0.25; duration: 700 }
                NumberAnimation { to: 1.0; duration: 700 }
                onRunningChanged: if (!running) recDot.opacity = 1
              }
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              readonly property int secs: Math.max(0, Math.floor((recIndicator.paused ? root.recPausedAt : root.recNow) - root.recStart))
              text: (Math.floor(secs / 60) < 10 ? "0" : "") + Math.floor(secs / 60) + ":" + (secs % 60 < 10 ? "0" : "") + (secs % 60)
              color: recIndicator.tint
              font.pixelSize: 14
              font.bold: true
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: recIndicator.paused ? "\u{f040a}" : "\u{f03e4}" // md-play / md-pause
              font.family: "Symbols Nerd Font"
              font.pixelSize: 16
              color: pauseMa.containsMouse ? "#e0af68" : "#a9b1d6"
              MouseArea {
                id: pauseMa
                anchors.fill: parent
                anchors.margins: -4
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: Quickshell.execDetached([Quickshell.env("HOME") + "/.local/bin/shot-rec-ctl", "pause"])
              }
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "\u{f04db}" // md-stop
              font.family: "Symbols Nerd Font"
              font.pixelSize: 16
              color: stopMa.containsMouse ? "#9ece6a" : "#a9b1d6"
              MouseArea {
                id: stopMa
                anchors.fill: parent
                anchors.margins: -4
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: Quickshell.execDetached([Quickshell.env("HOME") + "/.local/bin/shot-rec-ctl", "stop"])
              }
            }
          }

          // Presenter mode: md-presentation glyph in accent amber (a mode, not
          // a capture, so not red). Click exits presenter mode.
          Text {
            visible: root.presenterActive
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f0428}" // md-presentation
            font.family: "Symbols Nerd Font"
            font.pixelSize: 16
            color: presenterMa.containsMouse ? "#a9b1d6" : "#e0af68"
            MouseArea {
              id: presenterMa
              anchors.fill: parent
              anchors.margins: -4
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: Quickshell.execDetached([Quickshell.env("HOME") + "/.local/bin/,hyprland-regionctl", "presenter", "exit"])
            }
          }
          Text {
            visible: capture.camActive
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f05a0}" // md-webcam
            font.family: "Symbols Nerd Font"
            font.pixelSize: 16
            color: "#f7768e" // Tokyo Night red — "something is watching/listening"
          }
          Text {
            visible: capture.micActive
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f036c}" // md-microphone
            font.family: "Symbols Nerd Font"
            font.pixelSize: 16
            color: "#f7768e"
          }
        }
      }

      // Pomodoro island: immediately left of the clock. A state chip (same shape as the
      // duration pill in quick add) comes first, then "to" and the task title, so the
      // countdown sits furthest from the clock and cannot be read as the time of day.
      // See the `pomo` Item on root for the behaviour.
      Rectangle {
        id: pomoIsland
        onXChanged: root.setPomoPillLeft(bar.modelData.name, x)
        Component.onCompleted: root.setPomoPillLeft(bar.modelData.name, x)
        anchors.right: centerIsland.left
        anchors.rightMargin: root.barGap
        anchors.verticalCenter: parent.verticalCenter
        height: root.barIslandHeight
        width: pomoRow.implicitWidth + 22 // 8 left (chip side), 14 right
        radius: 10
        color: "#d9000000"
        border.width: 1
        border.color: "#c0caf540"

        Row {
          id: pomoRow
          anchors.left: parent.left
          anchors.leftMargin: 8
          anchors.verticalCenter: parent.verticalCenter
          spacing: 8

          // State chip: green running, grey + struck-through paused, red
          // overtime, amber when nothing is tracked, blue in a meeting.
          // Red and amber pulse (they ask for attention); blue does not.
          Rectangle {
            id: pomoChip
            readonly property string tone: pomo.active ? (pomo.expired ? "red" : pomo.running ? "green" : "grey")
                                           : root.inMeeting ? "blue" : "amber"
            readonly property color ink: tone === "red" ? "#f7768e" : tone === "green" ? "#9ece6a"
                                       : tone === "blue" ? "#7aa2f7" : tone === "amber" ? "#e0af68" : "#787c99"
            anchors.verticalCenter: parent.verticalCenter
            height: 20
            width: chipRow.implicitWidth + 18
            radius: 10
            color: tone === "red" ? "#33f7768e" : tone === "green" ? "#2e9ece6a"
                 : tone === "blue" ? "#337aa2f7" : tone === "amber" ? "#33e0af68" : "#2f3549"
            SequentialAnimation on opacity {
              running: pomoChip.tone === "red" || pomoChip.tone === "amber"
              loops: Animation.Infinite; alwaysRunToEnd: true
              NumberAnimation { to: 0.4; duration: 700 }
              NumberAnimation { to: 1; duration: 700 }
            }

            Row {
              id: chipRow
              anchors.centerIn: parent
              spacing: 5

              Text {
                visible: !pomo.active
                anchors.verticalCenter: parent.verticalCenter
                text: root.inMeeting ? "\u{f0567}" : "\u{f002a}" // md-video / md-alert-outline
                font.family: "Symbols Nerd Font"
                font.pixelSize: 14
                color: pomoChip.ink
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: pomo.active ? pomo.shortLabel : root.inMeeting ? root.meetElapsed : "No focus"
                font.family: pomo.active || root.inMeeting ? "monospace" : Qt.application.font.family
                font.pixelSize: 13
                font.bold: true
                font.strikeout: pomo.active && !pomo.expired && !pomo.running
                color: pomoChip.ink
              }
            }
          }
          Text {
            visible: pomo.active && !pomo.expired
            anchors.verticalCenter: parent.verticalCenter
            text: "to"
            font.pixelSize: 15
            color: "#787c99"
          }
          // Task title, elided so a long one can't take over the bar.
          Text {
            visible: pomo.active || root.inMeeting
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, 260)
            text: pomo.active ? pomo.title : "in a meeting"
            font.pixelSize: 15
            elide: Text.ElideRight
            color: pomo.active && !pomo.expired && !pomo.running ? "#787c99" : "#c0caf5"
          }
        }

        // Click: nothing tracked -> straight to the quick-add prompt; a task
        // loaded -> open/close the drawer with its actions.
        MouseArea {
          anchors.fill: parent
          cursorShape: Qt.PointingHandCursor
          onClicked: {
            if (pomo.active) root.pomoDrawerVisible = !root.pomoDrawerVisible;
            else root.openPomoPrompt();
          }
        }
      }

      // Center island: clock.
      Rectangle {
        id: centerIsland
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        height: root.barIslandHeight
        width: clockText.implicitWidth + 40 // 20px padding each side
        radius: 10
        color: "#d9000000" // black at ~85% — wallpaper faintly shows through (Islands look)
        border.width: 1
        border.color: "#c0caf540" // cool hairline (Tokyo Night fg @ ~25%): subtle but neutral, not warm

        Text {
          id: clockText
          anchors.centerIn: parent
          text: Qt.formatDateTime(clock.date, "ddd d MMM HH:mm")
          color: "#a9b1d6"
          font.pixelSize: 15
        }
      }

      // Right island: status icons (bg tasks, kiro, vpn, keyboard layout), left→right.
      Rectangle {
        id: rightIsland
        anchors.right: parent.right
        anchors.rightMargin: root.barSide
        anchors.verticalCenter: parent.verticalCenter
        height: root.barIslandHeight
        width: statusRow.implicitWidth + 40 // 20px padding each side
        radius: 10
        color: "#d9000000" // black at ~85% — wallpaper faintly shows through (Islands look)
        border.width: 1
        border.color: "#c0caf540" // cool hairline (Tokyo Night fg @ ~25%): subtle but neutral, not warm

        Row {
          id: statusRow
          anchors.centerIn: parent
          spacing: 14

          // Background tasks (see the bgTasks Item): f08d6 md-cogs. Red when a
          // non-optional task is down, neutral otherwise.
          Text {
            id: bgIcon
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f08d6}"
            font.family: "Symbols Nerd Font"
            font.pixelSize: 16
            color: bgTasks.anyDown ? "#f7768e" : "#a9b1d6"

            MouseArea {
              anchors.fill: parent
              anchors.margins: -4
              cursorShape: Qt.PointingHandCursor
              onClicked: { root.bgPopupVisible = !root.bgPopupVisible; if (root.bgPopupVisible) bgTasks.refresh(); }
            }
          }

          // Kiro usage (see the kiro Item): f16a3 md-robot_excited, the glyph
          // Omarchy's agents widget uses. Red at >=90% of a limit, dim while
          // the last refresh failed, hidden until kiro-cli has answered once.
          Text {
            id: kiroIcon
            visible: kiro.available
            anchors.verticalCenter: parent.verticalCenter
            text: "\u{f16a3}"
            font.family: "Symbols Nerd Font"
            font.pixelSize: 16
            // Red when an agent is waiting on you (blocked) or usage is
            // alarming; dim on a failed refresh; normal otherwise. anyBlocked
            // takes priority since it's the state you most want to notice.
            color: (agents.anyBlocked || kiro.alarming) ? "#f7768e"
                 : kiro.lastError !== "" ? "#787c99" : "#a9b1d6"

            MouseArea {
              anchors.fill: parent
              anchors.margins: -4
              cursorShape: Qt.PointingHandCursor
              onClicked: root.kiroPopupVisible = !root.kiroPopupVisible
            }
          }

          // VPN indicator: shield glyph, accent when any VPN is up. Click
          // toggles the popup (shared visibility so every monitor's bar agrees).
          Text {
            id: vpnIcon
            anchors.verticalCenter: parent.verticalCenter
            // Symbols Nerd Font (nerd-fonts.symbols-only in the flake).
            // Codepoints verified covered: f0498 md-shield, f0499 md-shield-outline.
            text: vpn.anyActive ? "\u{f0498}" : "\u{f0499}" // filled (up) / outline (down)
            font.family: "Symbols Nerd Font"
            font.pixelSize: 16
            color: vpn.busy ? "#e0af68" : vpn.anyActive ? "#9ece6a" : "#787c99"

            MouseArea {
              anchors.fill: parent
              anchors.margins: -4
              cursorShape: Qt.PointingHandCursor
              onClicked: { root.vpnPopupVisible = !root.vpnPopupVisible; if (root.vpnPopupVisible) vpn.refresh(); }
            }
          }

          // Keyboard layout badge (US/PT). Alt+Shift cycles the layout in
          // Hyprland (grp:alt_shift_toggle, see hyprland.lua); the badge
          // reflects the active one (driven by the `activelayout` event above).
          // Clicking it opens a small picker to jump straight to a layout.
          Text {
            id: layoutBadge
            anchors.verticalCenter: parent.verticalCenter
            text: root.kbBadge
            font.pixelSize: 13
            font.bold: true
            color: root.kbBadge === "PT" ? "#9ece6a" : "#a9b1d6"

            MouseArea {
              anchors.fill: parent
              anchors.margins: -4
              cursorShape: Qt.PointingHandCursor
              onClicked: root.kbPopupVisible = !root.kbPopupVisible
            }
          }
        }
      }
    }
  }

  // Notifications, Omarchy-Quattro-style: the shell *is* the daemon. This
  // NotificationServer claims org.freedesktop.Notifications on the session
  // bus, so notify-send / libnotify apps / Chromium land here as toast cards
  // stacked top-right. No mako, no extra process. Anything not marked
  // `tracked` is discarded, so we opt every notification in.
  NotificationServer {
    id: notifServer
    keepOnReload: false // stale toasts from a `quickshell` reload aren't useful
    bodySupported: true
    actionsSupported: true
    imageSupported: true
    onNotification: notif => {
      // Collapse per session: a new Kiro toast supersedes the previous one
      // from the same session instead of stacking. Session identity is the
      // terminal window address the stop hook puts in x-kiro-window (stable
      // per session); with no hint we fall back to appName so at least
      // repeated same-app toasts don't pile up. Non-Kiro toasts (no hint,
      // varied appName) are unaffected in practice.
      const key = (notif.hints && notif.hints["x-kiro-window"]) || "";
      if (notif.appName === "Kiro") {
        const existing = notifServer.trackedNotifications.values;
        for (let i = 0; i < existing.length; i++) {
          const t = existing[i];
          if (t.appName !== "Kiro") continue;
          const tkey = (t.hints && t.hints["x-kiro-window"]) || "";
          if (tkey === key) t.dismiss();
        }
      }
      notif.tracked = true;
      // Theme-aware ping, like Omarchy/GNOME; Pomodoro gets its own alarm.
      if (notif.appName === "Pomodoro") pomoSoundProc.running = true;
      else soundProc.running = true;
    }
  }

  // Focusing a session's terminal window by any means (keybind, mouse, toast
  // click) clears that session's pending toasts: a toast exists to bring you
  // back, so once you're there it is noise. Matches the x-kiro-window hint
  // (Hyprland address, "0x…" in the hint, bare hex in quickshell).
  Connections {
    target: Hyprland
    function onActiveToplevelChanged() {
      const at = Hyprland.activeToplevel;
      if (!at || !at.address) return;
      const want = String(at.address).replace(/^0x/, "");
      const list = notifServer.trackedNotifications.values.slice();
      for (let i = 0; i < list.length; i++) {
        const h = (list[i].hints && list[i].hints["x-kiro-window"]) || "";
        if (h.length > 0 && h.replace(/^0x/, "") === want) list[i].dismiss();
      }
    }
  }

  Process {
    id: pomoSoundProc
    command: ["canberra-gtk-play", "-i", "complete"]
  }

  // Notification sound. canberra-gtk-play resolves the current freedesktop
  // sound theme (no hardcoded .oga path); restarting the Process replays it.
  Process {
    id: soundProc
    command: ["canberra-gtk-play", "-i", "message-new-instant"]
  }

  // Click-to-return-to-session. The stop hook resolves the session's terminal
  // window and passes its Hyprland address in the x-kiro-window hint (see
  // notify-done.sh); we focus that exact window, which also switches to its
  // workspace. Fallback (no hint — e.g. a non-Kiro notification) focuses any
  // kitty window (classes are kitty-<ns>, see ,hyprland-terminal-cwd).
  // NB: this Hyprland uses Lua-scripting config, so the plain
  // `hyprctl dispatch focuswindow …` string form is parsed as Lua and fails;
  // the working form is `hyprctl eval` calling hl.dispatch(hl.dsp.focus(...)).
  Process { id: focusProc }
  // Workspace context-menu actions (close or move every window on a
  // workspace). Same Lua-config caveat as focusWindow: dispatch via
  // `hyprctl eval`. Each action is one eval of several hl.dispatch calls.
  Process { id: wsActionProc
    stdout: StdioCollector { onStreamFinished: console.warn("WSDBG out:", text) }
    stderr: StdioCollector { onStreamFinished: console.warn("WSDBG err:", text) }
    onExited: (code) => console.warn("WSDBG exit", code) }
  readonly property string sidebarWorkspace: "sidebar:1"
  function workspaceWindows(name) {
    return Hyprland.toplevels.values.filter(t => t.workspace && t.workspace.name === name && t.address);
  }
  // Lua string for a workspace: numbered ones by number, named ones as
  // "name:<n>". "emptynm" (next empty numbered workspace) passes through.
  function wsTarget(name) {
    return /^[0-9]+$/.test(name) || name === "emptynm" ? name : "name:" + name;
  }
  function luaStr(v) { return '"' + String(v).replace(/[\\"]/g, "\\$&") + '"'; }
  function wsDispatchEach(name, dspFor) {
    return workspaceWindows(name).map(t => {
      const a = String(t.address).replace(/^0x/, "");
      return /^[0-9a-fA-F]+$/.test(a) ? "hl.dispatch(" + dspFor('"address:0x' + a + '"') + ")" : "";
    }).filter(x => x);
  }
  function wsRun(calls) {
    console.warn("WSDBG wsRun", calls.length, JSON.stringify(calls), "running=", wsActionProc.running);
    if (calls.length === 0) return;
    wsActionProc.command = ["hyprctl", "eval", calls.join("; ")];
    wsActionProc.running = true;
  }
  // Close every window on a workspace (Hyprland drops it once empty). Polite
  // close, like SUPER+W, so apps can still ask to save. Switches to the
  // workspace first: kitty (at least) ignores a close request while its
  // window is on a hidden workspace, and you get to see any save prompts.
  function killWorkspace(name) {
    const closes = wsDispatchEach(name, w => "hl.dsp.window.close({ window = " + w + " })");
    if (closes.length === 0) return;
    const focused = Hyprland.focusedWorkspace && Hyprland.focusedWorkspace.name === name;
    wsRun((focused ? [] : ["regions.show(" + luaStr(name) + ")"]).concat(closes));
  }
  // Move every window on workspace `name` to `target` (a name, or "emptynm"
  // for a new one), without following them.
  function moveWorkspaceWindows(name, target) {
    console.warn("WSDBG move", name, "->", target, "wins=", workspaceWindows(name).map(t => t.address).join(","));
    wsRun(wsDispatchEach(name, w => "hl.dsp.window.move({ workspace = " + luaStr(wsTarget(target))
      + ", follow = false, window = " + w + " })"));
  }
  Process { id: kittyFocusProc }
  function focusWindow(addr, kittyId, kittySock) {
    const target = addr && addr.length > 0 ? "address:" + addr : "class:^(kitty.*)$";
    focusProc.command = ["hyprctl", "eval",
      'hl.dispatch(hl.dsp.focus({ window = "' + target + '" }))'];
    focusProc.running = true;
    // The OS window may hold many tabs; ask kitty to select the session's own.
    if (/^[0-9]+$/.test(kittyId || "") && /^unix:@?[A-Za-z0-9_.\/-]+$/.test(kittySock || "")) {
      kittyFocusProc.command = ["kitty", "@", "--to", kittySock, "focus-window", "--match", "id:" + kittyId];
      kittyFocusProc.running = true;
    }
  }

  // Toast deck, after Omarchy 4.5's notifications plugin (Toast.qml/Layout.js):
  // translucent bordered cards, an icon tile on the left, bold title over a
  // dimmed body, a close mark that fades in on hover. Cards stack as a deck:
  // the newest in front, older ones peeking out behind (smaller, fainter);
  // hovering opens the deck and pauses every timer. One column per monitor,
  // top-right (Hyprland focus isn't wired here, so every screen mirrors it).
  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: deckWindow
      required property var modelData
      screen: modelData

      readonly property int cardW: 380
      readonly property int cardH: 72
      readonly property int gap: 6
      readonly property int peek: 10   // px each card behind the front drops
      readonly property int shown: 3   // cards drawn before the rest vanish
      readonly property int count: notifServer.trackedNotifications.values.length
      readonly property bool expanded: deckHover.hovered
      // Grouping: agent apps share one stack ("agents"); every other app gets
      // its own stack, keyed by appName. Stacks sit one under another, in
      // order of first arrival; within a stack the newest card is in front.
      readonly property var agentApps: ["Kiro", "opencode", "OpenCode", "Claude", "Claude Code"]
      function groupKey(n) {
        return agentApps.indexOf(n.appName) >= 0 ? "agents" : "app:" + (n.appName || "");
      }
      readonly property var groupInfo: {
        const vals = notifServer.trackedNotifications.values;
        const keys = [], counts = ({});
        for (let i = 0; i < vals.length; i++) {
          const k = groupKey(vals[i]);
          if (!(k in counts)) { counts[k] = 0; keys.push(k); }
          counts[k]++;
        }
        return { keys: keys, counts: counts };
      }
      function groupH(n) {
        return expanded ? n * cardH + (n - 1) * gap
                        : cardH + Math.min(n - 1, shown - 1) * peek;
      }
      function groupTop(key) {
        let y = 0;
        const ks = groupInfo.keys;
        for (let i = 0; i < ks.length && ks[i] !== key; i++)
          y += groupH(groupInfo.counts[ks[i]]) + gap;
        return y;
      }
      readonly property real deckHeight: {
        const ks = groupInfo.keys;
        let h = 0;
        for (let i = 0; i < ks.length; i++) h += groupH(groupInfo.counts[ks[i]]) + (i > 0 ? gap : 0);
        return h;
      }

      anchors { top: true; right: true }
      margins { top: root.barPopupTop; right: 12 } // clear the floating bar strip
      implicitWidth: cardW
      implicitHeight: Math.max(1, deckHeight)
      color: "transparent"
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "notifications"
      // Let clicks through everywhere except the cards themselves.
      mask: Region { item: deck }

      Item {
        id: deck
        anchors { top: parent.top; right: parent.right }
        width: deckWindow.cardW
        height: deckWindow.deckHeight
        HoverHandler { id: deckHover }

        Repeater {
          model: notifServer.trackedNotifications

          Item {
            id: card
            required property var modelData
            required property int index

            // Newest first within its group: rank 0 is the group's front card.
            readonly property string gkey: deckWindow.groupKey(modelData)
            readonly property int rank: {
              const vals = notifServer.trackedNotifications.values;
              let r = 0;
              for (let i = index + 1; i < vals.length; i++)
                if (deckWindow.groupKey(vals[i]) === gkey) r++;
              return r;
            }
            readonly property bool front: rank === 0
            readonly property bool visibleInDeck: deckWindow.expanded || rank < deckWindow.shown
            readonly property bool critical: modelData.urgency === NotificationUrgency.Critical
            readonly property bool lowUrgency: modelData.urgency === NotificationUrgency.Low
            readonly property var hints: modelData.hints || ({})

            // Kiro's stop hook (notify-done.sh) sends one of two shapes:
            //  - titled session:  summary=<chat title>, body=<project>
            //  - untitled/legacy: summary="Kiro",        body="Turn finished in <project>"
            // Title = most identifying string; body = "Kiro · project". Any
            // unrecognised Kiro message falls through to summary/body as sent.
            readonly property bool isKiro: modelData.appName === "Kiro"
            readonly property bool isPomo: modelData.appName === "Pomodoro"
            readonly property var legacyMatch: isKiro ? modelData.body.match(/^Turn finished in (.+)$/) : null
            readonly property bool hasTitle: isKiro && !legacyMatch && modelData.summary !== "Kiro" && modelData.summary.length > 0
            readonly property string project: legacyMatch ? legacyMatch[1] : (hasTitle ? modelData.body : "")
            readonly property string titleText: !isKiro ? modelData.summary
              : hasTitle ? modelData.summary : (project.length > 0 ? project : modelData.summary)
            readonly property string bodyText: !isKiro ? modelData.body
              : (project.length > 0 ? "Kiro · " + project : "Kiro · finished")
            // Bare notify-send calls name no source worth a letter.
            readonly property bool anonymous: modelData.appName === "notify-send" || modelData.appName === ""

            // Sender's picture, else the icon theme's, else a letter tile.
            function themed(name) { return name ? Quickshell.iconPath(name, true) : ""; }
            readonly property string iconSource: {
              const img = modelData.image || "";
              if (img.length > 0) return img;
              const ai = modelData.appIcon || "";
              if (ai.charAt(0) === "/") return "file://" + ai;
              return themed(ai) || themed((modelData.appName || "").toLowerCase());
            }

            width: deckWindow.cardW
            height: deckWindow.cardH
            transformOrigin: Item.Top
            z: 1000 - rank
            enabled: visibleInDeck

            // Slide in from just above on arrival, then follow the deck layout.
            property bool arrived: false
            Component.onCompleted: Qt.callLater(function() { card.arrived = true; })
            readonly property real slotY: deckWindow.groupTop(gkey)
              + (deckWindow.expanded ? rank * (deckWindow.cardH + deckWindow.gap)
                                     : Math.min(rank, deckWindow.shown - 1) * deckWindow.peek)
            y: arrived ? slotY : slotY - 16
            scale: deckWindow.expanded ? 1 : Math.max(0.7, 1 - rank * 0.035)
            opacity: !arrived || !visibleInDeck ? 0
              : deckWindow.expanded || front ? 1
              : (rank === deckWindow.shown - 1 ? 0.55 : 0.85)
            Behavior on y { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
            Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

            // Agent toasts (a finished turn you may have looked away from) stay
            // until clicked or dismissed, whatever timeout the hook asked for.
            // The hook is managed by zai and gets rewritten on its updates, so
            // this lives here, not in notify-done.sh.
            readonly property bool agent: gkey === "agents"
            readonly property bool sticky: critical || agent

            // Auto-dismiss: low 5s, normal 8s (stretched by a longer
            // expireTimeout, which Quickshell gives in seconds); sticky ones
            // stay. Time is held, not restarted, while the deck is open.
            property real remaining: Math.max(modelData.expireTimeout > 0 ? modelData.expireTimeout : 0,
                                              lowUrgency ? 5 : 8) * 1000
            Timer {
              interval: 500
              repeat: true
              running: !card.sticky && !deckWindow.expanded
              onTriggered: {
                card.remaining -= interval;
                if (card.remaining <= 0) card.modelData.expire();
              }
            }

            // Arrival time and a coarse clock for the stamp ("now", "5m", "14:32").
            readonly property double born: Date.now()
            property double nowMs: Date.now()
            Timer { interval: 5000; repeat: true; running: card.visibleInDeck; onTriggered: card.nowMs = Date.now() }
            function ago() {
              const s = Math.max(0, (nowMs - born) / 1000);
              if (s < 60) return "now";
              if (s < 3600) return Math.round(s / 60) + "m";
              return Qt.formatTime(new Date(born), "HH:mm");
            }

            // Cards behind the front one are only a shape: the plate is
            // translucent, so their text would read through the card in front.
            property real contentOpacity: deckWindow.expanded || front ? 1 : 0
            Behavior on contentOpacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

            // Plate. Critical gets a red border; low urgency a dimmer one.
            Rectangle {
              id: plate
              anchors.fill: parent
              radius: 10
              color: "#eb1a1b26"
              border.width: 2
              border.color: card.critical ? "#f7768e" : card.lowUrgency ? "#2f3549" : "#414868"
            }

            HoverHandler { id: cardHover }

            // Left-click: jump to the session (via the hints the hook sets).
            // Right/middle-click: dismiss without going anywhere.
            MouseArea {
              anchors.fill: parent
              acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
              cursorShape: Qt.PointingHandCursor
              onClicked: mouse => {
                if (mouse.button === Qt.LeftButton) {
                  // Pomodoro "time's up": open the drawer (extend / done) instead of
                  // jumping to a window, which it has no hints for.
                  if (card.isPomo) { root.pomoDrawerVisible = true; }
                  else root.focusWindow(card.hints["x-kiro-window"], card.hints["x-kiro-kitty-id"], card.hints["x-kiro-kitty-socket"]);
                }
                card.modelData.dismiss();
              }
            }

            Row {
              id: row
              anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
                        leftMargin: 14; rightMargin: 14 }
              spacing: 12
              opacity: card.contentOpacity

              // Icon tile (40px): picture or themed icon, else the source's first letter.
              Item {
                id: tile
                width: card.anonymous ? 0 : 40
                height: 40
                visible: width > 0
                anchors.verticalCenter: parent.verticalCenter

                Image {
                  id: tileImage
                  anchors.fill: parent
                  visible: status === Image.Ready
                  source: card.iconSource
                  fillMode: Image.PreserveAspectFit
                  sourceSize.width: 80
                  sourceSize.height: 80
                  asynchronous: true
                }
                Rectangle {
                  anchors.fill: parent
                  visible: !tileImage.visible
                  radius: 10
                  color: card.isKiro ? "#2a2e4a" : "#24283b"
                  Text {
                    anchors.centerIn: parent
                    textFormat: Text.PlainText
                    // Pomodoro: outline timer glyph (same as the bar pill), in alert red.
                    text: card.isPomo ? "\u{f051b}" : (card.modelData.appName || "?").substring(0, 1).toUpperCase()
                    font.family: card.isPomo ? "Symbols Nerd Font" : Qt.application.font.family
                    color: card.isPomo ? "#f7768e" : card.isKiro ? "#bb9af7" : "#a9b1d6"
                    font.pixelSize: card.isPomo ? 22 : 16
                    font.weight: Font.DemiBold
                  }
                }
              }

              Column {
                width: row.width - (tile.visible ? tile.width + row.spacing : 0)
                anchors.verticalCenter: parent.verticalCenter
                spacing: 3

                Text {
                  width: parent.width - 40 // room for the stamp / close mark
                  textFormat: Text.PlainText
                  text: card.titleText
                  color: "#c0caf5"
                  font.pixelSize: 14
                  font.bold: true
                  wrapMode: Text.Wrap
                  maximumLineCount: 2
                  elide: Text.ElideRight
                }
                Text {
                  width: parent.width
                  visible: text.length > 0
                  textFormat: Text.PlainText // don't render markup we didn't ask for
                  text: card.bodyText
                  color: "#9aa5ce"
                  font.pixelSize: 13
                  wrapMode: Text.Wrap
                  maximumLineCount: 2
                  elide: Text.ElideRight
                }
              }
            }

            // Arrival stamp; on hover it crossfades into the close mark (same
            // square, nothing moves). The mark dismisses without focusing.
            Item {
              id: shut
              anchors { top: parent.top; right: parent.right; topMargin: 8; rightMargin: 10 }
              width: 28; height: 20
              readonly property bool hot: cardHover.hovered

              Text {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: card.ago()
                color: "#787c99"
                font.pixelSize: 11
                opacity: shut.hot ? 0 : card.contentOpacity
                visible: opacity > 0.01
                Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.InOutQuad } }
              }
              Item {
                anchors.fill: parent
                opacity: shut.hot ? 1 : 0
                visible: opacity > 0.01
                Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.InOutQuad } }
                Text {
                  anchors { right: parent.right; rightMargin: 3; verticalCenter: parent.verticalCenter }
                  text: "\u2715"
                  color: shutArea.containsMouse ? "#c0caf5" : "#787c99"
                  font.pixelSize: 13
                }
                MouseArea {
                  id: shutArea
                  anchors.fill: parent
                  anchors.margins: -3
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: card.modelData.dismiss()
                }
              }
            }
          }
        }
      }
    }
  }

  // Agent status: a Herdr-style panel showing the state of every coding agent
  // (kiro-cli, Claude Code) running in a kitty window — idle / working / blocked — so a session
  // stuck waiting on you (a "requires approval" prompt) is visible at a glance
  // without focusing it. Both agents report their state over OSC 7501; a kitty
  // watcher (hypr-nix/kitty-agents-watcher.py) publishes every window's status
  // to $XDG_STATE_HOME/agent-states/published/ and touches its `changed` stamp, and that change
  // runs ~/.local/bin/,agent-states, which resolves the rows (chat name,
  // Hyprland address) and raises/closes the notifications. Click a row to focus
  // that agent's Hyprland window.
  Item {
    id: agents
    property var kittyList: []
    property double updatedMs: 0 // last successful run; the bg-tasks widget's health signal
    property bool rerun: false   // a change arrived while a run was in progress
    readonly property var list: {
      const rank = { blocked: 0, working: 1, idle: 2 };
      return (kittyList || []).slice().sort((a, b) =>
        (rank[a.state] ?? 3) - (rank[b.state] ?? 3));
    }
    readonly property bool anyBlocked: list.some(a => a.state === "blocked")

    // Run the resolver now, or once more right after the current run, so a
    // change that lands mid-run isn't lost.
    function refresh() {
      if (agentProc.running) agents.rerun = true;
      else agentProc.running = true;
    }
    FileView {
      id: agentStamp
      path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state")
            + "/agent-states/published/changed"
      watchChanges: true
      onFileChanged: { reload(); agents.refresh(); }
    }
    // Fallback, not the main path: drops windows of a kitty that died without
    // an event, and re-arms the watch if the stamp didn't exist at startup.
    Timer {
      interval: 60000; running: true; repeat: true; triggeredOnStart: true
      onTriggered: { agentStamp.reload(); agents.refresh(); }
    }
    Process {
      id: agentProc
      command: ["bash", Quickshell.env("HOME") + "/.local/bin/,agent-states"]
      stdout: StdioCollector { id: agentOut; waitForEnd: true }
      onExited: exitCode => {
        let parsed = [];
        try { parsed = JSON.parse(String(agentOut.text || "[]")); } catch (e) { parsed = []; }
        agents.kittyList = parsed;
        if (exitCode === 0) agents.updatedMs = Date.now();
        if (agents.rerun) { agents.rerun = false; Qt.callLater(agents.refresh); }
      }
    }
  }

  // Background tasks: health of the session's own daemons (the ones
  // hyprland.lua's hyprland.start block launches), not of kiro chats — that's
  // the `agents` Item above. One `ps` per poll, classified in JS against a
  // fixed list; each rule anchors on argv[0] (and the full -p path for
  // quickshell) so the voxtype OSD's quickshell, voxtype-audio-bridge, the
  // `bash -c nixGLIntel quickshell …` launcher or an editor with a script open
  // don't count as the task itself.
  //
  // The Kiro agents resolver isn't resident (it runs for a fraction of a second
  // on each change and at least once a minute), so its signal is
  // agents.updatedMs — the last time it exited 0 — being under 75s old, rather
  // than process presence.
  //
  // `optional` tasks are allowed to be stopped: they show grey instead of red
  // and don't turn the bar glyph red. nm-applet is only needed for VPN secret
  // prompts.
  //
  // Known ceiling: `ps args` joins argv with spaces, so a path containing a
  // space would defeat the anchors. Upgrade path: read /proc/*/cmdline.
  Item {
    id: bgTasks
    property var list: [] // [{ label, running, optional }]
    readonly property bool anyDown: list.some(t => !t.running && !t.optional)

    readonly property var tasks: [
      { label: "Bar (Quickshell)", re: /^(\S*\/)?quickshell -p \S*\/hypr-nix\/quickshell\/shell\.qml$/ },
      { label: "Kiro agents", poller: true },
      { label: "voxtype", re: /^(\S*\/)?voxtype( \S+)* daemon$/ },
      { label: "nm-applet", optional: true, re: /^(\S*\/)?nm-applet( |$)/ },
    ]

    function classify(psText, pollerAgeMs) {
      const lines = String(psText || "").split("\n").map(l => l.trim());
      return bgTasks.tasks.map(t => ({
        label: t.label,
        optional: !!t.optional,
        running: t.poller ? pollerAgeMs < 75000 : lines.some(l => t.re.test(l)),
      }));
    }

    function refresh() { if (!psProc.running) psProc.running = true }

    Timer { interval: 5000; running: true; repeat: true; triggeredOnStart: true; onTriggered: bgTasks.refresh() }

    Process {
      id: psProc
      command: ["ps", "-eo", "args="]
      stdout: StdioCollector { id: psOut; waitForEnd: true }
      onExited: () => bgTasks.list = bgTasks.classify(psOut.text, Date.now() - agents.updatedMs)
    }

    // Matcher self-check on every load, against the real `ps` forms plus the
    // look-alikes each rule must reject. Fails as "Assertion failed" in the log.
    Component.onCompleted: {
      const h = "/home/u";
      const up = bgTasks.classify([
        "bash -c nixGLIntel quickshell -p '" + h + "/.config/hypr-nix/quickshell/shell.qml' >/tmp/qs.log 2>&1",
        "quickshell -p " + h + "/.config/hypr-nix/quickshell/shell.qml",
        h + "/.nix-profile/bin/voxtype -vv daemon",
        "nm-applet --indicator",
      ].join("\n"), 1000);
      const lookalikes = bgTasks.classify([
        "bash -c nixGLIntel quickshell -p '" + h + "/.config/hypr-nix/quickshell/shell.qml' >/tmp/qs.log 2>&1",
        "/nix/store/x-quickshell-0.3.1/bin/quickshell -p " + h + "/.config/hypr-nix/voxtype-osd/quickshell",
        h + "/.nix-profile/bin/voxtype-audio-bridge",
        "grep nm-applet",
      ].join("\n"), 120000);
      console.assert(up.every(t => t.running) && lookalikes.every(t => !t.running),
        "bgTasks: process matcher self-check failed");
    }
  }

  // VPN popup: a small panel under the bar's top-right, listing every NM VPN
  // (and wireguard) connection with a connect/disconnect toggle, plus a
  // Configure row that hands off to nm-connection-editor. One per monitor,
  // like the toast column; clicking outside it (the transparent backdrop)
  // dismisses it.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.vpnPopupVisible
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "vpn-popup"
      exclusionMode: ExclusionMode.Ignore // full-screen overlay: don't inset by the bar's zone

      // Full-screen click-catcher: anywhere outside the card closes the popup.
      MouseArea {
        anchors.fill: parent
        onClicked: root.vpnPopupVisible = false
      }

      Rectangle {
        id: vpnCard
        anchors { top: parent.top; right: parent.right }
        anchors.topMargin: root.barPopupTop // clear the floating bar strip
        anchors.rightMargin: 12
        width: 300
        implicitHeight: vpnCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        // Swallow clicks on the card so they don't reach the backdrop.
        MouseArea { anchors.fill: parent }

        Column {
          id: vpnCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 6

          Text {
            text: "VPN"
            color: "#787c99"
            font.pixelSize: 11
            font.bold: true
          }

          Text {
            width: parent.width
            visible: vpn.connections.length === 0
            text: "No VPN connections configured."
            color: "#a9b1d6"
            font.pixelSize: 13
            wrapMode: Text.Wrap
          }

          Repeater {
            model: vpn.connections

            Rectangle {
              required property var modelData
              width: vpnCol.width
              implicitHeight: 34
              radius: 6
              color: rowMouse.containsMouse ? "#24283b" : "transparent"

              MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                enabled: !vpn.busy
                // Toggle, then close the popup (per request). The bar icon
                // still reflects the resulting state.
                onClicked: { vpn.toggle(modelData); root.vpnPopupVisible = false; }
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: 8
                anchors.right: sw.left
                anchors.rightMargin: 8
                text: modelData.name
                color: "#c0caf5"
                font.pixelSize: 13
                elide: Text.ElideRight
              }

              // Toggle switch: rounded track + sliding knob. "on" = active,
              // amber mid-track while connecting. Purely a state indicator —
              // the row's MouseArea does the actual toggling.
              Rectangle {
                id: sw
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                anchors.rightMargin: 8
                width: 38
                height: 20
                radius: height / 2
                color: modelData.active ? "#9ece6a"
                     : modelData.connecting ? "#e0af68"
                     : "#414868"
                Behavior on color { ColorAnimation { duration: 120 } }

                Rectangle {
                  id: knob
                  width: 16
                  height: 16
                  radius: height / 2
                  color: "#1a1b26"
                  anchors.verticalCenter: parent.verticalCenter
                  // Slides right when on/connecting, left when off.
                  x: (modelData.active || modelData.connecting) ? parent.width - width - 2 : 2
                  Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                }
              }
            }
          }

          Text {
            width: parent.width
            visible: vpn.lastError !== ""
            text: vpn.lastError
            color: "#f7768e"
            font.pixelSize: 11
            wrapMode: Text.Wrap
            maximumLineCount: 3
            elide: Text.ElideRight
          }

          Rectangle { width: parent.width; height: 1; color: "#292e42" }

          Rectangle {
            width: vpnCol.width
            implicitHeight: 28
            radius: 6
            color: cfgMouse.containsMouse ? "#24283b" : "transparent"

            MouseArea {
              id: cfgMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: { vpn.configure(); root.vpnPopupVisible = false; }
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: 8
              text: "Configure\u2026"
              color: "#7aa2f7"
              font.pixelSize: 13
            }
          }
        }
      }
    }
  }

  // Background-tasks popup, same shape as the VPN one (per-monitor overlay,
  // backdrop click closes): one row per task from bgTasks, status dot + label,
  // styled like the Kiro popup's agent rows. Read-only — no start/stop.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.bgPopupVisible
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "bg-tasks-popup"
      exclusionMode: ExclusionMode.Ignore // full-screen overlay: don't inset by the bar's zone

      MouseArea {
        anchors.fill: parent
        onClicked: root.bgPopupVisible = false
      }

      Rectangle {
        anchors { top: parent.top; right: parent.right }
        anchors.topMargin: root.barPopupTop // clear the floating bar strip
        anchors.rightMargin: 12
        width: 260
        implicitHeight: bgCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent } // swallow clicks (don't hit backdrop)

        Column {
          id: bgCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 2

          Text {
            text: "Background tasks"
            color: "#787c99"; font.pixelSize: 11; font.bold: true
            bottomPadding: 4
          }

          Repeater {
            model: bgTasks.list

            Item {
              required property var modelData
              width: bgCol.width
              implicitHeight: 26

              Row {
                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
                          leftMargin: 6; rightMargin: 6 }
                spacing: 8

                // Green = running; stopped is red when the task is expected
                // up, grey when it's optional.
                Rectangle {
                  width: 8; height: 8; radius: 4
                  anchors.verticalCenter: parent.verticalCenter
                  color: modelData.running ? "#9ece6a" : modelData.optional ? "#787c99" : "#f7768e"
                }
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - 16 - bgState.implicitWidth - 8
                  text: modelData.label
                  color: "#c0caf5"; font.pixelSize: 13; elide: Text.ElideRight
                }
                Text {
                  id: bgState
                  anchors.verticalCenter: parent.verticalCenter
                  text: modelData.running ? "running" : modelData.optional ? "stopped \u00b7 optional" : "stopped"
                  color: !modelData.running && !modelData.optional ? "#f7768e" : "#787c99"
                  font.pixelSize: 11
                  font.bold: !modelData.running && !modelData.optional
                }
              }
            }
          }
        }
      }
    }
  }

  // Keyboard-layout picker, same shape as the VPN popup (per-monitor overlay,
  // backdrop click closes). Lists every layout with a check on the active one;
  // clicking one switches straight to it by index. Anchored under the badge.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.kbPopupVisible
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "kb-popup"
      exclusionMode: ExclusionMode.Ignore // full-screen overlay: don't inset by the bar's zone

      // Full-screen click-catcher: anywhere outside the card closes the popup.
      MouseArea {
        anchors.fill: parent
        onClicked: root.kbPopupVisible = false
      }

      Rectangle {
        anchors { top: parent.top; right: parent.right }
        anchors.topMargin: root.barPopupTop // clear the floating bar strip
        anchors.rightMargin: 12
        width: 220
        implicitHeight: kbCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        // Swallow clicks on the card so they don't reach the backdrop.
        MouseArea { anchors.fill: parent }

        Column {
          id: kbCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 6

          Text {
            text: "Keyboard layout"
            color: "#787c99"
            font.pixelSize: 11
            font.bold: true
          }

          Repeater {
            model: root.kbLayouts

            Rectangle {
              required property var modelData
              readonly property bool active: modelData.index === root.kbActiveIndex
              width: kbCol.width
              implicitHeight: 34
              radius: 6
              color: kbRowMouse.containsMouse ? "#24283b" : "transparent"

              MouseArea {
                id: kbRowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.kbSwitch(modelData.index)
              }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: 8
                anchors.right: check.left
                anchors.rightMargin: 8
                text: modelData.name + "  (" + modelData.badge + ")"
                color: active ? "#c0caf5" : "#a9b1d6"
                font.pixelSize: 13
                font.bold: active
                elide: Text.ElideRight
              }

              // Check mark on the active layout (f012c md-check).
              Text {
                id: check
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                anchors.rightMargin: 8
                visible: active
                text: "\u{f012c}"
                font.family: "Symbols Nerd Font"
                font.pixelSize: 15
                color: "#9ece6a"
              }
            }
          }

          Rectangle { width: parent.width; height: 1; color: "#292e42" }

          Text {
            width: parent.width
            text: "Switch anytime with Alt+Shift"
            color: "#787c99"
            font.pixelSize: 11
            wrapMode: Text.Wrap
          }
        }
      }
    }
  }

  // Workspace context menu: right-click a number in the workspaces pill.
  // Same overlay shape as the other popups (backdrop click closes), but only
  // on the clicked monitor and anchored under the clicked number. Two levels:
  // "Move to workspace" opens a submenu (sidebar <-> main, any other
  // workspace, a new one); "Kill workspace" acts directly. Rows come from
  // wsMenuCard.rows / wsMenuCard.moveRows.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.wsMenuName !== "" && root.wsMenuScreen === modelData.name
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "ws-menu"
      exclusionMode: ExclusionMode.Ignore // full-screen overlay: don't inset by the bar's zone

      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: root.wsMenuName = ""
      }

      Rectangle {
        id: wsMenuCard
        readonly property string ws: root.wsMenuName
        readonly property int winCount: root.workspaceWindows(ws).length
        readonly property string focusedName: Hyprland.focusedWorkspace ? Hyprland.focusedWorkspace.name : ""
        // Submenu rows: sidebar <-> main first (from the sidebar, "main" is
        // the workspace you're looking at; from anywhere else, the sidebar),
        // then every other workspace, then a new one.
        readonly property var moveRows: {
          const r = [];
          if (ws === "" || winCount === 0) return r;
          // "Sidebar" / "Main" = what that tile shows now (tileView), falling
          // back to the first sidebar workspace / the focused workspace.
          const view = root.tileView[root.wsMenuScreen] || {};
          const side = view.side || root.sidebarWorkspace;
          const main = view.main || (root.wsIsSidebar(focusedName) ? "" : focusedName);
          let quick = "";
          if (root.wsIsSidebar(ws)) {
            if (main !== "" && main !== ws) {
              quick = main;
              r.push({ label: "Main (" + main + ")", icon: "\u{f10ac}", color: "#7aa2f7",
                       act: () => root.moveWorkspaceWindows(ws, main) });
            }
          } else {
            quick = side;
            r.push({ label: root.wsLabel(side), icon: "\u{f10aa}", color: "#7aa2f7",
                     act: () => root.moveWorkspaceWindows(ws, side) });
          }
          const rank = n => root.wsIsSidebar(n) ? 1e6 + root.wsSidebarNum(n) : (parseInt(n) || 1e9);
          const others = Hyprland.workspaces.values
            .map(w => w.name)
            .filter(n => n !== ws && n !== quick && !n.startsWith("special:"))
            .sort((a, b) => rank(a) - rank(b) || a.localeCompare(b));
          others.forEach((n, i) => r.push({ label: root.wsLabel(n), icon: "\u{f0614}", color: "#a9b1d6",
                                            sep: i === 0 && r.length > 0,
                                            act: () => root.moveWorkspaceWindows(ws, n) }));
          r.push({ label: "New workspace", icon: "\u{f05b2}", color: "#a9b1d6", sep: others.length === 0 && r.length > 0,
                   act: () => root.moveWorkspaceWindows(ws, "emptynm") });
          return r;
        }
        // Icons are Material Design window glyphs (Symbols Nerd Font):
        // dock-window = main, dock-left = sidebar, application-outline = a
        // workspace, window-restore = new, application-export = move,
        // window-close = kill.
        // Top-level rows. act runs then the menu closes; sub opens the submenu.
        readonly property var rows: {
          const r = [];
          if (ws === "") return r;
          if (moveRows.length > 0)
            r.push({ label: "Move to workspace", icon: "\u{f0dad}", color: "#7aa2f7", sub: true });
          r.push({ label: "Kill workspace", icon: "\u{f05ad}", color: "#f7768e", sep: r.length > 0,
                   hint: winCount + (winCount === 1 ? " window" : " windows"),
                   act: () => root.killWorkspace(ws) });
          return r;
        }
        property real subY: 0 // y of the "Move to workspace" row, for the submenu
        x: Math.max(root.barSide, root.wsMenuX - 12)
        y: root.barPopupTop
        width: 220
        implicitHeight: wsMenuCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent; acceptedButtons: Qt.LeftButton | Qt.RightButton } // swallow clicks

        Column {
          id: wsMenuCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 6

          Text {
            text: "Workspace " + wsMenuCard.ws
            color: "#787c99"
            font.pixelSize: 11
            font.bold: true
          }

          Repeater {
            model: wsMenuCard.rows

            WsMenuRow {
              width: wsMenuCol.width
              subOpen: root.wsSubOpen
              // Hovering a row opens (or closes) the submenu, like a desktop menu.
              onHovered: {
                if (modelData.sub === true) { wsMenuCard.subY = mapToItem(wsMenuCard, 0, 0).y; root.wsSubOpen = true; }
                else root.wsSubOpen = false;
              }
              onActivated: {
                if (modelData.sub === true) { wsMenuCard.subY = mapToItem(wsMenuCard, 0, 0).y; root.wsSubOpen = true; }
                else { modelData.act(); root.wsMenuName = ""; }
              }
            }
          }
        }
      }

      // "Move to workspace" submenu, beside the main card at that row's height.
      Rectangle {
        visible: root.wsSubOpen && wsMenuCard.moveRows.length > 0
        x: wsMenuCard.x + wsMenuCard.width + 4
        y: wsMenuCard.y + wsMenuCard.subY
        width: 200
        implicitHeight: wsSubCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent; acceptedButtons: Qt.LeftButton | Qt.RightButton } // swallow clicks

        Column {
          id: wsSubCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 6

          Repeater {
            model: wsMenuCard.moveRows

            WsMenuRow {
              width: wsSubCol.width
              onActivated: { console.warn("WSDBG sub activated", modelData.label); modelData.act(); root.wsMenuName = ""; root.wsSubOpen = false; }
            }
          }
        }
      }
    }
  }

  // Named-workspace dropdown: click the chevron chip after the numbers in the
  // workspaces pill. One row per named (non-special) workspace with its
  // window count; click switches to it, right-click opens that workspace's
  // context menu (above). Same overlay shape as the menu: backdrop closes.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: wsListWin
      required property var modelData
      screen: modelData
      visible: root.wsListScreen === modelData.name && root.namedWorkspaces.length > 0
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "ws-list"
      exclusionMode: ExclusionMode.Ignore

      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: root.wsListScreen = ""
      }

      Rectangle {
        id: wsListCard
        // Icon: md-application-outline (a workspace), as in the move submenu.
        readonly property var rows: root.namedWorkspaces.map(w => {
          const n = root.workspaceWindows(w.name).length;
          return { label: w.name, icon: "\u{f0614}", ws: w,
                   color: w.focused ? "#7aa2f7" : "#a9b1d6",
                   hint: n + (n === 1 ? " window" : " windows") };
        })
        x: Math.max(root.barSide, root.wsListX - 12)
        y: root.barPopupTop
        width: 220
        implicitHeight: wsListCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent; acceptedButtons: Qt.LeftButton | Qt.RightButton } // swallow clicks

        Column {
          id: wsListCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 6

          Text {
            text: "Workspaces"
            color: "#787c99"
            font.pixelSize: 11
            font.bold: true
          }

          Repeater {
            model: wsListCard.rows

            WsMenuRow {
              width: wsListCol.width
              onActivated: { root.wsShow(modelData.label); root.wsListScreen = ""; }
              onContextRequested: {
                root.wsListScreen = "";
                root.wsMenuX = root.wsListX;
                root.wsMenuScreen = wsListWin.modelData.name;
                root.wsSubOpen = false;
                root.wsMenuName = modelData.label;
              }
            }
          }
        }
      }
    }
  }

  // Kiro usage popup, same shape as the VPN one (per-monitor overlay, backdrop
  // click closes): hero (mark, tool, plan), a meter per limit, the reset date,
  // anything else /usage said, then Refresh and the time of the last update.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.kiroPopupVisible
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "kiro-popup"
      exclusionMode: ExclusionMode.Ignore // full-screen overlay: don't inset by the bar's zone

      MouseArea {
        anchors.fill: parent
        onClicked: root.kiroPopupVisible = false
      }

      Rectangle {
        anchors { top: parent.top; right: parent.right }
        anchors.topMargin: root.barPopupTop // clear the floating bar strip
        anchors.rightMargin: 12
        width: 300
        implicitHeight: kiroCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent } // swallow clicks (don't hit backdrop)

        Column {
          id: kiroCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 10

          Row {
            width: parent.width
            spacing: 10

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "\u{f16a3}"
              font.family: "Symbols Nerd Font"
              font.pixelSize: 26
              color: kiro.alarming ? "#f7768e" : "#7aa2f7"
            }
            Column {
              anchors.verticalCenter: parent.verticalCenter
              spacing: 2
              Text { text: "Kiro"; color: "#c0caf5"; font.pixelSize: 14; font.bold: true }
              Text { text: kiro.plan !== "" ? kiro.plan : "Usage"; color: "#787c99"; font.pixelSize: 12 }
            }
            // (i) info: plan notes (e.g. "managed by your organization"), by the
            // plan it annotates. Hover to read; hidden when there are no notes.
            Item {
              visible: kiro.notes.length > 0
              width: 16; height: 16
              anchors.verticalCenter: parent.verticalCenter

              Text {
                anchors.centerIn: parent
                text: "\u{f064e}" // md-information-outline
                font.family: "Symbols Nerd Font"
                font.pixelSize: 14
                color: infoHover.hovered ? "#c0caf5" : "#787c99"
              }
              HoverHandler { id: infoHover }
              Rectangle {
                visible: infoHover.hovered
                z: 10
                anchors.top: parent.bottom; anchors.topMargin: 4
                anchors.left: parent.left
                width: Math.min(260, infoTxt.implicitWidth + 12)
                height: infoTxt.implicitHeight + 8
                radius: 5; color: "#24283b"; border.width: 1; border.color: "#414868"
                Text {
                  id: infoTxt
                  anchors.centerIn: parent
                  width: 248
                  text: kiro.notes.join("\n")
                  color: "#c0caf5"; font.pixelSize: 11
                  textFormat: Text.PlainText; wrapMode: Text.Wrap
                }
              }
            }
            // Spacer, then the refresh control pinned to the header's right.
            Item { width: parent.width - x - refreshBtn.width - 10; height: 1
                   anchors.verticalCenter: parent.verticalCenter }
            Item {
              id: refreshBtn
              width: 22; height: 22
              anchors.verticalCenter: parent.verticalCenter

              // f0450 md-refresh; dim while a refresh is running.
              Text {
                id: refreshGlyph
                anchors.centerIn: parent
                text: "\u{f0450}"
                font.family: "Symbols Nerd Font"
                font.pixelSize: 16
                color: refreshHover.hovered ? "#c0caf5" : (kiro.busy ? "#565f89" : "#7aa2f7")
                // Spin while busy.
                RotationAnimation on rotation {
                  running: kiro.busy; loops: Animation.Infinite
                  from: 0; to: 360; duration: 900
                }
                rotation: kiro.busy ? rotation : 0
              }
              HoverHandler { id: refreshHover }
              TapHandler { enabled: !kiro.busy; onTapped: kiro.refresh() }

              // Tooltip: last-updated time (or "Refresh").
              Rectangle {
                visible: refreshHover.hovered
                z: 10
                anchors.top: parent.bottom; anchors.topMargin: 4
                anchors.right: parent.right
                width: tipTxt.implicitWidth + 12; height: tipTxt.implicitHeight + 8
                radius: 5; color: "#24283b"; border.width: 1; border.color: "#414868"
                Text {
                  id: tipTxt
                  anchors.centerIn: parent
                  text: kiro.busy ? "Updating\u2026"
                      : kiro.updatedMs > 0
                        ? "Updated " + Qt.formatDateTime(new Date(kiro.updatedMs), "HH:mm") + " \u00b7 click to refresh"
                        : "Refresh"
                  color: "#c0caf5"; font.pixelSize: 11
                }
              }
            }
          }

          Text {
            width: parent.width
            visible: kiro.lastError !== ""
            text: kiro.lastError
            color: "#f7768e"
            font.pixelSize: 11
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            maximumLineCount: 3
            elide: Text.ElideRight
          }

          // One limit: name and percentage, meter, used/left. A limit with no
          // cap (pooled credits) shows only what was used, like /usage does.
          Repeater {
            model: kiro.limits

            Column {
              id: limitRow
              required property var modelData
              readonly property bool capped: modelData.pct >= 0
              readonly property bool alarming: modelData.pct >= 90
              width: kiroCol.width
              spacing: 6

              Item {
                width: parent.width
                implicitHeight: limitName.implicitHeight

                Text {
                  id: limitName
                  anchors.left: parent.left
                  anchors.right: limitPct.left
                  anchors.rightMargin: 8
                  text: limitRow.modelData.name
                  color: "#c0caf5"
                  font.pixelSize: 13
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                }
                Text {
                  id: limitPct
                  anchors.right: parent.right
                  anchors.baseline: limitName.baseline
                  visible: limitRow.capped
                  text: Math.round(limitRow.modelData.pct * 10) / 10 + "%"
                  color: limitRow.alarming ? "#f7768e" : "#c0caf5"
                  font.pixelSize: 12
                  font.bold: true
                }
              }

              // Meter: rounded track, filled by the share of the allowance
              // used. The fill is a fixed left→right Tokyo Night gradient
              // spanning the whole 0–100% scale (green → blue → amber → red),
              // revealed up to the used fraction via a clipping container — so
              // the colour at the fill's leading edge encodes how full it is.
              Rectangle {
                visible: limitRow.capped
                width: parent.width
                height: 6
                radius: 3
                color: "#292e42"

                Item {
                  id: fillClip
                  width: parent.width * Math.min(1, limitRow.modelData.pct / 100)
                  height: parent.height
                  clip: true

                  Rectangle {
                    width: fillClip.parent.width // full-scale gradient, clipped
                    height: parent.height
                    radius: 3
                    gradient: Gradient {
                      orientation: Gradient.Horizontal
                      GradientStop { position: 0.0;  color: "#9ece6a" } // green (low)
                      GradientStop { position: 0.5;  color: "#7aa2f7" } // blue
                      GradientStop { position: 0.8;  color: "#e0af68" } // amber
                      GradientStop { position: 1.0;  color: "#f7768e" } // red (full)
                    }
                  }
                }
              }

              Text {
                text: limitRow.capped
                  ? kiro.fmt(limitRow.modelData.used) + " of " + kiro.fmt(limitRow.modelData.limit)
                    + " used \u00b7 " + kiro.fmt(Math.max(0, limitRow.modelData.limit - limitRow.modelData.used)) + " left"
                  : kiro.fmt(limitRow.modelData.used) + " used"
                color: "#787c99"
                font.pixelSize: 11
              }
            }
          }

          Text {
            visible: kiro.resetText !== ""
            text: kiro.resetText
            color: "#787c99"
            font.pixelSize: 11
          }

          // Agents section: the state of every kiro-cli session running in a
          // kitty window (from the `agents` poller). Lives inside this popup so
          // it's on-demand, not an always-on overlay. A red "waiting for input"
          // row is the one that matters — click any row to focus its window.
          Rectangle {
            visible: agents.list.length > 0
            width: kiroCol.width; height: 1; color: "#292e42"
          }
          Text {
            visible: agents.list.length > 0
            text: "Agents"
            color: "#787c99"; font.pixelSize: 11; font.bold: true
          }
          Column {
            visible: agents.list.length > 0
            width: kiroCol.width
            spacing: 2 // tight: these rows are a compact list, not spaced cards

            Repeater {
              model: agents.list

              Rectangle {
                required property var modelData
                width: kiroCol.width
                implicitHeight: 26
                radius: 6
                color: agentRow.containsMouse ? "#24283b" : "transparent"

                MouseArea {
                  id: agentRow
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  // Focus the agent's window, then close the popup.
                  onClicked: { root.focusWindow(modelData.addr); root.kiroPopupVisible = false; }
                }

                Row {
                  anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
                            leftMargin: 6; rightMargin: 6 }
                  spacing: 8

                  Rectangle {
                    width: 8; height: 8; radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    // Red = blocked (waiting on you), green = idle, amber = working.
                    color: modelData.state === "blocked" ? "#f7768e"
                         : modelData.state === "idle" ? "#9ece6a" : "#e0af68"
                  }
                  Text {
                    id: titleText
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - 16 - stateLabel.implicitWidth - 8
                    // The chat's name as ,agent-states resolved it (folder
                    // as its fallback), else the agent's name.
                    text: modelData.title && modelData.title.length ? modelData.title : (modelData.agent || "kiro")
                    color: "#c0caf5"; font.pixelSize: 13; elide: Text.ElideRight

                    // Hover reveals the full title when it's been truncated.
                    HoverHandler { id: titleHover }
                    Rectangle {
                      visible: titleHover.hovered && titleText.truncated
                      z: 20
                      anchors.bottom: parent.top; anchors.bottomMargin: 4
                      anchors.left: parent.left
                      width: Math.min(340, fullTitle.implicitWidth + 12)
                      height: fullTitle.implicitHeight + 8
                      radius: 5; color: "#24283b"; border.width: 1; border.color: "#414868"
                      Text {
                        id: fullTitle
                        anchors.centerIn: parent
                        width: 328
                        text: titleText.text
                        color: "#c0caf5"; font.pixelSize: 12
                        textFormat: Text.PlainText; wrapMode: Text.Wrap
                      }
                    }
                  }
                  Text {
                    id: stateLabel
                    anchors.verticalCenter: parent.verticalCenter
                    // Which agent (kiro / claude), then its state.
                    text: (modelData.agent || "kiro") + " · "
                        + (modelData.state === "blocked" ? "waiting"
                           : modelData.state === "idle" ? "idle" : "working")
                    color: modelData.state === "blocked" ? "#f7768e" : "#787c99"
                    font.pixelSize: 11
                    font.bold: modelData.state === "blocked"
                  }
                }
              }
            }
          }

          // Notes moved to the (i) icon in the header above.
        }
      }
    }
  }

  // Pomodoro drawer: opens under the pill on click. Title on top, a progress
  // ring with the time inside, then round action buttons (pause/resume,
  // finish early -> finished_early, cancel -> cancelled). Idle: a dashed ring
  // and a "Start a task" button. Same overlay pattern as the kb/VPN popups.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.pomoDrawerVisible
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "pomodoro-drawer"
      exclusionMode: ExclusionMode.Ignore

      MouseArea {
        anchors.fill: parent
        onClicked: root.pomoDrawerVisible = false
      }

      Rectangle {
        id: drawerCard
        anchors.top: parent.top
        anchors.topMargin: root.barPopupTop
        anchors.left: parent.left
        // Left edge lines up with the pill's left edge and the card overflows
        // toward the middle (under the clock). Clamped so it never leaves the
        // screen; falls back to a guess before the bar reports.
        anchors.leftMargin: Math.max(8, Math.min(parent.width - width - 8,
                                                 root.pomoPillLeft[modelData.name] ?? (parent.width / 2 - 300)))
        width: 260
        implicitHeight: drawerCol.implicitHeight + 32
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent } // swallow clicks so they don't hit the backdrop

        Column {
          id: drawerCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    margins: 16 }
          spacing: 14

          // Title first, centred.
          Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: pomo.active ? pomo.title : "Focus"
            color: "#c0caf5"
            font.pixelSize: 14
            font.bold: true
            elide: Text.ElideRight
          }

          // Progress ring. Radius 66 in a 150px box leaves ~60px of clear
          // space on each side of the digits.
          Item {
            width: parent.width
            height: 150

          Item {
            id: ring
            anchors.horizontalCenter: parent.horizontalCenter
            width: 150
            height: 150
            readonly property color stateColor: !pomo.active ? (root.inMeeting ? "#7aa2f7" : "#e0af68")
                                              : pomo.expired ? "#f7768e" : pomo.running ? "#9ece6a" : "#787c99"
            readonly property real frac: pomo.expired ? 1 : pomo.active && pomo.blockSec > 0
                                         ? Math.max(0, Math.min(1, 1 - pomo.leftSec / pomo.blockSec)) : 0
            onStateColorChanged: ringCanvas.requestPaint()
            onFracChanged: ringCanvas.requestPaint()

            Canvas {
              id: ringCanvas
              anchors.fill: parent
              onPaint: {
                var ctx = getContext("2d");
                ctx.reset();
                var cx = width / 2, cy = height / 2, r = 66;
                ctx.lineWidth = 6;
                ctx.lineCap = "round";
                if (!pomo.active) {
                  ctx.strokeStyle = ring.stateColor;
                  var u = 2 * Math.PI * r / 36 / ctx.lineWidth; // Qt scales dash lengths by the line width
                  ctx.setLineDash([0.01, u - 0.01]); // 36 evenly spaced dots
                  ctx.beginPath(); ctx.arc(cx, cy, r, 0, 2 * Math.PI); ctx.stroke();
                  return;
                }
                ctx.strokeStyle = "#24283b";
                ctx.beginPath(); ctx.arc(cx, cy, r, 0, 2 * Math.PI); ctx.stroke();
                if (ring.frac > 0) {
                  ctx.strokeStyle = ring.stateColor;
                  ctx.beginPath(); ctx.arc(cx, cy, r, -Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * ring.frac); ctx.stroke();
                }
              }
            }

            Column {
              anchors.centerIn: parent
              spacing: 4

              Text {
                visible: pomo.active
                anchors.horizontalCenter: parent.horizontalCenter
                text: pomo.label
                color: "#c0caf5"
                font.family: "monospace"
                font.pixelSize: pomo.label.length > 5 ? 20 : 28 // h:mm:ss needs to stay clear of the ring
              }
              Text {
                visible: pomo.active
                anchors.horizontalCenter: parent.horizontalCenter
                text: pomo.expired ? "time's up" : pomo.running ? "of " + pomo.fmtDur(pomo.blockSec) : "paused"
                color: pomo.expired ? "#f7768e" : pomo.running ? "#787c99" : "#e0af68"
                font.pixelSize: 12
              }
              Text {
                visible: !pomo.active
                anchors.horizontalCenter: parent.horizontalCenter
                text: "\u{f051b}" // md-timer-outline
                font.family: "Symbols Nerd Font"
                font.pixelSize: 30
                color: ring.stateColor
              }
              Text {
                visible: !pomo.active
                anchors.horizontalCenter: parent.horizontalCenter
                horizontalAlignment: Text.AlignHCenter
                text: root.inMeeting ? "In a meeting\n" + root.meetElapsed : "Nothing tracked"
                color: "#787c99"
                font.pixelSize: 12
              }
            }
          }

          // Quick extend: two small circles tucked into the ring's lower
          // corners (+5 SW, +10 SE), same place in every state (running,
          // paused, overtime). The corners are empty because the ring is round.
          Item {
            visible: pomo.active
            anchors.fill: parent

            Repeater {
              model: [ { min: 5, label: "+5" }, { min: 10, label: "+10" } ]

              Rectangle {
                required property var modelData
                required property int index
                anchors.left: index === 0 ? parent.left : undefined
                anchors.right: index === 1 ? parent.right : undefined
                anchors.bottom: parent.bottom
                width: 38
                height: 38
                radius: 19
                color: chipMouse.pressed ? "#414868" : chipMouse.containsMouse ? "#2f3549" : "#24283b"
                // Pressed feel: shrink while held, springs back on release.
                scale: chipMouse.pressed ? 0.86 : 1
                Behavior on scale { NumberAnimation { duration: 90; easing.type: Easing.OutQuad } }
                Behavior on color { ColorAnimation { duration: 90 } }

                Text {
                  id: chipLabel
                  anchors.centerIn: parent
                  text: modelData.label
                  color: "#7aa2f7"
                  font.pixelSize: 13
                  font.bold: true
                }
                // Label pops on every click so repeated taps (+10 +10 +10) each give feedback.
                SequentialAnimation {
                  id: chipPop
                  NumberAnimation { target: chipLabel; property: "scale"; to: 1.4; duration: 70; easing.type: Easing.OutQuad }
                  NumberAnimation { target: chipLabel; property: "scale"; to: 1; duration: 160; easing.type: Easing.OutBack }
                }
                MouseArea {
                  id: chipMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  // Drawer stays open so you can keep tapping to build up e.g. 30 min.
                  onClicked: { pomo.extend(modelData.min * 60); chipPop.restart(); }
                }
              }
            }
          }
          } // end ring + extend row

          // Round action buttons with captions (running / paused / overtime).
          Row {
            visible: pomo.active
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 22

            Repeater {
              model: pomo.expired ? [
                { id: "done",  label: "Done",   icon: "\u{f012c}", color: "#9ece6a" }
              ] : [
                { id: "toggle", label: pomo.running ? "Pause" : "Resume", icon: pomo.running ? "\u{f03e4}" : "\u{f040a}", color: "#a9b1d6" },
                { id: "finish", label: "Finish", icon: "\u{f012c}", color: "#9ece6a" },
                { id: "cancel", label: "Cancel", icon: "\u{f0156}", color: "#f7768e" }
              ]

              Item {
                required property var modelData
                width: 52
                height: 42 + 6 + 14

                Rectangle {
                  id: circ
                  anchors.horizontalCenter: parent.horizontalCenter
                  width: 42
                  height: 42
                  radius: 21
                  color: btnMouse.containsMouse ? "#2f3549" : "#24283b"

                  Text {
                    anchors.centerIn: parent
                    text: modelData.icon
                    font.family: modelData.plain ? Qt.application.font.family : "Symbols Nerd Font"
                    font.pixelSize: modelData.plain ? 14 : 18
                    font.bold: modelData.plain === true
                    color: modelData.color
                  }
                }
                Text {
                  anchors.top: circ.bottom
                  anchors.topMargin: 6
                  anchors.horizontalCenter: parent.horizontalCenter
                  text: modelData.label
                  color: "#787c99"
                  font.pixelSize: 11
                }
                MouseArea {
                  id: btnMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: {
                    root.pomoDrawerVisible = false;
                    if (modelData.id === "toggle") pomo.toggle();
                    else if (modelData.id === "finish") pomo.finish("finished_early");
                    else if (modelData.id === "cancel") pomo.stop();
                    else if (modelData.id === "done") pomo.finish("completed");
                  }
                }
              }
            }
          }

          // Idle: one clear call to action.
          Rectangle {
            visible: !pomo.active
            width: parent.width
            height: 36
            radius: 8
            color: ctaMouse.containsMouse ? "#8fb0f8" : "#7aa2f7"

            Row {
              anchors.centerIn: parent
              spacing: 8
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "\u{f0415}" // md-plus
                font.family: "Symbols Nerd Font"
                font.pixelSize: 16
                color: "#1a1b26"
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "Start a task"
                font.pixelSize: 13
                font.bold: true
                color: "#1a1b26"
              }
            }
            MouseArea {
              id: ctaMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.openPomoPrompt()
            }
          }
        }
      }
    }
  }

  // Pomodoro prompt: one overlay per monitor (shared state on root, the
  // focused monitor's TextInput takes the keys), like the command menu. The
  // blue duration pill defaults to 25m; typing a leading "1m " / "1h30m " /
  // "90 min " converts it into the pill and leaves the rest as the title.
  // Backspace on an empty field resets the pill to the default.
  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      // Only the monitor you were on: two exclusive-focus overlays at once
      // leave the compositor guessing which one gets the keyboard.
      visible: root.pomoPromptVisible
               && (root.pomoPromptScreen === "" || modelData.name === root.pomoPromptScreen)
      // Focus the field once the surface is mapped and has keyboard focus.
      onVisibleChanged: if (visible) pomoFocusTimer.restart()
      Timer {
        id: pomoFocusTimer
        interval: 60
        onTriggered: { pomoInput.forceActiveFocus(); pomoInput.selectAll(); }
      }
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "pomodoro-prompt"
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.keyboardFocus: root.pomoPromptVisible
        ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

      MouseArea {
        anchors.fill: parent
        onClicked: root.pomoPromptVisible = false
      }

      Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: parent.height * 0.22
        width: 520
        implicitHeight: pomoCol.implicitHeight + 24
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent }

        Column {
          id: pomoCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 12 }
          spacing: 8

          Rectangle {
            width: parent.width
            implicitHeight: 40
            radius: 6
            color: "#24283b"

            Row {
              anchors.fill: parent
              anchors.leftMargin: 8
              anchors.rightMargin: 10
              spacing: 8

              // Duration pill.
              Rectangle {
                id: durPill
                anchors.verticalCenter: parent.verticalCenter
                height: 26
                width: durText.implicitWidth + 20
                radius: 13
                color: root.pomoPromptSec === root.pomoDefaultSec ? "#2e3c64" : "#7aa2f7"
                Behavior on color { ColorAnimation { duration: 120 } }
                Text {
                  id: durText
                  anchors.centerIn: parent
                  text: pomo.fmtDur(root.pomoPromptSec)
                  font.pixelSize: 14
                  font.bold: true
                  color: root.pomoPromptSec === root.pomoDefaultSec ? "#7aa2f7" : "#1a1b26"
                }
              }

              Item {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - durPill.width - parent.spacing
                height: parent.height

                Text {
                  visible: pomoInput.text === ""
                  anchors.verticalCenter: parent.verticalCenter
                  text: "What are you focusing on?  e.g. 25m Fix the lists issue"
                  color: "#565f89"
                  font.pixelSize: 14
                }
                TextInput {
                  id: pomoInput
                  anchors.fill: parent
                  verticalAlignment: TextInput.AlignVCenter
                  color: "#c0caf5"
                  font.pixelSize: 14
                  clip: true
                  focus: root.pomoPromptVisible
                  text: root.pomoPromptText
                  onTextChanged: {
                    var lead = pomo.parseLead(text);
                    if (lead) {
                      root.pomoPromptSec = Math.max(1, Math.min(lead.sec, 12 * 3600));
                      text = lead.rest; // re-enters this handler with the rest
                      return;
                    }
                    root.pomoPromptText = text;
                  }
                  Connections {
                    target: root
                    function onPomoPromptVisibleChanged() {
                      if (root.pomoPromptVisible) { pomoInput.text = root.pomoPromptPrefill; pomoInput.forceActiveFocus(); pomoInput.selectAll(); }
                    }
                  }
                  Keys.onPressed: event => {
                    if (event.key === Qt.Key_Escape) {
                      root.pomoPromptVisible = false; event.accepted = true;
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                      pomo.submit(text, root.pomoPromptSec);
                      root.pomoPromptVisible = false;
                      event.accepted = true;
                    } else if (event.key === Qt.Key_Backspace && text === ""
                               && root.pomoPromptSec !== root.pomoDefaultSec) {
                      root.pomoPromptSec = root.pomoDefaultSec; // un-pill
                      event.accepted = true;
                    }
                  }
                }
              }
            }
          }

          Text {
            text: "Enter to start  ·  Esc to cancel  ·  start with 10m, 1h or 90min to change the duration"
            font.pixelSize: 11
            color: "#565f89"
          }
        }
      }
    }
  }

  // Command menu ("Spotlight"), one overlay per monitor like the VPN popup.
  // Type to filter, Up/Down or Ctrl+K/J to move, Enter to run, Esc/backdrop
  // to close. Selection is shared state on root so every monitor's copy
  // agrees; the focused monitor's TextInput takes the keystrokes.
  property int menuSelected: 0
  property string menuQuery: ""
  // Empty query shows just the actions (a full 130-app dump is noise, like
  // Spotlight showing nothing until you type); any query filters the merged
  // actions+apps list. Capped so the card can't overflow the screen.
  readonly property int menuLimit: 12
  // Open submenu (a menuActions group) or null at the top level; inside one,
  // the query filters only its children.
  property var menuGroup: null
  // Active prefix command (see menuPrefixes), or null for normal search.
  readonly property var menuPrefix: menuGroup ? null
    : (menuPrefixes.find(p => p.key === menuQuery.charAt(0)) || null)
  readonly property var menuFiltered: {
    if (menuPrefix) return menuPrefix.rows(menuQuery.slice(1).trim());
    const q = menuQuery.toLowerCase();
    const src = menuGroup ? (menuGroup.apps ? menuApps : menuGroup.children)
              : q.length === 0 ? menuActions : menuItems;
    return src.filter(e => e.name.toLowerCase().includes(q));
  }
  // Only menuLimit rows are drawn (keeps the card on screen and the per-row
  // icon lookups bounded); the window follows the selection and the wheel.
  property int menuOffset: 0
  readonly property var menuRows: menuFiltered.slice(menuOffset, menuOffset + menuLimit)
  function menuKeepVisible() {
    const maxOff = Math.max(0, menuFiltered.length - menuLimit);
    let off = Math.min(menuOffset, maxOff);
    if (menuSelected < off) off = menuSelected;
    else if (menuSelected >= off + menuLimit) off = menuSelected - menuLimit + 1;
    menuOffset = Math.max(0, Math.min(off, maxOff));
  }
  onMenuSelectedChanged: menuKeepVisible()
  function menuScroll(rows) {
    const maxOff = Math.max(0, menuFiltered.length - menuLimit);
    menuOffset = Math.max(0, Math.min(menuOffset + rows, maxOff));
    // Drag the selection along so it stays inside the window.
    menuSelected = Math.max(menuOffset, Math.min(menuSelected, menuOffset + menuLimit - 1));
  }
  function menuOpenGroup(g) { menuGroup = g; menuQuery = ""; menuSelected = 0; }
  // Back to the top level with the group we left still selected.
  function menuBack() {
    const g = menuGroup;
    menuGroup = null; menuQuery = "";
    menuSelected = Math.max(0, menuActions.indexOf(g));
  }

  onMenuVisibleChanged: { menuQuery = ""; menuSelected = 0; menuOffset = 0; menuGroup = null; }
  onMenuFilteredChanged:
    { if (menuSelected >= menuFiltered.length) menuSelected = Math.max(0, menuFiltered.length - 1); menuKeepVisible(); }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData
      screen: modelData
      visible: root.menuVisible
               && (root.menuScreen === "" || modelData.name === root.menuScreen)
      anchors { top: true; bottom: true; left: true; right: true }
      color: "transparent"
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "command-menu"
      exclusionMode: ExclusionMode.Ignore // full-screen overlay: don't inset by the bar's zone
      // Take keyboard focus while open so the search field receives keys.
      WlrLayershell.keyboardFocus: root.menuVisible
        ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

      // Backdrop: click anywhere outside the card closes.
      MouseArea {
        anchors.fill: parent
        onClicked: root.menuVisible = false
      }

      Rectangle {
        id: menuCard
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: parent.height * 0.22 // upper third, Spotlight-like
        width: 420
        implicitHeight: menuCol.implicitHeight + 20
        radius: 8
        color: "#1a1b26"
        border.width: 1
        border.color: "#7aa2f7"

        MouseArea { anchors.fill: parent } // swallow clicks (don't hit backdrop)

        Column {
          id: menuCol
          anchors { left: parent.left; right: parent.right; top: parent.top
                    leftMargin: 12; rightMargin: 12; topMargin: 10 }
          spacing: 6

          // Search field. Only the copy on a screen that has an active window
          // gets real key focus; forceActiveFocus on show keeps typing flowing.
          Rectangle {
            width: parent.width
            implicitHeight: 34
            radius: 6
            color: "#24283b"

            TextInput {
              id: menuInput
              anchors.fill: parent
              anchors.leftMargin: 10
              anchors.rightMargin: 10
              verticalAlignment: TextInput.AlignVCenter
              color: "#c0caf5"
              font.pixelSize: 14
              clip: true
              focus: root.menuVisible
              text: root.menuQuery
              onTextChanged: root.menuQuery = text
              // Keep this input focused whenever the menu is shown.
              Connections {
                target: root
                function onMenuVisibleChanged() {
                  if (root.menuVisible) { menuInput.text = ""; menuInput.forceActiveFocus(); }
                }
                function onMenuGroupChanged() { menuInput.text = ""; }
              }
              Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape) {
                  if (root.menuGroup) root.menuBack(); else root.menuVisible = false;
                  event.accepted = true;
                } else if (event.key === Qt.Key_Backspace && menuInput.text === "" && root.menuGroup) {
                  root.menuBack(); event.accepted = true;
                } else if (event.key === Qt.Key_Down
                         || (event.key === Qt.Key_J && (event.modifiers & Qt.ControlModifier))) {
                  if (root.menuFiltered.length > 0)
                    root.menuSelected = (root.menuSelected + 1) % root.menuFiltered.length;
                  event.accepted = true;
                } else if (event.key === Qt.Key_Up
                           || (event.key === Qt.Key_K && (event.modifiers & Qt.ControlModifier))) {
                  if (root.menuFiltered.length > 0)
                    root.menuSelected = (root.menuSelected - 1 + root.menuFiltered.length)
                                        % root.menuFiltered.length;
                  event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  if (root.menuFiltered.length > 0) root.runEntry(root.menuFiltered[root.menuSelected]);
                  event.accepted = true;
                }
              }
            }

            // Placeholder shown when empty.
            Text {
              anchors.fill: menuInput
              anchors.leftMargin: 10
              verticalAlignment: Text.AlignVCenter
              visible: root.menuQuery.length === 0
              text: root.menuGroup ? root.menuGroup.name + " \u203a  Search\u2026" : "Search\u2026"
              color: "#565f89"
              font.pixelSize: 14
            }
          }

          // Empty state when the query matches nothing.
          Text {
            width: parent.width
            visible: root.menuFiltered.length === 0
            text: "No matches."
            color: "#a9b1d6"
            font.pixelSize: 13
          }

          Repeater {
            model: root.menuRows

            Rectangle {
              required property var modelData
              required property int index
              width: menuCol.width
              implicitHeight: 34
              radius: 6
              readonly property bool selected: index + root.menuOffset === root.menuSelected
              color: selected ? "#24283b"
                   : rowMa.containsMouse ? "#1f2335" : "transparent"

              MouseArea {
                id: rowMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: root.menuSelected = index + root.menuOffset
                onClicked: root.runEntry(modelData)
              }

              // Spans the row up to the chevron slot, so long names elide
              // instead of running past the card's edge.
              Row {
                id: menuRowContent
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 10
                anchors.rightMargin: 34
                spacing: 10

                // Icon slot (fixed box so names line up). Actions carry a Nerd
                // Font glyph in `icon`; apps carry a .desktop `iconName` (theme
                // name or absolute path) resolved via Quickshell.iconPath. Apps
                // with no/failed icon fall back to a generic app glyph.
                Item {
                  width: 18; height: 18
                  anchors.verticalCenter: parent.verticalCenter
                  // Icon= is either an absolute path (use it directly as a
                  // file:// source) or a theme icon name (resolve via
                  // Quickshell.iconPath, which only does theme lookup).
                  // `check: true` yields "" for a missing theme icon → glyph.
                  readonly property string resolved: {
                    if (!modelData.app) return "";
                    const ic = modelData.iconName || "";
                    if (ic.length === 0) return Quickshell.iconPath("application-x-executable", true);
                    if (ic.charAt(0) === "/") return "file://" + ic;
                    return Quickshell.iconPath(ic, true) || Quickshell.iconPath("application-x-executable", true);
                  }

                  Image {
                    id: appIcon
                    anchors.fill: parent
                    visible: parent.resolved.length > 0 && status === Image.Ready
                    source: parent.resolved
                    sourceSize.width: 18
                    sourceSize.height: 18
                    fillMode: Image.PreserveAspectFit
                    asynchronous: true
                  }
                  Text {
                    anchors.centerIn: parent
                    visible: !appIcon.visible
                    // Action glyph, or generic-app glyph when an app icon
                    // didn't resolve.
                    text: modelData.app ? "\u{f0614}" : modelData.icon // md-apps
                    font.family: "Symbols Nerd Font"
                    font.pixelSize: 16
                    color: selected ? "#7aa2f7" : "#a9b1d6"
                  }
                }
                // Search hits inside a group get a dim "Group ›" prefix, as its
                // own plain Text (no markup, so app names need no escaping).
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: !!modelData.crumb
                  text: (modelData.crumb || "") + " \u203a"
                  color: "#565f89"
                  font.pixelSize: 14
                }
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  width: Math.max(0, menuRowContent.width - x) // the rest of the row
                  elide: Text.ElideRight
                  text: modelData.name
                  color: "#c0caf5"
                  font.pixelSize: 14
                }
              }

              // Groups open a submenu.
              Text {
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                anchors.rightMargin: 10
                visible: root.menuIsGroup(modelData)
                text: "\u{f0142}" // md-chevron-right
                font.family: "Symbols Nerd Font"
                font.pixelSize: 16
                color: "#565f89"
              }
            }
          }

          // Prefix cheat sheet on the empty top level.
          Text {
            width: parent.width
            visible: root.menuQuery.length === 0 && !root.menuGroup
            horizontalAlignment: Text.AlignRight
            text: root.menuPrefixes.map(p => p.key + " " + p.label).join("   ")
            color: "#565f89"
            font.pixelSize: 11
          }

          // Position in a list longer than the window (e.g. Apps).
          Text {
            width: parent.width
            visible: root.menuFiltered.length > root.menuLimit
            horizontalAlignment: Text.AlignRight
            text: (root.menuOffset + 1) + "\u2013" + (root.menuOffset + root.menuRows.length)
                  + " of " + root.menuFiltered.length
            color: "#565f89"
            font.pixelSize: 11
          }

          // Wheel scrolls the window (3 rows per notch).
          WheelHandler {
            onWheel: event => root.menuScroll(event.angleDelta.y < 0 ? 3 : -3)
          }
        }
      }
    }
  }
}
