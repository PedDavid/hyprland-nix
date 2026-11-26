import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "TilingHintsModel.js" as Model

// Tiling hints: while SUPER is held, draw the keys that act on each window in
// and around its frame. Adapted from github.com/AledLewis/omarchy-tiling-hints
// (Service.qml @ d95018c, MIT License, Copyright (c) 2026 AledLewis) for this
// standalone Nix Hyprland session:
//
// - Keys come from $XDG_RUNTIME_DIR/hypr-keybindings.txt, which hyprland.lua
//   writes from its described `bind(...)` calls on every config load, in the
//   same "SUPER SHIFT + LEFT → description" form as Omarchy's
//   `omarchy-menu-keybindings --print`. Hints are looked up by those
//   descriptions, so a hint whose bind has no description just disappears.
// - Omarchy's Commons (Style/Color/Translations/ShellIpc) are replaced by the
//   Tokyo Night values used across shell.qml, plain English labels and an
//   IpcHandler.
// - The Hymission sidebar tile is drawn too (it's on screen next to the main
//   workspace), and the hint lists match our binds (region fullscreen,
//   consume-or-expel, no minimize/pop-out).
//
// Driven by a hold bind at the end of hyprland.lua:
//   qs -p <shell.qml> ipc call tiling-hints start|stop|toggle|state
// (not show/hide: `qs ipc call <target> show` lists the target instead).
// The overlay is visual only: its input region is empty and it never takes
// keyboard focus, so every SUPER chord and SUPER+drag still reaches Hyprland.
Scope {
  id: root

  // Wait this long after SUPER goes down before drawing, so quick chords
  // such as SUPER+RETURN never flash the overlay.
  property int showDelay: 1000
  // A hold bind can miss its release (a VT switch, the lock screen taking the
  // keyboard). Never leave the overlay stuck for longer than this.
  property int maxHold: 30000

  property bool held: false
  property bool opened: false

  // Bind descriptions -> keycaps.
  property var binds: ({})

  // ---- theme (Tokyo Night, as in shell.qml)
  readonly property QtObject col: QtObject {
    readonly property color text: "#c0caf5"
    readonly property color surface: "#e61a1b26"
    readonly property color border: "#565f89"
    readonly property color accent: "#7aa2f7"
    readonly property color background: "#1a1b26"
    readonly property color foreground: "#c0caf5"
    readonly property color muted: "#787c99"
  }
  readonly property QtObject st: QtObject {
    readonly property string family: Qt.application.font.family
    readonly property int body: 13
    readonly property int bodySmall: 11
    readonly property int caption: 10
    readonly property int heading: 15
    readonly property int title: 15
    readonly property int displayLarge: 48
    readonly property int xxs: 2
    readonly property int xs: 3
    readonly property int sm: 6
    readonly property int md: 8
    readonly property int lg: 12
    readonly property int xl: 16
    readonly property int huge: 24
    readonly property int cornerRadius: 8
    readonly property int borderWidth: 1
  }

  function show() {
    if (held) return
    held = true
    Hyprland.refreshToplevels()
    Hyprland.refreshMonitors()
    showTimer.restart()
    stuckTimer.restart()
  }

  function hide() {
    held = false
    opened = false
    showTimer.stop()
    stuckTimer.stop()
  }

  Timer {
    id: showTimer
    interval: root.showDelay
    onTriggered: if (root.held) root.opened = true
  }

  Timer {
    id: stuckTimer
    interval: root.maxHold
    onTriggered: root.hide()
  }

  // Windows move under the overlay while SUPER is held (SUPER+SHIFT+HJKL
  // swaps, SUPER+HJKL refocuses): follow along.
  Timer {
    id: refreshDebounce
    interval: 40
    onTriggered: { Hyprland.refreshToplevels(); Hyprland.refreshMonitors() }
  }

  // Some layout changes emit no Hyprland event (togglesplit), so poll window
  // geometry while the overlay is up. Frames only rebuild when something moved.
  Timer {
    interval: 50
    repeat: true
    running: root.opened
    onTriggered: Hyprland.refreshToplevels()
  }

  // How Hyprland picks between several windows on one side of the active one:
  // 0 most recently focused, 1 longest shared edge.
  property int focusMethod: 0

  Process {
    id: focusMethodProc
    command: ["hyprctl", "getoption", "binds:focus_preferred_method", "-j"]
    stdout: StdioCollector {
      onStreamFinished: {
        try { root.focusMethod = Number(JSON.parse(this.text).int) || 0 } catch (e) { root.focusMethod = 0 }
      }
    }
  }

  // Hyprland's own window-move animation, so frames slide with their windows.
  property var moveAnimation: ({ duration: 0, bezier: [0.23, 1, 0.32, 1] })

  Process {
    id: animationsProc
    command: ["hyprctl", "animations", "-j"]
    stdout: StdioCollector {
      onStreamFinished: root.moveAnimation = Model.windowMoveAnimation(this.text)
    }
  }

  FileView {
    id: bindsFile
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/hypr-keybindings.txt"
    watchChanges: true
    onFileChanged: reload()
    onLoaded: root.binds = Model.parsePrinted(text())
  }

  // Hymission sidebar (see ~/.local/bin/,hyprland-regionctl): its windows are
  // on screen beside the main workspace unless the sidebar is hidden.
  property bool sidebarHidden: false
  FileView {
    id: regionState
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/hypr-regionctl/state.json"
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      try { root.sidebarHidden = !!JSON.parse(text()).sidebar_hidden } catch (e) { root.sidebarHidden = false }
    }
  }

  // Events a SUPER chord causes. While SUPER is held but the overlay isn't up
  // yet, each one restarts the delay, so SUPER+HJKL-ing around never brings
  // it up; it appears only once you pause. Hyprland has no per-keystroke
  // event, so chords that change nothing it reports (resize, togglesplit)
  // don't reset the delay. App noise (title changes, urgency) is ignored.
  readonly property var chordEvents: ({
    activewindowv2: 1, workspacev2: 1, focusedmonv2: 1, movewindowv2: 1, swapwindow: 1,
    openwindow: 1, closewindow: 1, changefloatingmode: 1, fullscreen: 1,
    moveworkspacev2: 1, activespecialv2: 1, togglegroup: 1, moveintogroup: 1,
    moveoutofgroup: 1, pin: 1
  })

  readonly property var passiveLayers: ({
    "tiling-hints": 1, notifications: 1, "share-highlight": 1, hyprpaper: 1, quickshell: 1
  })

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "configreloaded") { bindsFile.reload(); animationsProc.running = true; focusMethodProc.running = true }
      if (!root.held) return
      // A SUPER chord that opened another overlay (SUPER+A annotate, the
      // launcher, popups) is done with the hold. Those overlays take the
      // keyboard, so the Super_L release bind may never fire; drop the hold
      // instead of popping the hints over them. Layers that appear on their
      // own (notifications, share highlight) don't count.
      if (name === "openlayer" && !root.passiveLayers[String(event.data)]) { root.hide(); return }
      refreshDebounce.restart()
      if (!root.opened && root.chordEvents[name]) showTimer.restart()
    }
  }

  Component.onCompleted: { animationsProc.running = true; focusMethodProc.running = true }

  IpcHandler {
    target: "tiling-hints"
    function start(): string { root.show(); return "ok" }
    function stop(): string { root.hide(); return "ok" }
    function toggle(): string { if (root.held) root.hide(); else root.show(); return "ok" }
    function state(): string { return root.opened ? "open" : (root.held ? "pending" : "closed") }
  }

  // ------------------------------------------------------------ hint sets
  // `desc` must match a description given in hyprland.lua; an array means
  // "first one that is bound".

  function edgeHints(dir) {
    var focus = { l: "Focus on left window", r: "Focus on right window", u: "Focus on above window", d: "Focus on below window" }
    var swap = { l: "Swap window to the left", r: "Swap window to the right", u: "Swap window up", d: "Swap window down" }
    var word = { l: "left", r: "right", u: "up", d: "down" }
    return Model.resolve([
      { desc: focus[dir], label: "focus" },
      { desc: swap[dir], label: "swap" },
      { desc: ["Consume or expel " + word[dir], "Move window to group " + word[dir]], label: "join / leave group" }
    ], binds)
  }

  function monitorHints(dir) {
    var word = { l: "left", r: "right", u: "up", d: "down" }
    return Model.resolve([
      { desc: "Move window to " + word[dir] + " monitor", label: "window to monitor" },
      { desc: "Move workspace to " + word[dir] + " monitor", label: "workspace to monitor" }
    ], binds)
  }

  function windowHints(win, compact) {
    var all = [
      { desc: "Close window", label: "close", core: true },
      { desc: "Toggle window floating/tiling", label: win.floating ? "tile" : "float", core: true },
      { desc: "Full screen", label: "fullscreen (region)", core: true },
      { desc: "Toggle window split", label: "flip split", tiledOnly: true, core: true },
      { desc: "Full screen (whole monitor)", label: "fullscreen (monitor)" },
      { desc: "Maximize window", label: "maximize" },
      { desc: "Pseudo window", label: "pseudotile", tiledOnly: true },
      { desc: "Toggle window grouping", label: win.groupSize ? "dissolve group" : "make group" },
      { desc: "Move window to scratchpad", label: "to scratchpad" },
      { desc: "Toggle centered master layout", label: "centred master" }
    ]
    var picked = all.filter(function(h) {
      if (h.tiledOnly && win.floating) return false
      // A small window keeps just the actions people reach for most.
      if (compact && !h.core) return false
      return true
    })
    var out = Model.resolve(picked, binds)
    // SUPER+ALT+1/2/3 re-tile into gTile columns; one row for all three.
    var gtile = Model.rangeHint(binds, "gTile centre", "gTile right", "gTile column")
    if (gtile && !compact) out.push(gtile)
    return out
  }

  function resizeHints() {
    return Model.resolve([
      { desc: "Window narrower", label: "narrower" },
      { desc: "Window wider", label: "wider" },
      { desc: "Window shorter", label: "shorter" },
      { desc: "Window taller", label: "taller" }
    ], binds)
  }

  function groupHints() {
    return Model.resolve([
      { desc: "Next window in group", label: "next tab" },
      { desc: "Previous window in group", label: "previous tab" },
      { desc: "Move active window out of group", label: "leave group" }
    ], binds)
  }

  function stripHints() {
    var out = []
    var ws = Model.rangeHint(binds, "Switch to workspace 1", "Switch to workspace 10", "workspace")
    if (ws) out.push(ws)
    var send = Model.rangeHint(binds, "Move window to workspace 1", "Move window to workspace 10", "send window")
    if (send) out.push(send)
    return out.concat(Model.resolve([
      { desc: "Next workspace", label: "next" },
      { desc: "Former workspace", label: "last" },
      { desc: "Toggle scratchpad", label: "scratchpad" },
      { desc: "Toggle workspace layout", label: "layout" },
      { desc: "Move window", label: "move" },
      { desc: "Resize window", label: "resize" },
      { desc: "Command menu", label: "menu" }
    ], binds))
  }

  function emptyHints() {
    return Model.resolve([
      { desc: "Terminal", label: "terminal" },
      { desc: "Browser", label: "browser" },
      { desc: "Command menu", label: "menu" },
      { desc: "Toggle scratchpad", label: "scratchpad" }
    ], binds)
  }

  // ------------------------------------------------------------ pieces

  readonly property var emptyWindow: ({
    address: "", x: 0, y: 0, w: 0, h: 0, active: false, floating: false, fullscreen: 0, groupSize: 0,
    appClass: "", fromActive: "", neighbors: { l: false, r: false, u: false, d: false },
    monitorToward: { l: false, r: false, u: false, d: false }
  })

  // kitty windows get a unique `kitty-<ns>` class (see ,hyprland-terminal-cwd);
  // show them as plain "kitty".
  function prettyClass(c) {
    var s = String(c || "").replace(/^kitty-\d+$/, "kitty")
    return s.length > 28 ? s.slice(0, 27) + "…" : s
  }

  // Matches Hyprland's window-move animation curve and length.
  component FrameMotion: NumberAnimation {
    duration: root.moveAnimation.duration
    easing.type: Easing.Bezier
    easing.bezierCurve: root.moveAnimation.bezier.concat([1, 1])
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.col.text
    font.family: root.st.family
    font.pixelSize: root.st.body
  }

  component Keycap: Rectangle {
    property string label: ""
    implicitWidth: Math.max(capText.implicitWidth + root.st.md * 2, implicitHeight)
    implicitHeight: capText.implicitHeight + root.st.xs * 2
    radius: Math.min(root.st.cornerRadius, root.st.sm)
    color: Qt.alpha(root.col.foreground, 0.12)
    border.width: root.st.borderWidth
    border.color: Qt.alpha(root.col.foreground, 0.35)
    PlainText {
      id: capText
      anchors.centerIn: parent
      text: parent.label
      font.bold: true
      font.pixelSize: root.st.bodySmall
    }
  }

  // One hint: its keycaps, then what it does.
  component HintRow: Row {
    property var hint: ({ keys: [], label: "" })
    spacing: root.st.sm
    Row {
      spacing: root.st.xxs
      anchors.verticalCenter: parent.verticalCenter
      Repeater {
        model: hint.keys
        delegate: Keycap { required property var modelData; label: modelData }
      }
    }
    PlainText {
      anchors.verticalCenter: parent.verticalCenter
      text: hint.label
      opacity: 0.85
    }
  }

  component Card: Rectangle {
    default property alias content: inner.data
    property int pad: root.st.lg
    implicitWidth: inner.implicitWidth + pad * 2
    implicitHeight: inner.implicitHeight + pad * 2
    width: implicitWidth
    height: implicitHeight
    radius: root.st.cornerRadius
    color: root.col.surface
    border.width: root.st.borderWidth
    border.color: root.col.border
    Column {
      id: inner
      x: parent.pad
      y: parent.pad
      spacing: root.st.sm
    }
  }

  // A card of hints for one edge of a window.
  component EdgeCard: Card {
    property var hints: []
    Repeater {
      model: hints
      delegate: HintRow { required property var modelData; hint: modelData }
    }
  }

  // Wraps one card so the monitor's layout pass can place it. It reports its
  // size while `wanted`, and sits wherever the pass put it (in screen
  // coordinates, made local to its window frame, which may be animating).
  component Placed: Item {
    property var host: null
    property string cardId: ""
    property bool wanted: false
    property var frameRect: ({ x: 0, y: 0 })
    default property alias content: holder.data

    readonly property var place: host ? host.placements[cardId] : undefined
    readonly property int measuredW: Math.ceil(holder.childrenRect.width)
    readonly property int measuredH: Math.ceil(holder.childrenRect.height)

    width: measuredW
    height: measuredH
    x: place ? place.x - frameRect.x : 0
    y: place ? place.y - frameRect.y : 0
    visible: wanted && !!place && !place.hidden

    function report() { if (host) host.reportCard(cardId, wanted ? measuredW : 0, wanted ? measuredH : 0) }
    onWantedChanged: report()
    onMeasuredWChanged: report()
    onMeasuredHChanged: report()
    onCardIdChanged: report()
    onHostChanged: report()
    Component.onCompleted: report()
    Component.onDestruction: if (host) host.reportCard(cardId, 0, 0)

    Item { id: holder }
  }

  // ------------------------------------------------------------ surfaces

  Variants {
    model: Quickshell.screens

    delegate: Component {
      PanelWindow {
        id: win

        required property var modelData
        screen: modelData

        readonly property var monitor: Hyprland.monitorFor(modelData)
        readonly property var monitorIpc: monitor ? monitor.lastIpcObject : null
        readonly property bool focused: !!monitor && Hyprland.focusedMonitor === monitor

        // Workspaces on screen. An open special workspace sits on top of the
        // regular one and is what SUPER chords act on. Otherwise the main
        // workspace plus, with Hymission, the sidebar tiles ("sidebar:1",
        // "sidebar:2", ...). While a sidebar has focus it is the monitor's
        // "active" workspace, so remember the last main one to keep drawing it.
        function isSidebar(name) { return /^sidebar:\d+$/.test(String(name)) }
        property string lastMainWorkspace: ""
        readonly property string activeWorkspaceName: monitorIpc && monitorIpc.activeWorkspace
          ? String(monitorIpc.activeWorkspace.name || "") : ""
        onActiveWorkspaceNameChanged: if (activeWorkspaceName && !isSidebar(activeWorkspaceName)) lastMainWorkspace = activeWorkspaceName
        readonly property string specialWorkspaceName: monitorIpc && monitorIpc.specialWorkspace
          ? String(monitorIpc.specialWorkspace.name || "") : ""
        readonly property string mainWorkspace: isSidebar(activeWorkspaceName) ? lastMainWorkspace : activeWorkspaceName

        function logicalRect(ipc) {
          var scale = Number(ipc.scale || 1) || 1
          var rotated = Number(ipc.transform || 0) % 2 === 1
          var w = Number(ipc.width || 0) / scale, h = Number(ipc.height || 0) / scale
          return { x: Number(ipc.x || 0), y: Number(ipc.y || 0), w: rotated ? h : w, h: rotated ? w : h }
        }

        readonly property var liveLayout: {
          if (!root.opened || !monitor || !monitorIpc) return []
          var active = Hyprland.activeToplevel
          var activeAddress = active ? "0x" + String(active.address).replace(/^0x/, "") : ""
          var mx = Number(monitorIpc.x || 0)
          var my = Number(monitorIpc.y || 0)
          var monId = Number(monitorIpc.id)
          var windows = []
          var sidebars = {} // sidebar workspace name -> its windows
          var toplevels = Hyprland.toplevels.values
          for (var i = 0; i < toplevels.length; i++) {
            var ipc = toplevels[i].lastIpcObject
            if (!ipc || !ipc.workspace || Number(ipc.monitor) !== monId) continue
            var name = String(ipc.workspace.name)
            var side = !specialWorkspaceName && !root.sidebarHidden && isSidebar(name)
            if (name !== (specialWorkspaceName || mainWorkspace) && !side) continue
            var w = Model.normalizeClient(ipc, mx, my, activeAddress)
            if (!w) continue
            if (side) (sidebars[name] = sidebars[name] || []).push(w)
            else windows.push(w)
          }
          // A tile shows one workspace at a time, but Hyprland reports every
          // sidebar workspace's windows at its tile position. Where two
          // sidebars overlap, keep the one focused most recently.
          var picked = []
          var names = Object.keys(sidebars).sort(function(a, b) {
            var fa = Math.min.apply(null, sidebars[a].map(function(x) { return x.focusHistory }))
            var fb = Math.min.apply(null, sidebars[b].map(function(x) { return x.focusHistory }))
            return fa - fb
          })
          for (var n = 0; n < names.length; n++) {
            var ws = sidebars[names[n]]
            var clash = ws.some(function(a) { return picked.some(function(b) {
              return Model.overlap(a.x, a.x + a.w, b.x, b.x + b.w) > 0 && Model.overlap(a.y, a.y + a.h, b.y, b.y + b.h) > 0
            }) })
            if (!clash) picked = picked.concat(ws)
          }
          windows = windows.concat(picked)
          var monitors = []
          var all = Hyprland.monitors.values
          for (var j = 0; j < all.length; j++) if (all[j].lastIpcObject) monitors.push(logicalRect(all[j].lastIpcObject))
          return Model.build(windows, logicalRect(monitorIpc), monitors, root.focusMethod)
        }

        // What is drawn. liveLayout re-evaluates on every poll; this only
        // changes when the windows do, and frames are keyed by address so a
        // moved window's frame animates rather than being rebuilt.
        property var layout: []
        property string layoutSignature: ""
        readonly property var byAddress: {
          var map = {}
          for (var i = 0; i < layout.length; i++) map[layout[i].address] = layout[i]
          return map
        }

        ListModel { id: frameModel }

        // ---- card layout pass
        property var cardSizes: ({})
        property var placements: ({})

        function reportCard(id, w, h) {
          var old = cardSizes[id]
          if (!(w > 0 && h > 0)) {
            if (!old) return
            var without = {}
            for (var k in cardSizes) if (k !== id) without[k] = cardSizes[k]
            cardSizes = without
          } else {
            if (old && old.w === w && old.h === h) return
            var next = {}
            for (var key in cardSizes) next[key] = cardSizes[key]
            next[id] = { w: w, h: h }
            cardSizes = next
          }
          Qt.callLater(win.placeAll)
        }

        readonly property var stripRect: strip.visible
          ? { x: strip.x, y: strip.y, w: strip.width, h: strip.height } : null
        onStripRectChanged: Qt.callLater(win.placeAll)
        onLayoutChanged: Qt.callLater(win.placeAll)

        function placeAll() {
          placements = Model.placeCards(layout, cardSizes, stripRect ? [stripRect] : [], {
            inset: root.st.xl,
            gap: root.st.md,
            screen: { w: win.width, h: win.height }
          })
        }

        onLiveLayoutChanged: {
          var signature = Model.signature(liveLayout)
          if (signature === layoutSignature) return
          layoutSignature = signature
          var next = liveLayout
          var wanted = {}
          for (var i = 0; i < next.length; i++) wanted[next[i].address] = true
          for (var j = frameModel.count - 1; j >= 0; j--)
            if (!wanted[frameModel.get(j).address]) frameModel.remove(j)
          layout = next
          var have = {}
          for (var k = 0; k < frameModel.count; k++) have[frameModel.get(k).address] = true
          for (var m = 0; m < next.length; m++)
            if (!have[next[m].address]) frameModel.append({ address: next[m].address })
        }

        readonly property var reserved: monitorIpc && monitorIpc.reserved ? monitorIpc.reserved : [0, 0, 0, 0]

        visible: root.opened && !!monitor
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        anchors { top: true; left: true; bottom: true; right: true }
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        WlrLayershell.namespace: "tiling-hints"
        // Visual only: never take a click or a SUPER+drag.
        mask: Region {}

        Repeater {
          model: frameModel

          delegate: Item {
            id: frame
            required property string address
            readonly property var w: win.byAddress[address] || root.emptyWindow
            readonly property bool compact: w.w < 520 || w.h < 380

            // The active window's chips sit above its neighbours'.
            z: w.active ? 1 : 0
            x: w.x
            y: w.y
            width: w.w
            height: w.h

            Behavior on x { FrameMotion {} }
            Behavior on y { FrameMotion {} }
            Behavior on width { FrameMotion {} }
            Behavior on height { FrameMotion {} }

            // Dim the other windows so the active one and the cards stand out.
            // No border of our own: Hyprland's border already marks the active
            // window, and a second one never lined up with it (upstream draws
            // one for Omarchy's rounded corners; we use rounding 0).
            Rectangle {
              anchors.fill: parent
              visible: !frame.w.active
              color: Qt.alpha(root.col.background, 0.45)
            }

            // ---- active window: actions in the middle, edges on the edges
            Placed {
              host: win
              cardId: frame.address + "|center"
              wanted: frame.w.active
              frameRect: frame.w
              Card {
                PlainText {
                  text: root.prettyClass(frame.w.appClass) + "  ·  " + (frame.w.fullscreen ? "fullscreen"
                    : frame.w.floating ? "floating"
                    : frame.w.groupSize ? "group of " + frame.w.groupSize
                    : "tiled")
                  font.bold: true
                  font.pixelSize: root.st.title
                  color: root.col.accent
                }
                Grid {
                  columns: frame.compact ? 1 : 2
                  columnSpacing: root.st.huge
                  rowSpacing: root.st.sm
                  Repeater {
                    model: frame.w.active ? root.windowHints(frame.w, frame.compact) : []
                    delegate: HintRow { required property var modelData; hint: modelData }
                  }
                }
              }
            }

            Repeater {
              model: frame.w.active && !frame.w.fullscreen ? ["l", "r", "u", "d"] : []
              delegate: Placed {
                id: edge
                required property var modelData
                readonly property var hints: frame.w.neighbors[modelData] ? root.edgeHints(modelData).slice(0, frame.compact ? 2 : 3)
                  : frame.w.monitorToward[modelData] ? root.monitorHints(modelData)
                  : []
                host: win
                cardId: frame.address + "|edge-" + modelData
                wanted: hints.length > 0
                frameRect: frame.w
                EdgeCard { hints: edge.hints }
              }
            }

            // Resize keys hug the bottom-right corner, where the size changes.
            // Optional: dropped when the window has no room left for them.
            Placed {
              host: win
              cardId: frame.address + "|resize"
              wanted: frame.w.active && !frame.w.floating && !frame.w.fullscreen
              frameRect: frame.w
              Card {
                pad: root.st.md
                PlainText { text: "RESIZE"; opacity: 0.7; font.pixelSize: root.st.caption }
                Repeater {
                  model: frame.w.active ? root.resizeHints() : []
                  delegate: HintRow { required property var modelData; hint: modelData }
                }
              }
            }

            // Tabbed group controls sit along the top, where the tabs are.
            Placed {
              host: win
              cardId: frame.address + "|group"
              wanted: frame.w.active && frame.w.groupSize > 0
              frameRect: frame.w
              Card {
                pad: root.st.md
                Repeater {
                  model: frame.w.active && frame.w.groupSize > 0 ? root.groupHints() : []
                  delegate: HintRow { required property var modelData; hint: modelData }
                }
              }
            }

            // ---- neighbours: the arrow that reaches them from the active window
            Placed {
              host: win
              cardId: frame.address + "|target"
              wanted: frame.w.fromActive !== ""
              frameRect: frame.w
              Column {
                spacing: root.st.md
                PlainText {
                  anchors.horizontalCenter: parent.horizontalCenter
                  text: Model.arrow(frame.w.fromActive)
                  font.pixelSize: Math.min(96, Math.max(root.st.displayLarge, Math.min(frame.width, frame.height) / 5))
                  font.bold: true
                  color: root.col.accent
                }
                Card {
                  anchors.horizontalCenter: parent.horizontalCenter
                  Repeater {
                    model: frame.w.fromActive ? root.edgeHints(frame.w.fromActive).slice(0, 2) : []
                    delegate: HintRow { required property var modelData; hint: modelData }
                  }
                }
              }
            }

            // Windows that are neither active nor next to it just get named.
            Placed {
              host: win
              cardId: frame.address + "|name"
              wanted: !frame.w.active && frame.w.fromActive === "" && frame.w.appClass !== ""
              frameRect: frame.w
              PlainText {
                text: root.prettyClass(frame.w.appClass)
                opacity: 0.7
                font.pixelSize: root.st.heading
              }
            }
          }
        }

        // Empty workspace: what to open.
        Card {
          visible: win.focused && win.layout.length === 0
          anchors.centerIn: parent
          PlainText {
            text: "Empty workspace"
            font.bold: true
            font.pixelSize: root.st.title
            color: root.col.accent
          }
          Repeater {
            model: win.focused ? root.emptyHints() : []
            delegate: HintRow { required property var modelData; hint: modelData }
          }
        }

        // Workspace keys along the bottom of the focused monitor.
        Card {
          id: strip
          visible: win.focused
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.bottom: parent.bottom
          anchors.bottomMargin: Number(win.reserved[3] || 0) + root.st.huge
          pad: root.st.md
          Row {
            spacing: root.st.huge
            Repeater {
              model: win.focused ? root.stripHints() : []
              delegate: HintRow { required property var modelData; hint: modelData }
            }
          }
        }
      }
    }
  }
}
