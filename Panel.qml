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

  readonly property string icon: "" // nf-fa-connectdevelop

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
    if (event.kind === "mprisChanged") {
      root.fetchMpris(event.deviceId)
      return
    }
    if (event.kind === "notificationPosted" || event.kind === "notificationUpdated") {
      root.fetchNotification(event.deviceId, event.notificationId)
      return
    }
    if (event.kind === "notificationRemoved") {
      notifications = Model.withoutNotification(notifications, event.deviceId, event.notificationId)
      return
    }
    if (event.kind === "allNotificationsRemoved") {
      notifications = Model.clearNotifications(notifications, event.deviceId)
      return
    }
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

  // ----------------------------------------------------------- now playing

  // Now Playing state lives apart from the device rows: the 30s poll would
  // otherwise wipe it. The mprisremote plugin re-broadcasts every change as a
  // no-arg propertiesChanged signal, which the monitor turns into a
  // fetchMpris call; the daemon's get-property is the single source of truth.
  property var mpris: ({})
  property string mprisDeviceId: ""

  readonly property var selectedMpris: selectedDeviceId ? (mpris[selectedDeviceId] || {}) : ({})
  readonly property string mprisTitle: String(selectedMpris.title || "")
  readonly property string mprisArtist: String(selectedMpris.artist || "")
  readonly property string mprisArtUrl: String(selectedMpris.artUrl || "")
  readonly property bool mprisIsPlaying: !!selectedMpris.isPlaying
  readonly property bool mprisActive: mprisTitle !== ""

  Process {
    id: mprisProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyMpris(String(text || ""))
    }
  }

  function fetchMpris(deviceId) {
    if (!deviceId) return
    mprisDeviceId = deviceId
    mprisProc.command = [
      "busctl", "--user", "get-property", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + deviceId + "/mprisremote",
      "org.kde.kdeconnect.device.mprisremote",
      "title", "artist", "isPlaying", "localAlbumArtUrl"
    ]
    if (!mprisProc.running) mprisProc.running = true
  }

  function applyMpris(raw) {
    var id = mprisDeviceId
    if (!id) return
    var parsed = Model.parseGetProperties(raw, ["title", "artist", "isPlaying", "artUrl"])
    if (parsed.title === undefined && parsed.artist === undefined && parsed.isPlaying === undefined) return
    mpris = Model.withMpris(mpris, id, parsed)
  }

  // One-shot media control; the phone answers with a state update that the
  // monitor picks up and turns back into a fetchMpris.
  function mprisControl(action) {
    var id = selectedDeviceId
    if (!id) return
    Quickshell.execDetached([
      "busctl", "--user", "call", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + id + "/mprisremote",
      "org.kde.kdeconnect.device.mprisremote", "sendAction", "s", action
    ])
  }

  // -------------------------------------------------------- notifications

  // Active phone notifications, deviceId -> array of notification rows. Kept
  // apart from the device rows so the 30s poll cannot wipe them (same
  // isolation as mpris). Fed by activeNotifications() on detail open plus the
  // monitor's posted/removed signals; the render-side sort keeps them newest
  // first by kdeconnect's incrementing notification ids.
  property var notifications: ({})

  readonly property var selectedNotifications: selectedDeviceId
    ? Model.sortNotifications(notifications[selectedDeviceId]) : []

  property bool notificationsFocused: false
  property int notificationIndex: 0

  Process {
    id: notifListProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyActiveNotifications(String(text || ""))
    }
  }

  property string notifListDeviceId: ""

  function fetchActiveNotifications(deviceId) {
    if (!deviceId) return
    notifListDeviceId = deviceId
    notifListProc.command = [
      "busctl", "--user", "call", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + deviceId + "/notifications",
      "org.kde.kdeconnect.device.notifications", "activeNotifications"
    ]
    if (!notifListProc.running) notifListProc.running = true
  }

  function applyActiveNotifications(raw) {
    var deviceId = notifListDeviceId
    if (!deviceId) return
    var ids = Model.parseNotificationIds(raw)
    notifications = Model.clearNotifications(notifications, deviceId)
    for (var i = 0; i < ids.length; i++)
      root.fetchNotification(deviceId, ids[i])
  }

  // One Process is reused for every per-notification property fetch; posted
  // notifications can burst (group chats), so jobs are serialised through a
  // queue instead of racing each other on the shared process.
  Process {
    id: notifPropProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: function(text) {
        root.applyNotificationProps(String(text || ""))
        root.notifBusy = false
        root.notifPump()
      }
    }
    onExited: function(code, status) {
      root.notifBusy = false
      root.notifPump()
    }
  }

  property var notifQueue: []
  property bool notifBusy: false
  property string notifDeviceId: ""
  property string notifId: ""

  function fetchNotification(deviceId, id) {
    if (!deviceId || !id) return
    notifQueue = notifQueue.concat([{ deviceId: deviceId, id: id }])
    root.notifPump()
  }

  function notifPump() {
    if (notifBusy || notifQueue.length === 0) return
    var job = notifQueue[0]
    notifQueue = notifQueue.slice(1)
    notifBusy = true
    notifDeviceId = job.deviceId
    notifId = job.id
    notifPropProc.command = [
      "busctl", "--user", "get-property", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + job.deviceId + "/notifications/" + job.id,
      "org.kde.kdeconnect.device.notifications.notification",
      "appName", "title", "text", "iconPath", "hasIcon", "dismissable"
    ]
    if (!notifPropProc.running) notifPropProc.running = true
  }

  function applyNotificationProps(raw) {
    var deviceId = notifDeviceId
    var id = notifId
    if (!deviceId || !id) return
    var parsed = Model.parseGetProperties(raw,
      ["appName", "title", "text", "iconPath", "hasIcon", "dismissable"])
    if (parsed.appName === undefined && parsed.title === undefined && parsed.text === undefined) return
    notifications = Model.withNotification(notifications, deviceId, id, parsed)
  }

  // Dismissing reaches the phone's notification object; the phone answers
  // with notificationRemoved, which the monitor turns into a list drop.
  function dismissNotification(deviceId, id) {
    if (!deviceId || !id) return
    Quickshell.execDetached([
      "busctl", "--user", "call", "org.kde.kdeconnect",
      "/modules/kdeconnect/devices/" + deviceId + "/notifications/" + id,
      "org.kde.kdeconnect.device.notifications.notification", "dismiss"
    ])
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
    notificationsFocused = false
    notificationIndex = 0
    root.fetchMpris(deviceId)
    root.fetchActiveNotifications(deviceId)
  }

  function backToList() {
    selectedDeviceId = ""
    cursorActive = true
    notificationsFocused = false
    notificationIndex = 0
  }

  // ------------------------------------------------------- detail model

  readonly property var detailActions: {
    var actions = []
    if (selectedDevice) {
      actions.push({ id: "clipboard", label: "Clipboard", icon: "" })
      actions.push({ id: "share", label: "Share", icon: "" })
      actions.push({ id: "ping", label: "Ping", icon: "󰂞" })
      actions.push({ id: "find", label: "Find device", icon: "" })
    }
    return actions
  }

  function batteryDetailText() {
    if (!selectedDevice) return ""
    if (selectedDevice.charge >= 0)
      return selectedDevice.charge + "%" + (selectedDevice.charging ? " · Charging" : " · Discharging")
    return selectedDevice.reachable ? "Reachable" : "Offline"
  }

  function runDetailAction(actionId) {
    if (!selectedDeviceId) return
    if (actionId === "clipboard") pushClipboard(selectedDeviceId)
    else if (actionId === "share") shareFiles(selectedDeviceId)
    else if (actionId === "ping") pingDevice(selectedDeviceId)
    else if (actionId === "find") ringDevice(selectedDeviceId)
  }

  // ------------------------------------------------------ keyboard glue

  function activateCursor() {
    if (selectedDeviceId !== "") {
      if (notificationsFocused) {
        var notif = selectedNotifications[notificationIndex]
        if (notif) root.dismissNotification(selectedDeviceId, notif.id)
        return
      }
      var action = detailActions[detailIndex]
      if (action) runDetailAction(action.id)
      return
    }
    var dev = focusDevice()
    if (dev) openDetail(dev.id)
  }

  function moveDetailCursor(dx, dy) {
    if (dx !== 0 && dy !== 0) return
    if (selectedNotifications.length === 0) notificationsFocused = false

    if (notificationsFocused) {
      if (dy > 0) {
        if (notificationIndex < selectedNotifications.length - 1) notificationIndex++
      } else if (dy < 0) {
        if (notificationIndex === 0) {
          notificationsFocused = false
          detailIndex = detailActions.length - 1
        } else notificationIndex--
      }
      return
    }

    var stride = 2
    if (dx !== 0) {
      var col = detailIndex % stride
      if ((dx > 0 && col === stride - 1) || (dx < 0 && col === 0)) return
      detailIndex = Math.max(0, Math.min(detailActions.length - 1, detailIndex + dx))
    } else if (dy !== 0) {
      var lastRow = Math.floor((detailActions.length - 1) / stride)
      var currentRow = Math.floor(detailIndex / stride)
      if (dy > 0 && currentRow === lastRow && selectedNotifications.length > 0) {
        notificationsFocused = true
        notificationIndex = 0
        return
      }
      detailIndex = Math.max(0, Math.min(detailActions.length - 1, detailIndex + dy * stride))
    }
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
      cursorActive = false
      clampCursor()
    }
  }

  onVisibleSectionsChanged: clampCursor()
  onSelectedDeviceChanged: if (!selectedDevice) backToList()
  onSelectedNotificationsChanged: {
    if (selectedNotifications.length === 0) {
      notificationsFocused = false
      notificationIndex = 0
    } else if (notificationIndex > selectedNotifications.length - 1) {
      notificationIndex = selectedNotifications.length - 1
    }
  }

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
        if (root.selectedDeviceId !== "") root.moveDetailCursor(dx, dy)
        else if (dy !== 0) root.moveCursor(dy)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: {
        if (root.selectedDeviceId !== "") root.backToList()
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: if (root.cursorActive && root.selectedDeviceId !== "") {
        if (root.notificationsFocused) {
          var notif = root.selectedNotifications[root.notificationIndex]
          if (notif) root.dismissNotification(root.selectedDeviceId, notif.id)
          return
        }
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
            text: "" // nf-fa-connectdevelop
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: "Omaconnect"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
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

            Text {
              id: detailName
              text: root.selectedDevice ? root.selectedDevice.name : "Device"
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Item {
              width: parent.width
              implicitHeight: Math.max(batteryIcon.implicitHeight, batteryInfo.implicitHeight)

              Text {
                id: batteryIcon
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: root.selectedDevice && root.selectedDevice.charging ? "󰂄" : "󰁹" // nf-md-battery_charging / nf-md-battery
                color: root.bar.foreground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.heading
              }

              Text {
                id: batteryInfo
                anchors.left: batteryIcon.right
                anchors.leftMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                text: root.batteryDetailText()
                color: Qt.darker(root.bar.foreground, 1.3)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                elide: Text.ElideRight
                width: parent.width - batteryIcon.width - Style.space(10)
              }
            }

            Grid {
              id: detailActionGrid
              width: parent.width
              columns: 2
              columnSpacing: Style.space(6)
              rowSpacing: Style.space(6)

              Repeater {
                model: root.detailActions
                DetailAction {
                  required property var modelData
                  required property int index
                  width: (detailActionGrid.width - detailActionGrid.columnSpacing * (detailActionGrid.columns - 1))
                    / detailActionGrid.columns
                  iconText: modelData.icon
                  labelText: modelData.label
                  rowIndex: index
                  onActivate: root.runDetailAction(modelData.id)
                }
              }
            }

            PanelSeparator {
              foreground: root.bar.foreground
            }

            PanelSectionHeader {
              text: "Now Playing"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
            }

            Text {
              visible: !root.mprisActive
              text: "Nothing is playing on this device"
              color: Qt.darker(root.bar.foreground, 1.3)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
              width: parent.width
            }

            Item {
              visible: root.mprisActive
              width: parent.width
              implicitHeight: Math.max(artBox.implicitHeight, npInfo.implicitHeight)

              Rectangle {
                id: artBox
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(44)
                height: Style.space(44)
                radius: Style.cornerRadius
                clip: true
                color: Style.hoverFillFor(root.bar.foreground, Color.accent)

                Image {
                  anchors.fill: parent
                  fillMode: Image.PreserveAspectCrop
                  smooth: true
                  source: root.mprisArtUrl
                  visible: root.mprisArtUrl !== ""
                }

                Text {
                  anchors.centerIn: parent
                  visible: root.mprisArtUrl === ""
                  text: "󰝰" // nf-md-music
                  color: Qt.darker(root.bar.foreground, 1.3)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.heading
                }
              }

              Column {
                id: npInfo
                anchors.left: artBox.right
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                spacing: Style.space(2)

                Text {
                  text: root.mprisTitle
                  color: root.bar.foreground
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: true
                  elide: Text.ElideRight
                  width: parent.width
                }

                Text {
                  visible: root.mprisArtist !== ""
                  text: root.mprisArtist
                  color: Qt.darker(root.bar.foreground, 1.3)
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                  width: parent.width
                }
              }
            }

            Row {
              visible: root.mprisActive
              anchors.horizontalCenter: parent.horizontalCenter
              spacing: Style.space(12)

              PanelActionButton {
                iconText: "󰒮" // nf-md-skip_previous
                bordered: true
                foreground: root.bar.foreground
                hoverColor: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.iconLarge
                onClicked: root.mprisControl("Previous")
              }

              PanelActionButton {
                iconText: root.mprisIsPlaying ? "" : "" // nf-fa-pause / nf-fa-play
                bordered: true
                foreground: root.bar.foreground
                hoverColor: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.iconLarge
                onClicked: root.mprisControl("PlayPause")
              }

              PanelActionButton {
                iconText: "󰒭" // nf-md-skip_next
                bordered: true
                foreground: root.bar.foreground
                hoverColor: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.iconLarge
                onClicked: root.mprisControl("Next")
              }
            }

            PanelSeparator {
              foreground: root.bar.foreground
            }

            PanelSectionHeader {
              text: "Notifications"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
            }

            Text {
              visible: root.selectedNotifications.length === 0
              text: "No notifications"
              color: Qt.darker(root.bar.foreground, 1.3)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
              width: parent.width
            }

            ListView {
              id: notifListView
              visible: root.selectedNotifications.length > 0
              width: parent.width
              height: Math.min(contentHeight, Style.space(400))
              spacing: Style.space(6)
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              interactive: contentHeight > height

              ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

              model: root.selectedNotifications
              currentIndex: root.notificationsFocused ? root.notificationIndex : -1
              onCurrentIndexChanged: if (currentIndex >= 0) Qt.callLater(keepNotifVisible)
              function keepNotifVisible() {
                if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
              }

              delegate: NotificationRow {
                required property var modelData
                required property int index
                width: ListView.view.width
                rowIndex: index
                notification: modelData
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
    bordered: true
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
        text: (row.dev && row.dev.pending) ? "󰥑" : "󰄜" // nf-md-cellphone_cog / nf-md-cellphone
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
          iconText: "󰄬" // nf-md-check
          tooltipText: "Accept"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.acceptPairing(id) }
        }

        PanelActionButton {
          visible: row.sectionName === "pending" && row.dev && row.dev.pairState === 2
          iconText: "󰅖" // nf-md-close
          tooltipText: "Reject"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.cancelPairing(id) }
        }

        PanelActionButton {
          visible: row.sectionName === "pending" && row.dev && row.dev.pairState === 1
          iconText: "󰆴" // nf-md-delete
          tooltipText: "Cancel request"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.cancelPairing(id) }
        }

        PanelActionButton {
          visible: row.sectionName === "discovered"
          iconText: "󰐕" // nf-md-plus
          tooltipText: "Pair"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: { var id = row.dev.id; root.pairDevice(id) }
        }
      }
    }
  }

  // ------------------------------------------------------------------ device row

  // One action in the device detail screen's action row — icon plus label in
  // a bordered box, sharing the row's width so it stays on a single line at
  // any panel width. No tooltip; the label is always visible.
  component DetailAction: CursorSurface {
    id: act
    required property string iconText
    required property string labelText
    required property int rowIndex

    readonly property bool rowSelected: root.cursorActive && root.selectedDeviceId !== "" && root.detailIndex === rowIndex

    signal activate()

    hasCursor: rowSelected
    bordered: true
    foreground: root.bar.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill

    implicitHeight: actContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      id: actMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor

      onContainsMouseChanged: if (containsMouse) {
        root.cursorActive = true
        root.notificationsFocused = false
        root.detailIndex = act.rowIndex
      }

      onClicked: act.activate()
    }

    Item {
      id: actContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      implicitHeight: Math.max(actIcon.implicitHeight, actLabel.implicitHeight)

      Text {
        id: actIcon
        text: act.iconText
        color: root.bar.foreground
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.heading
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        id: actLabel
        text: act.labelText
        color: root.bar.foreground
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
        anchors.left: actIcon.right
        anchors.leftMargin: Style.space(6)
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }

  // ------------------------------------------------------------ notification row

  // One phone notification: app icon + app name up top, then sender — message
  // underneath, with a dismiss button that appears on hover/selection. The
  // cross calls dismiss() on the phone's notification object; the phone's
  // removal signal drops the row from the list.
  component NotificationRow: CursorSurface {
    id: notif
    required property var notification
    required property int rowIndex

    readonly property bool rowSelected: root.cursorActive && root.selectedDeviceId !== ""
      && root.notificationsFocused && root.notificationIndex === rowIndex

    hasCursor: rowSelected
    bordered: true
    foreground: root.bar.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill

    implicitHeight: rowContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      id: notifMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor

      onContainsMouseChanged: if (containsMouse) {
        root.cursorActive = true
        root.notificationsFocused = true
        root.notificationIndex = notif.rowIndex
      }
    }

    Item {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      implicitHeight: Math.max(notifIcon.implicitHeight, info.implicitHeight, dismissBtn.implicitHeight)

      Rectangle {
        id: notifIcon
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(32)
        height: Style.space(32)
        radius: Style.space(8)
        clip: true
        color: Style.hoverFillFor(root.bar.foreground, Color.accent)

        Image {
          id: notifImage
          anchors.fill: parent
          fillMode: Image.PreserveAspectFit
          smooth: true
          source: notif.notification && notif.notification.hasIcon ? notif.notification.iconPath : ""
          visible: source !== ""
        }

        Text {
          anchors.centerIn: parent
          visible: !notifImage.visible
          text: "󰂚" // nf-md-bell
          color: Qt.darker(root.bar.foreground, 1.3)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      Column {
        id: info
        spacing: Style.space(1)
        anchors.left: notifIcon.right
        anchors.leftMargin: Style.space(10)
        anchors.right: dismissBtn.visible ? dismissBtn.left : parent.right
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter

        Text {
          text: notif.notification ? notif.notification.appName : ""
          color: Qt.darker(root.bar.foreground, 1.3)
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          width: parent.width
        }

        Row {
          width: parent.width
          spacing: Style.space(4)

          Text {
            id: senderText
            text: notif.notification ? notif.notification.title : ""
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideRight
            width: Math.min(implicitWidth, parent.width * 0.5)
          }

          Text {
            text: notif.notification ? notif.notification.text : ""
            color: Qt.darker(root.bar.foreground, 1.3)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.body
            elide: Text.ElideRight
            width: parent.width - senderText.width - parent.spacing
          }
        }
      }

      Row {
        id: dismissBtn
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(4)
        visible: notifMouse.containsMouse || notif.rowSelected

        PanelActionButton {
          iconText: "󰅖" // nf-md-close
          tooltipText: "Dismiss"
          foreground: root.bar.foreground
          hoverColor: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: {
            var id = notif.notification ? notif.notification.id : ""
            root.dismissNotification(root.selectedDeviceId, id)
          }
        }
      }
    }
  }

  function pendingActionFor(deviceId) {
    return Model.pendingAction(pendingActions, deviceId)
  }
}
