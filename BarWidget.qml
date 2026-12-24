import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// CPU and memory of a Mac running the Mac Stats server. Left click: details. Right click: full stats page.
BarWidget {
  id: root
  moduleName: "tonydeagle.mac-stats"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Set with: omarchy bar set tonydeagle.mac-stats address http://<Tailscale address>:8787
  readonly property string address: Model.address(setting("address", ""))
  readonly property string macName: stats ? stats.name : "Mac"
  readonly property string glyph: "\u{F01C4}"

  property var stats: null
  property int failures: 0
  property bool popupOpen: false
  // One missed reply is a hiccup; two in a row means the Mac can't be reached.
  readonly property bool offline: failures >= 2
  readonly property bool problem: offline || (stats !== null && stats.problems.length > 0)
  // Asks the bar to keep underFullscreen up to date.
  readonly property bool acceptsUnderFullscreen: true
  // Older Omarchy versions don't have these properties, so the bar then always counts as visible.
  readonly property bool unseen: root.underFullscreen === true
    || (bar !== null && (bar.barHidden === true || bar.sessionLocked === true))

  function close() { popupOpen = false }
  function refresh() { if (address && !fetcher.running) fetcher.running = true }

  onAddressChanged: { stats = null; failures = 0; Qt.callLater(refresh) }
  onPopupOpenChanged: if (popupOpen) refresh()

  Timer {
    interval: root.popupOpen ? 4000 : 8000
    running: root.address !== "" && (root.popupOpen || !root.unseen)
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Process {
    id: fetcher
    command: ["curl", "-fsS", "--noproxy", "*", "--max-time", "6", "--max-filesize", "65536", root.address + "/api/now"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) return
        try {
          root.stats = Model.parse(raw)
          root.failures = 0
        } catch (e) {
          root.failures++
        }
      }
    }
    onExited: function(exitCode, exitStatus) { if (exitCode !== 0) root.failures++ }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    active: root.problem
    dimmed: root.address !== "" && root.stats === null && !root.offline
    text: root.vertical ? root.glyph
      : root.address === "" ? root.glyph + " set address"
      : (root.stats === null && !root.offline) ? root.glyph
      : root.offline ? root.glyph + " offline"
      : root.glyph + " " + root.stats.cpu + "%  " + root.stats.memGb + "G"
    tooltipText: root.address === "" ? "Mac Stats: the Mac's address is not set"
      : root.offline ? root.macName + " can't be reached"
      : root.stats === null ? "Mac Stats: connecting"
      : root.stats.problems.length > 0 ? root.macName + ": " + root.stats.problems.join(", ")
      : root.macName + ": CPU " + root.stats.cpu + "%, memory " + root.stats.memText
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton) root.popupOpen = !root.popupOpen
      else if (root.bar && root.address) root.bar.run("xdg-open " + root.address)
    }
  }

  component Label: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
  }

  component Line: Item {
    property string name: ""
    property string value: ""
    property bool bad: false
    width: parent ? parent.width : 0
    implicitHeight: valueLabel.implicitHeight
    Label { text: parent.name; opacity: 0.7; anchors.left: parent.left }
    Label {
      id: valueLabel
      text: (parent.bad ? "✕ " : "") + parent.value
      color: parent.bad ? Commons.Color.urgent : Commons.Color.popups.text
      anchors.right: parent.right
    }
  }

  component Meter: Rectangle {
    property real fraction: 0
    width: parent ? parent.width : 0
    height: Style.space(4)
    radius: height / 2
    color: Util.alpha(Commons.Color.popups.text, 0.15)
    Rectangle {
      width: parent.width * Math.max(0, Math.min(1, parent.fraction))
      height: parent.height
      radius: parent.radius
      color: Commons.Color.accent
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(300))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(7)

      Label { text: root.macName; font.pixelSize: Style.font.subtitle; font.bold: true }
      Label {
        visible: root.offline || root.stats === null
        width: parent.width
        wrapMode: Text.WordWrap
        text: root.address === "" ? "Set the address shown by the Mac installer:\nomarchy bar set tonydeagle.mac-stats address http://100.x.y.z:8787"
          : root.offline ? "Can't reach the Mac. Check that Tailscale is on here and that the Mac is awake." : "Connecting…"
      }

      Column {
        visible: root.stats !== null && !root.offline
        width: parent.width
        spacing: Style.space(7)

        Line { name: "CPU"; value: root.stats ? root.stats.cpu + "%" : "" }
        Meter { fraction: root.stats ? root.stats.cpu / 100 : 0 }
        Line { name: "Memory"; value: root.stats ? root.stats.memText : "" }
        Meter { fraction: root.stats ? root.stats.memFraction : 0 }
        Line { name: "Memory pressure"; value: root.stats ? root.stats.pressure : ""; bad: root.stats ? root.stats.tight : false }
        Line { name: "Network"; value: root.stats ? root.stats.network : "" }
        Line { name: "Uptime"; value: root.stats ? root.stats.uptime : "" }

        Label { visible: root.stats !== null && root.stats.services.length > 0; text: "Services"; font.bold: true; topPadding: Style.space(4) }
        Repeater {
          model: root.stats ? root.stats.services : []
          Line { required property var modelData; name: modelData.name; value: modelData.value; bad: modelData.bad }
        }
        Label { text: "Storage"; font.bold: true; topPadding: Style.space(4) }
        Repeater {
          model: root.stats ? root.stats.disks : []
          Line { required property var modelData; name: modelData.name; value: modelData.value; bad: modelData.bad }
        }
      }

      Label { text: "Right-click the bar item for graphs"; opacity: 0.6; font.pixelSize: Style.font.caption }
    }
  }
}
