import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import "Model.js" as Model

// samurai.omaconnect — native KDE Connect phone manager. The daemon is
// reached exclusively through subprocesses (busctl + kdeconnect-cli); no
// Quickshell D-Bus module exists in this build. Model.js owns all parsing
// and state reduction; this file only feeds it and renders.
Panel {
  id: root
  moduleName: "samurai.omaconnect"
  ipcTarget: "samurai.omaconnect"
  manageIpc: false

  // ------------------------------------------------------------ state

  // deviceId -> raw device record (id/name/paired/reachable/pairState/
  // charge/charging/error), kept by Model.reduceDeviceState.
  property var devices: ({})
  property var pendingActions: ({})
  property string selectedDeviceId: ""

  // -------------------------------------------------------- derived

  readonly property var groups: Model.groupState(devices)
  readonly property var pendingDevices: groups.pending || []
  readonly property var reachableDevices: groups.reachable || []
  readonly property var offlineDevices: groups.offline || []
  readonly property var discoveredDevices: groups.discovered || []
  readonly property var primaryDevice: reachableDevices.length > 0 ? reachableDevices[0] : null
  readonly property bool hasPending: pendingDevices.length > 0
  readonly property var selectedDevice: selectedDeviceId ? (devices[selectedDeviceId] || null) : null

  readonly property string icon: {
    if (hasPending) return "󰁈" // nf-md-cellphone_cog
    if (primaryDevice) {
      if (primaryDevice.charge >= 0) return primaryDevice.charging ? "󰋙" : "󰂃" // battery_charging / battery
      return "󰂛" // nf-md-cellphone
    }
    return "󰂛"
  }

  function barTooltip() {
    if (hasPending) return "Pairing request from " + pendingDevices[0].name
    if (primaryDevice) {
      var s = primaryDevice.name
      if (primaryDevice.charge >= 0)
        s += " · " + primaryDevice.charge + "%" + (primaryDevice.charging ? " (charging)" : "")
      return s
    }
    if (offlineDevices.length > 0) return "Phone offline"
    return "Phone · no devices"
  }

  // The bar sizes each widget slot from the widget root's implicit size.
  // Delegate that to the button so the slot matches the bar icon.
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // ---------------------------------------------------------- monitor

  property int monitorBackoff: 5000

  Process {
    id: monitorProc
    command: ["busctl", "--user", "monitor"]
    running: true
    stdout: SplitParser {
      splitMarker: "\n\n"
      onRead: root.handleMonitorChunk
    }
    onStarted: root.monitorBackoff = 5000
    onExited: function(code, status) {
      monitorRetryTimer.interval = root.monitorBackoff
      root.monitorBackoff = Math.min(60000, root.monitorBackoff * 2)
      monitorRetryTimer.start()
    }
  }

  Timer {
    id: monitorRetryTimer
    onTriggered: monitorProc.running = true
  }

  function handleMonitorChunk(chunk) {
    var event = Model.parseMonitorRecord(String(chunk || "").split("\n"))
    if (!event) return
    devices = Model.reduceDeviceState(devices, event)
    // Daemon-level signals carry no device id; they mean "the device set may
    // have changed", so nudge a poll instead of trying to decode them.
    if (!event.deviceId) daemonTrigger.restart()
  }

  Timer {
    id: daemonTrigger
    interval: 2000
    onTriggered: root.pollNow()
  }

  // ------------------------------------------------------------- poll

  Timer {
    id: pollTimer
    interval: 30000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.pollNow()
  }

  Process {
    id: pollProc
    command: ["kdeconnect-cli", "--list-devices"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyPoll(String(text || ""))
    }
  }

  function pollNow() {
    if (!pollProc.running) pollProc.running = true
  }

  function applyPoll(raw) {
    devices = Model.reduceDeviceState(devices, { kind: "poll", rows: Model.parseDeviceList(raw) })
    var g = Model.groupState(devices)
    if (g.reachable.length > 0) root.fetchBattery(g.reachable[0].id)
  }

  // ------------------------------------------------------------ battery

  property string batteryDeviceId: ""

  Process {
    id: batteryProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyBattery(String(text || ""))
    }
  }

  function fetchBattery(deviceId) {
    if (!deviceId) return
    batteryDeviceId = deviceId
    batteryProc.command = [
      "busctl", "--user", "get-property", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + deviceId + "/battery",
      "org.kde.kdeconnect.device.battery", "charge", "isCharging"
    ]
    if (!batteryProc.running) batteryProc.running = true
  }

  function applyBattery(raw) {
    var id = batteryDeviceId
    if (!id) return
    var parsed = Model.parseBatteryGet(raw, ["charge", "isCharging"])
    if (parsed.charge === undefined && parsed.isCharging === undefined) return
    devices = Model.reduceDeviceState(devices, {
      kind: "batteryRefreshed",
      deviceId: id,
      charge: parsed.charge === undefined ? 0 : parsed.charge,
      charging: parsed.isCharging === undefined ? false : parsed.isCharging
    })
  }

  // --------------------------------------------------------- inbox watch

  // Files the phone pushes land in ~/Phone; a desktop notification announces
  // each completed write. `--format "%f"` prints just the filename, so
  // paths with spaces cannot confuse the line parser.
  Process {
    id: watcherProc
    command: ["inotifywait", "-m", "-e", "close_write", "-e", "moved_to", "--format", "%f", root.inboxPath]
    running: true
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: root.handleInboxEvent
    }
    onExited: function(code, status) {
      watcherRetryTimer.start()
    }
  }

  Timer {
    id: watcherRetryTimer
    interval: 5000
    onTriggered: watcherProc.running = true
  }

  readonly property string inboxPath: "/home/samurai/Phone"

  function handleInboxEvent(filename) {
    var name = String(filename || "").trim()
    if (!name) return
    Quickshell.execDetached([
      "notify-send", "-a", "omaconnect", "File from phone",
      name + " saved to " + root.inboxPath
    ])
  }

  // ----------------------------------------------------------- actions

  function deviceIdFor(row) {
    return row && row.dev ? row.dev.id : ""
  }

  function setPendingAction(deviceId, action) {
    if (!deviceId) return
    pendingActions = Model.withPendingAction(pendingActions, deviceId, action)
    if (action) pendingTimeout.restart()
  }

  function runDetached(deviceId, command, pending) {
    if (!deviceId) return
    setPendingAction(deviceId, pending)
    Quickshell.execDetached(command)
  }

  function pairDevice(deviceId) {
    runDetached(deviceId, ["kdeconnect-cli", "-d", deviceId, "--pair"], "pairing")
  }

  function unpairDevice(deviceId) {
    runDetached(deviceId, ["kdeconnect-cli", "-d", deviceId, "--unpair"], "unpairing")
  }

  function ringDevice(deviceId) {
    runDetached(deviceId, ["kdeconnect-cli", "-d", deviceId, "--ring"], "ringing")
  }

  function pingDevice(deviceId) {
    runDetached(deviceId, ["kdeconnect-cli", "-d", deviceId, "--ping"], "pinging")
  }

  function pushClipboard(deviceId) {
    runDetached(deviceId, ["kdeconnect-cli", "-d", deviceId, "--send-clipboard"], "clipboard")
  }

  function acceptPairing(deviceId) {
    runDetached(deviceId, [
      "busctl", "--user", "call", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + deviceId,
      "org.kde.kdeconnect.device", "acceptPairing"
    ], "pairing")
  }

  function cancelPairing(deviceId) {
    runDetached(deviceId, [
      "busctl", "--user", "call", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + deviceId,
      "org.kde.kdeconnect.device", "cancelPairing"
    ], "pairing")
  }

  function sendSms(deviceId, number, message) {
    var n = String(number || "").trim()
    var m = String(message || "").trim()
    if (!deviceId || !n || !m) return
    runDetached(deviceId, [
      "kdeconnect-cli", "-d", deviceId, "--send-sms", m, "--destination", n
    ], "sms")
  }

  function shareFiles(deviceId) {
    if (!deviceId) return
    shareDeviceId = deviceId
    shareProc.running = true
  }

  property string shareDeviceId: ""

  Process {
    id: shareProc
    command: ["omarchy", "file", "select", "--title", "Send with KDE Connect", "--multiple"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyShare(String(text || ""))
    }
  }

  function applyShare(raw) {
    var id = shareDeviceId
    if (!id) return
    var lines = String(raw || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var path = lines[i].trim()
      if (!path) continue
      setPendingAction(id, "sharing")
      Quickshell.execDetached(["kdeconnect-cli", "-d", id, "--share", path])
    }
  }

  Timer {
    id: pendingTimeout
    interval: 20000
    onTriggered: root.pendingActions = ({})
  }

  function syncPendingActions() {
    var next = Model.cloneMap(pendingActions)
    var changed = false
    for (var id in next) {
      var action = next[id]
      if (action === "pairing" || action === "unpairing") {
        var dev = devices[id]
        if (!dev || dev.pairState === 0 || dev.pairState === 3) {
          delete next[id]
          changed = true
        }
      }
    }
    if (changed) pendingActions = next
  }

  onDevicesChanged: root.syncPendingActions()

  // ------------------------------------------------------------ cursor

  // List screen sections, top to bottom.
  function sectionVisible(section) {
    if (section === "pending") return pendingDevices.length > 0
    if (section === "reachable") return reachableDevices.length > 0
    if (section === "offline") return offlineDevices.length > 0
    if (section === "discovered") return discoveredDevices.length > 0
    return false
  }

  readonly property var visibleSections: {
    var sections = []
    if (sectionVisible("pending")) sections.push("pending")
    if (sectionVisible("reachable")) sections.push("reachable")
    if (sectionVisible("offline")) sections.push("offline")
    if (sectionVisible("discovered")) sections.push("discovered")
    return sections
  }

  function devicesForSection(section) {
    if (section === "pending") return pendingDevices
    if (section === "reachable") return reachableDevices
    if (section === "offline") return offlineDevices
    if (section === "discovered") return discoveredDevices
    return []
  }

  function sectionCount(section) {
    return devicesForSection(section).length
  }

  function deviceAt(section, index) {
    var list = devicesForSection(section)
    return index >= 0 && index < list.length ? list[index] : null
  }

  // The whole list flattened for the ListView, entries carrying the section
  // they came from so the delegate and cursor stay section-relative.
  readonly property var scrollRows: {
    var rows = []
    var sections = ["pending", "reachable", "offline", "discovered"]
    for (var s = 0; s < sections.length; s++) {
      var section = sections[s]
      if (!sectionVisible(section)) continue
      var list = devicesForSection(section)
      for (var i = 0; i < list.length; i++)
        rows.push({ dev: Model.deviceRow(list[i]), section: section, indexInSection: i })
    }
    return rows
  }

  function scrollSectionTitle(index) {
    var rows = scrollRows
    if (index < 0 || index >= rows.length) return ""
    if (index > 0 && rows[index - 1].section === rows[index].section) return ""
    return Model.sectionLabel(rows[index].section)
  }

  property bool cursorActive: false
  property string focusSection: "reachable"
  property int selectedIndex: 0
  property int detailIndex: 0
  property int smsIndex: 0
  property bool actionFocused: false

  function firstVisibleSection() {
    var sections = visibleSections
    return sections.length > 0 ? sections[0] : ""
  }

  function moveCursor(delta) {
    if (!cursorActive) { cursorActive = true; return }
    var sections = visibleSections
    if (sections.length === 0) { focusSection = ""; selectedIndex = 0; return }
    var sIdx = sections.indexOf(focusSection)
    if (sIdx < 0) { focusSection = sections[0]; selectedIndex = 0; return }

    var idx = selectedIndex
    var max = sectionCount(focusSection) - 1
    if (delta > 0) {
      if (idx < max) { selectedIndex = idx + 1; return }
      if (sIdx < sections.length - 1) { focusSection = sections[sIdx + 1]; selectedIndex = 0; return }
    } else {
      if (idx > 0) { selectedIndex = idx - 1; return }
      if (sIdx > 0) { focusSection = sections[sIdx - 1]; selectedIndex = sectionCount(focusSection) - 1; return }
    }
  }

  function clampCursor() {
    var sections = visibleSections
    if (focusSection === "" || !focusSection) {
      if (sections.length > 0) focusSection = sections[0]
      selectedIndex = 0
      return
    }
    if (sections.indexOf(focusSection) < 0) {
      focusSection = sections.length > 0 ? sections[0] : ""
      selectedIndex = 0
      return
    }
    var count = sectionCount(focusSection)
    if (count === 0) {
      var sIdx = sections.indexOf(focusSection)
      focusSection = sIdx > 0 ? sections[sIdx - 1] : (sections.length > 0 ? sections[0] : "")
      selectedIndex = 0
      return
    }
    if (selectedIndex > count - 1) selectedIndex = count - 1
    if (selectedIndex < 0) selectedIndex = 0
  }

  function focusDevice() {
    var dev = deviceAt(focusSection, selectedIndex)
    return dev ? dev : null
  }

  function openDetail(deviceId) {
    if (!deviceId) return
    selectedDeviceId = deviceId
    detailIndex = 0
    cursorActive = true
  }

  function backToList() {
    selectedDeviceId = ""
    smsOpen = false
    cursorActive = true
  }

  // ------------------------------------------------------- detail model

  property bool smsOpen: false
  property string smsNumber: ""
  property string smsMessage: ""

  readonly property var detailActions: {
    var actions = []
    if (selectedDevice) {
      actions.push({ id: "ring", label: "Ring", icon: "󰨩", tooltip: "Ring the phone" })
      actions.push({ id: "ping", label: "Ping", icon: "󰈹", tooltip: "Send a ping" })
      actions.push({ id: "share", label: "Share", icon: "󰈌", tooltip: "Send files" })
      actions.push({ id: "clipboard", label: "Clipboard", icon: "󰊫", tooltip: "Push clipboard to phone" })
      actions.push({ id: "sms", label: "SMS", icon: "󰣈", tooltip: "Send a text message" })
      actions.push({ id: "unpair", label: "Unpair", icon: "󰬪", tooltip: "Stop trusting this device" })
    }
    return actions
  }

  function runDetailAction(actionId) {
    if (!selectedDeviceId) return
    if (actionId === "ring") ringDevice(selectedDeviceId)
    else if (actionId === "ping") pingDevice(selectedDeviceId)
    else if (actionId === "share") shareFiles(selectedDeviceId)
    else if (actionId === "clipboard") pushClipboard(selectedDeviceId)
    else if (actionId === "sms") { smsOpen = true; smsIndex = 0 }
    else if (actionId === "unpair") { unpairDevice(selectedDeviceId); backToList() }
  }

  // ------------------------------------------------------ keyboard glue

  function activateCursor() {
    if (selectedDeviceId !== "") {
      if (smsOpen) {
        if (smsIndex === 2) { sendSms(selectedDeviceId, smsNumber, smsMessage); smsOpen = false }
        return
      }
      var action = detailActions[detailIndex]
      if (action) runDetailAction(action.id)
      return
    }
    if (focusSection === "pending") {
      var dev = focusDevice()
      if (dev) openDetail(dev.id)
      return
    }
    var d = focusDevice()
    if (d) openDetail(d.id)
  }

  function moveDetailCursor(delta) {
    if (smsOpen) {
      var max = 2
      smsIndex = Math.max(0, Math.min(max, smsIndex + delta))
      return
    }
    detailIndex = Math.max(0, Math.min(detailActions.length - 1, detailIndex + delta))
  }

  // ------------------------------------------------------------ panels

  readonly property color hoverFill: bar
    ? Style.hoverFillFor(bar.foreground, Color.accent)
    : "transparent"
  readonly property color selectedFill: bar
    ? Style.selectedFillFor(bar.foreground, Color.accent)
    : "transparent"

  readonly property int scrollRowIndex: {
    for (var i = 0; i < scrollRows.length; i++)
      if (scrollRows[i].section === focusSection && scrollRows[i].indexInSection === selectedIndex) return i
    return -1
  }

  onOpenedChanged: {
    if (opened) {
      selectedDeviceId = ""
      smsOpen = false
      cursorActive = false
      clampCursor()
    }
  }

  onVisibleSectionsChanged: clampCursor()
  onSelectedDeviceChanged: if (!selectedDevice) backToList()

  IpcHandler {
    target: "samurai.omaconnect"
    function open() { root.open() }
    function close() { root.close() }
    function show() { root.open() }
    function hide() { root.close() }
    function toggle() { root.toggle() }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.icon
    opacity: root.hasPending || root.primaryDevice ? 1.0 : 0.6
    tooltipText: root.barTooltip()
    onPressed: function(b) {
      if (b === Qt.RightButton) root.openDetail(root.primaryDevice ? root.primaryDevice.id : "")
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        if (dy !== 0) {
          if (root.selectedDeviceId !== "") root.moveDetailCursor(dy)
          else root.moveCursor(dy)
        }
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: {
        if (root.smsOpen) root.smsOpen = false
        else if (root.selectedDeviceId !== "") root.backToList()
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: if (root.cursorActive && root.selectedDeviceId !== "") {
        root.unpairDevice(root.selectedDeviceId)
        root.backToList()
      }

      Column {
        id: column
        anchors.fill: parent
        spacing: Style.space(14)

        // ------------------------------ hero
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

          Text {
            id: heroIcon
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: root.primaryDevice && root.primaryDevice.charge >= 0 ? (root.primaryDevice.charging ? "󰋙" : "󰂃") : "󰂛"
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
            opacity: root.primaryDevice ? 1.0 : 0.5
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: root.primaryDevice ? root.primaryDevice.name : "Phone"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              id: heroStatus
              text: root.heroStatusText()
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }
        }

        // ------------------------------ detail screen
        Item {
          visible: root.selectedDevice !== null
          width: parent.width
          implicitHeight: detailColumn.implicitHeight

          Column {
            id: detailColumn
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator {
              foreground: root.bar.foreground
            }

            Item {
              width: parent.width
              implicitHeight: Math.max(detailBattery.implicitHeight, detailActionsRow.implicitHeight)

              Text {
                id: detailBattery
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: root.selectedDevice && root.selectedDevice.charge >= 0
                  ? (root.selectedDevice.charging ? "󰋙" : "󰂃")
                  : "󰂛"
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.heading
              }

              Text {
                anchors.left: detailBattery.right
                anchors.leftMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                text: root.selectedDevice && root.selectedDevice.charge >= 0
                  ? root.selectedDevice.charge + "%" + (root.selectedDevice.charging ? " · charging" : "")
                  : (root.selectedDevice && root.selectedDevice.reachable ? "Reachable" : "Offline")
                color: Qt.darker(root.bar.foreground, 1.3)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            Row {
              id: detailActionsRow
              width: parent.width
              spacing: Style.space(8)
              layoutDirection: Qt.RightToLeft

              Repeater {
                model: root.detailActions
                PanelActionButton {
                  required property var modelData
                  required property int index
                  iconText: modelData.icon
                  tooltipText: modelData.label
                  foreground: root.bar.foreground
                  hoverColor: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  hasCursor: root.cursorActive && root.detailIndex === index && !root.smsOpen
                  onHovered: function(isHovered) {
                    if (isHovered) { root.cursorActive = true; root.detailIndex = index }
                  }
                  onClicked: root.runDetailAction(modelData.id)
                }
              }
            }

            // ------------------------------ sms composer
            Item {
              visible: root.smsOpen
              width: parent.width
              implicitHeight: smsColumn.implicitHeight

              Column {
                id: smsColumn
                width: parent.width
                spacing: Style.space(8)

                TextField {
                  id: smsNumberField
                  width: parent.width
                  placeholderText: "Phone number"
                  text: root.smsNumber
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.body
                  color: root.bar.foreground
                  placeholderTextColor: Qt.darker(root.bar.foreground, 1.5)
                  background: Rectangle {
                    radius: Style.cornerRadius
                    color: root.selectedFill
                    border.color: root.cursorActive && root.smsOpen && root.smsIndex === 0
                      ? root.bar.foreground : "transparent"
                    border.width: 1
                  }
                  onTextChanged: root.smsNumber = text
                }

                TextField {
                  id: smsMessageField
                  width: parent.width
                  placeholderText: "Message"
                  text: root.smsMessage
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.body
                  color: root.bar.foreground
                  placeholderTextColor: Qt.darker(root.bar.foreground, 1.5)
                  background: Rectangle {
                    radius: Style.cornerRadius
                    color: root.selectedFill
                    border.color: root.cursorActive && root.smsOpen && root.smsIndex === 1
                      ? root.bar.foreground : "transparent"
                    border.width: 1
                  }
                  onTextChanged: root.smsMessage = text
                  onAccepted: if (root.smsNumber.length > 0) root.activateCursor()
                }

                PanelActionButton {
                  iconText: "󰫑"
                  tooltipText: "Send SMS"
                  foreground: root.bar.foreground
                  hoverColor: root.bar.foreground
                  fontFamily: root.bar.fontFamily
                  hasCursor: root.cursorActive && root.smsOpen && root.smsIndex === 2
                  onHovered: function(isHovered) {
                    if (isHovered) { root.cursorActive = true; root.smsIndex = 2 }
                  }
                  onClicked: root.activateCursor()
                }
              }
            }
          }
        }

        // ------------------------------ device list
        Item {
          visible: root.selectedDevice === null
          width: parent.width
          implicitHeight: listColumn.implicitHeight

          Column {
            id: listColumn
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator {
              foreground: root.bar.foreground
            }

            ListView {
              id: deviceListView
              width: parent.width
              height: Math.min(contentHeight, Style.space(400))
              spacing: Style.space(10)
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              interactive: contentHeight > height

              ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

              model: root.scrollRows
              currentIndex: root.scrollRowIndex
              onCurrentIndexChanged: if (currentIndex >= 0) Qt.callLater(keepCurrentVisible)
              function keepCurrentVisible() {
                if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
              }

              delegate: Item {
                required property var modelData
                required property int index
                readonly property string sectionTitle: root.scrollSectionTitle(index)

                width: ListView.view.width
                height: delegateColumn.implicitHeight

                Column {
                  id: delegateColumn
                  width: parent.width
                  spacing: Style.space(10)

                  PanelSeparator {
                    visible: index > 0 && sectionTitle !== ""
                    height: visible ? implicitHeight : 0
                    foreground: root.bar.foreground
                  }

                  PanelSectionHeader {
                    visible: sectionTitle !== ""
                    height: visible ? implicitHeight : 0
                    text: sectionTitle
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                  }

                  DeviceRow {
                    width: parent.width
                    dev: modelData.dev
                    rowIndex: modelData.indexInSection
                    sectionName: modelData.section
                  }
                }
              }
            }

            Text {
              visible: root.scrollRows.length === 0
              text: "No devices — pair a phone with KDE Connect on the phone app"
              color: Qt.darker(root.bar.foreground, 1.5)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
              width: parent.width
            }
          }
        }
      }
    }
  }

  function heroStatusText() {
    if (hasPending) return "PAIRING REQUEST"
    if (primaryDevice) {
      if (primaryDevice.charge >= 0) return primaryDevice.charging ? "CHARGING · " + primaryDevice.charge + "%" : primaryDevice.charge + "%"
      return "REACHABLE"
    }
    if (offlineDevices.length > 0) return "OFFLINE"
    return "NO DEVICES"
  }

  // ------------------------------------------------------------------ row

  component DeviceRow: CursorSurface {
    id: row
    required property var dev
    required property int rowIndex
    required property string sectionName

    readonly property string action: root.pendingActionFor(dev ? dev.id : "")
    readonly property string statusText: {
      if (!dev) return ""
      if (dev.pending) return "Pairing…"
      if (sectionName === "reachable") {
        if (dev.charge >= 0) return dev.charging ? "Charging · " + dev.charge + "%" : dev.charge + "%"
        return "Reachable"
      }
      if (sectionName === "offline") return "Offline"
      if (sectionName === "discovered") return "Tap to pair"
      return ""
    }
    readonly property bool showPairButton: sectionName === "pending" || sectionName === "discovered"
    readonly property bool rowSelected: root.cursorActive && root.focusSection === sectionName && root.selectedIndex === rowIndex
    readonly property bool showActionButton: showPairButton && (rowMouse.containsMouse || rowSelected)

    hasCursor: rowSelected
    foreground: root.bar.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill

    implicitHeight: rowContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      cursorShape: row.dev ? Qt.PointingHandCursor : Qt.ArrowCursor

      onContainsMouseChanged: if (containsMouse) {
        root.cursorActive = true
        root.focusSection = row.sectionName
        root.selectedIndex = row.rowIndex
      }

      onClicked: function(mouse) {
        if (!row.dev || !row.dev.id) return
        if (mouse.button === Qt.RightButton) {
          if (row.sectionName === "pending") root.cancelPairing(row.dev.id)
          else if (row.sectionName === "discovered") root.pairDevice(row.dev.id)
          return
        }
        root.openDetail(row.dev.id)
      }
    }

    PanelToolTip {
      visible: rowMouse.containsMouse && row.showPairButton
      text: row.sectionName === "pending" ? "Accept or reject pairing" : "Pair device"
      fontFamily: root.bar.fontFamily
    }

    Item {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      implicitHeight: Math.max(deviceIcon.implicitHeight, info.implicitHeight, pairBtn.implicitHeight)

      Text {
        id: deviceIcon
        text: {
          if (row.dev && row.dev.pending) return "󰁈"
          if (row.sectionName === "reachable") return "󰂛"
          if (row.sectionName === "offline") return "󰂛"
          return "󰂛"
        }
        color: row.sectionName === "offline" ? Qt.darker(root.bar.foreground, 1.5) : root.bar.foreground
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.heading
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        opacity: row.sectionName === "offline" ? 0.6 : 1.0
      }

      Column {
        id: info
        spacing: Style.space(1)
        anchors.left: deviceIcon.right
        anchors.leftMargin: Style.space(10)
        anchors.right: row.showActionButton ? pairBtn.left : parent.right
        anchors.rightMargin: row.showActionButton ? Style.space(8) : 0
        anchors.verticalCenter: parent.verticalCenter

        Text {
          text: row.dev ? row.dev.name : "Device"
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
          width: parent.width
        }
        Text {
          visible: row.statusText !== ""
          text: row.statusText
          color: Qt.darker(root.bar.foreground, 1.3)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          width: parent.width
        }
      }

      Row {
        id: pairBtn
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(4)
        visible: row.showActionButton

        PanelActionButton {
          visible: row.sectionName === "pending" && row.dev && row.dev.pairState === 2
          iconText: "󰌩"
          tooltipText: "Accept"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.acceptPairing(id) }
        }

        PanelActionButton {
          visible: row.sectionName === "pending" && row.dev && row.dev.pairState === 2
          iconText: "󰜫"
          tooltipText: "Reject"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.cancelPairing(id) }
        }

        PanelActionButton {
          visible: row.sectionName === "pending" && row.dev && row.dev.pairState === 1
          iconText: "󰬪"
          tooltipText: "Cancel request"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.cancelPairing(id) }
        }

        PanelActionButton {
          visible: row.sectionName === "discovered"
          iconText: "󰊔"
          tooltipText: "Pair"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.pairDevice(id) }
        }
      }
    }
  }

  function pendingActionFor(deviceId) {
    return Model.pendingAction(pendingActions, deviceId)
  }
}
