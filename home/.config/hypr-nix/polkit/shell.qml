// Standalone polkit authentication agent — a trimmed copy of Omarchy 4's
// shell/plugins/polkit/PolkitAgent.qml (github.com/omacom/omarchy, v4.0.0),
// with its Commons/Ui deps inlined as the tokyo-night values this session uses.
// Dropped: fingerprint mode (no pam_fprintd here) and live theme switching.
// Added: a "Kiro" pill when the request came through ~/.config/kiro/bin/pkexec,
// which tags the command as `/usr/bin/env KIRO_SESSION=<title>/<id> ...`.
// Quickshell's AuthFlow doesn't expose polkit.subject-pid, so the tag in the
// message is the only signal — advisory, not proof (see that shim's header).
//
// Run as its own process (replaces hyprpolkitagent; only one agent per session):
//   quickshell -p ~/.config/hypr-nix/polkit/shell.qml
import QtQuick
import Quickshell
import Quickshell.Services.Polkit
import Quickshell.Wayland

ShellRoot {
  id: root

  // tokyo-night (omarchy themes/tokyo-night/colors.toml) mapped like Color.polkit.*
  readonly property color accent: "#7aa2f7"
  readonly property color background: "#1a1b26"
  readonly property color foreground: "#a9b1d6"
  readonly property color textError: "#f7768e"
  readonly property color scrim: Qt.rgba(0x1a / 255, 0x1b / 255, 0x26 / 255, 0.5)
  readonly property string fontFamily: "JetBrainsMono Nerd Font"
  readonly property int fieldHeight: 42
  readonly property int contentMargin: 18
  readonly property int borderWidth: 2 // hyprland border_size
  readonly property int gapsOut: 5

  property bool closing: false
  property bool submitted: false
  property bool errorFlash: false
  property bool responseRequired: false
  property bool responseVisible: false
  property string currentMessage: ""
  property int shakeOffset: 0

  readonly property bool dialogVisible: polkitAgent.isActive || closing
  readonly property var request: parseMessage(currentMessage)

  // "Authentication is needed to run `CMD' as the super user" -> { command, kiro }
  // CMD may carry the shim's tag: /usr/bin/env KIRO_SESSION=Title_Words/abcd1234 PROG ARGS
  function parseMessage(message) {
    var text = String(message || "")
    var m = text.match(/^Authentication is (?:needed|required) to run [`']([^`']+)[`'] as /i)
    if (!m) return { label: text, kiro: "" }
    var cmd = m[1]
    var kiro = ""
    var k = cmd.match(/^\/usr\/bin\/env KIRO_SESSION=(\S+) (.*)$/)
    if (k) {
      var slash = k[1].lastIndexOf("/")
      var title = (slash >= 0 ? k[1].slice(0, slash) : "").replace(/_/g, " ")
      var id = slash >= 0 ? k[1].slice(slash + 1) : k[1]
      kiro = title ? title + "  ·  " + id : id
      cmd = k[2]
    }
    return { label: "Authorize running '" + cmd + "'", kiro: kiro }
  }

  function syncFromFlow() {
    var flow = polkitAgent.flow
    if (!flow) return
    currentMessage = String(flow.message || "Authentication is needed...")
    responseRequired = !!flow.isResponseRequired
    responseVisible = !!flow.responseVisible
    if (responseRequired) submitted = false
  }

  function resetSnapshot() {
    currentMessage = ""
    responseRequired = false
    responseVisible = false
    errorFlash = false
    submitted = false
    passwordInput.text = ""
  }

  function beginFlow() {
    closeTimer.stop()
    closing = false
    submitted = false
    passwordInput.text = ""
    Qt.callLater(selectOwnIdentity) // outside the signal: it restarts the PAM session
    syncFromFlow()
    Qt.callLater(refocus)
  }

  // polkit offers every admin (here: all of group `sudo`) and Quickshell picks
  // the first — another admin account, not us — so PAM checked our password against the
  // wrong account. Prefer the user running this agent, like hyprpolkitagent.
  function selectOwnIdentity() {
    var flow = polkitAgent.flow
    var me = Quickshell.env("USER")
    if (!flow || !me) return
    var ids = flow.identities
    for (var i = 0; i < ids.length; i++) {
      var id = ids[i]
      if (!id.isGroup && (id.string === me || id.displayName === me)) {
        if (flow.selectedIdentity !== id) flow.selectedIdentity = id
        return
      }
    }
    console.warn("own user not among polkit identities:", ids.map(function(x) { return x.string }).join(", "))
  }

  function refocus() {
    if (dialogVisible) passwordInput.forceActiveFocus()
  }

  function submitResponse() {
    var flow = polkitAgent.flow
    if (!flow || !flow.isResponseRequired) return
    submitted = true
    errorFlash = false
    flow.submit(passwordInput.text)
    passwordInput.text = ""
  }

  function cancelRequest() {
    var flow = polkitAgent.flow
    passwordInput.text = ""
    submitted = false
    closing = true
    closeTimer.restart()
    if (flow) flow.cancelAuthenticationRequest()
  }

  function triggerFailureFeedback() {
    submitted = false
    errorFlash = true
    passwordInput.text = ""
    errorTimer.restart()
    shakeAnimation.restart()
    Qt.callLater(refocus)
  }

  Timer {
    id: closeTimer
    interval: 300
    onTriggered: { root.closing = false; root.resetSnapshot() }
  }

  Timer {
    id: errorTimer
    interval: 1200
    onTriggered: root.errorFlash = false
  }

  SequentialAnimation {
    id: shakeAnimation
    NumberAnimation { target: root; property: "shakeOffset"; to: -8; duration: 35; easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 8; duration: 50; easing.type: Easing.InOutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 0; duration: 55; easing.type: Easing.OutQuad }
  }

  PolkitAgent {
    id: polkitAgent
    path: "/org/hyprnix/PolkitAgent"

    onAuthenticationRequestStarted: root.beginFlow()
    onIsActiveChanged: {
      if (isActive) root.syncFromFlow()
      else if (!root.closing) root.resetSnapshot()
    }
    onIsRegisteredChanged: {
      if (isRegistered) console.log("polkit agent registered")
      else console.warn("polkit agent is not registered; another agent may be running")
    }
  }

  Connections {
    target: polkitAgent.flow

    function onIsResponseRequiredChanged() {
      root.syncFromFlow()
      if (!polkitAgent.flow || !polkitAgent.flow.isResponseRequired) passwordInput.text = ""
      Qt.callLater(root.refocus)
    }
    function onResponseVisibleChanged() { root.syncFromFlow() }
    function onAuthenticationFailed() {
      root.syncFromFlow()
      // Switching identity in beginFlow() ends the first session as a failure
      // before anything was typed; only react to failures of a submitted password.
      if (root.submitted) root.triggerFailureFeedback()
    }
    function onAuthenticationSucceeded() { root.closing = true; closeTimer.restart() }
    function onAuthenticationRequestCancelled() { root.closing = true; closeTimer.restart() }
  }

  PanelWindow {
    id: panel
    visible: root.dialogVisible
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "hyprnix-polkit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle { anchors.fill: parent; color: root.scrim }
    MouseArea { anchors.fill: parent; onClicked: root.refocus() }

    // Password card: lock glyph + field.
    Rectangle {
      id: card
      width: Math.min(312, Math.max(260, panel.width - root.gapsOut * 2))
      height: root.fieldHeight + root.contentMargin * 2
      anchors.centerIn: parent
      anchors.horizontalCenterOffset: root.shakeOffset
      color: root.background
      border.color: root.errorFlash ? root.textError : root.accent
      border.width: root.borderWidth

      Row {
        anchors.fill: parent
        anchors.margins: root.contentMargin
        spacing: 14

        Text {
          text: "\uf023" // lock
          color: root.errorFlash ? root.textError : root.accent
          font.family: root.fontFamily
          font.pixelSize: 18
          width: 26
          height: root.fieldHeight
          horizontalAlignment: Text.AlignHCenter
          verticalAlignment: Text.AlignVCenter
        }

        Item {
          width: parent.width - 40
          height: root.fieldHeight

          TextInput {
            id: passwordInput
            anchors.fill: parent
            verticalAlignment: TextInput.AlignVCenter
            clip: true
            selectionColor: "#737aa2f7" // accent @ 45%
            selectedTextColor: root.foreground
            font.family: root.fontFamily
            font.pixelSize: 18
            echoMode: root.responseVisible ? TextInput.Normal : TextInput.Password
            passwordCharacter: "\u2022"
            color: root.errorFlash ? root.textError : root.foreground
            cursorVisible: activeFocus && !root.submitted && !root.errorFlash
            readOnly: root.submitted || root.errorFlash
            enabled: root.dialogVisible
            onAccepted: root.submitResponse()
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) { root.cancelRequest(); event.accepted = true }
            }
          }

          Text {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: root.errorFlash ? "Wrong" : (root.submitted ? "Checking..." : "Enter password")
            color: root.errorFlash ? root.textError : root.foreground
            opacity: root.errorFlash ? 1 : 0.36
            font.family: root.fontFamily
            font.pixelSize: 18
            elide: Text.ElideRight
            visible: passwordInput.text.length === 0
          }
        }
      }
    }

    // What is being authorized. Wraps (up to 4 lines) rather than eliding:
    // the command is the thing you're consenting to.
    Rectangle {
      id: labelPill
      readonly property int maxWidth: Math.min(640, panel.width - root.gapsOut * 2)
      width: Math.min(labelText.implicitWidth + 24, maxWidth)
      height: Math.max(28, labelText.paintedHeight + 12)
      anchors.horizontalCenter: card.horizontalCenter
      anchors.bottom: card.top
      anchors.bottomMargin: 10
      color: root.background

      Text {
        id: labelText
        anchors.centerIn: parent
        width: Math.min(implicitWidth, labelPill.maxWidth - 24)
        text: root.request.label
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: 12
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WrapAnywhere
        maximumLineCount: 4
        elide: Text.ElideRight
      }
    }

    // Who asked: shown only for requests tagged by the Kiro pkexec shim.
    Rectangle {
      visible: root.request.kiro !== ""
      width: Math.min(kiroText.implicitWidth + 24, labelPill.maxWidth)
      height: 28
      anchors.horizontalCenter: card.horizontalCenter
      anchors.bottom: labelPill.top
      anchors.bottomMargin: 6
      color: root.background
      border.color: root.accent
      border.width: 1

      Text {
        id: kiroText
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        text: "\udb81\udea9  Kiro  ·  " + root.request.kiro // nf-md-robot
        color: root.accent
        font.family: root.fontFamily
        font.pixelSize: 12
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideMiddle
      }
    }
  }
}
