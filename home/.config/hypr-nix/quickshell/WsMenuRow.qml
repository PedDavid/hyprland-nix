// Workspace context-menu row (see the workspace menu in shell.qml).
// One menu row: icon, label, right-side hint (or ▸ for a submenu),
// optional divider above. Shared by the main menu and the submenu.
import QtQuick

Column {
  id: wsRow
  required property var modelData
  property bool subOpen: false // keeps a submenu row lit while its submenu shows
  signal hovered()
  signal activated()
  signal contextRequested() // right-click
  readonly property bool hot: wsRowMouse.containsMouse || (modelData.sub === true && subOpen)
  spacing: 6

  Rectangle { visible: wsRow.modelData.sep === true; width: parent.width; height: 1; color: "#292e42" }

  Rectangle {
    width: parent.width
    implicitHeight: 32
    radius: 6
    color: wsRow.hot ? "#24283b" : "transparent"

    MouseArea {
      id: wsRowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      onContainsMouseChanged: if (containsMouse) wsRow.hovered()
      onClicked: mouse => {
        if (mouse.button === Qt.RightButton) wsRow.contextRequested();
        else wsRow.activated();
      }
    }

    Text {
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.leftMargin: 8
      text: wsRow.modelData.icon
      font.family: "Symbols Nerd Font"
      font.pixelSize: 15
      color: wsRow.modelData.color
    }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.leftMargin: 32
      anchors.right: wsRowHint.left
      anchors.rightMargin: 6
      text: wsRow.modelData.label
      color: "#c0caf5"
      font.pixelSize: 13
      elide: Text.ElideRight
    }
    Text {
      id: wsRowHint
      anchors.verticalCenter: parent.verticalCenter
      anchors.right: parent.right
      anchors.rightMargin: 8
      text: wsRow.modelData.sub === true ? "\u{f0142}" : (wsRow.modelData.hint || "") // md-chevron-right
      font.family: wsRow.modelData.sub === true ? "Symbols Nerd Font" : Qt.application.font.family
      color: "#787c99"
      font.pixelSize: wsRow.modelData.sub === true ? 15 : 11
    }
  }
}
