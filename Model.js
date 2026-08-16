// Pure parsing/projection helpers for the kdeconnect bridge. Node-runnable
// (module.exports) so it is the plugin's single testing seam. No Quickshell
// APIs in this file.

function toArray(values) {
  if (!values) return []
  if (Array.isArray(values)) return values.slice()
  var length = Number(values.length || 0)
  if (!isFinite(length) || length <= 0) return []
  var list = []
  for (var i = 0; i < length; i++) list.push(values[i])
  return list
}

// ---------------------------------------------------------------- monitor

// Splits the raw busctl monitor output into records. busctl separates records
// with blank lines and starts each with the unicode bullet; both are relied on.
function splitRecords(text) {
  var out = []
  toArray(String(text || "").split(/\n\n+/)).forEach(function(block) {
    var lines = block.split("\n")
    var hit = lines.some(function(line) { return /^\s*‣\s*Type=/.test(line) })
    if (hit) out.push(lines)
  })
  return out
}

var PAYLOAD_LINE = /^\s+(BOOLEAN|INT32|UINT32|STRING|OBJECT_PATH)\b\s*(.*?)\s*;?\s*$/

function parsePayloadValue(raw) {
  var match = PAYLOAD_LINE.exec(String(raw))
  if (!match) return null
  var type = match[1]
  var text = match[2].replace(/^"|"$/g, "")
  if (type === "BOOLEAN") return text === "true"
  if (type === "INT32" || type === "UINT32") return parseInt(text, 10)
  return text
}

// A single busctl monitor record (array of lines) -> event object or null.
// Only kconnect device/daemon signals map to events; everything else (method
// calls, replies, other apps' traffic) is dropped.
function parseMonitorRecord(lines) {
  var type = ""
  var path = ""
  var iface = ""
  var member = ""
  var values = []
  var inBody = false

  toArray(lines).forEach(function(line) {
    var typeMatch = /^\s*‣\s*Type=(\w+)/.exec(line)
    if (typeMatch) type = typeMatch[1]
    // busctl packs several Field=value pairs per line, each separated by
    // two spaces; walk them all.
    var fieldRe = /(?:^|\s{2,})([A-Za-z]\w*)=(\S+)/g
    var fieldMatch
    while ((fieldMatch = fieldRe.exec(line))) {
      var field = fieldMatch[1]
      var value = fieldMatch[2]
      if (field === "Path") path = value
      else if (field === "Interface") iface = value
      else if (field === "Member") member = value
    }
    if (/MESSAGE\s+"([^"]*)"\s*\{/.test(line)) { inBody = true; return }
    if (inBody) {
      var parsed = parsePayloadValue(line)
      if (parsed !== null) values.push(parsed)
    }
  })

  if (type !== "signal") return null
  if (path.indexOf("/modules/kdeconnect") !== 0) return null

  var segments = path.split("/")
  var deviceId = segments.length > 4 ? segments[4] : ""

  if (iface === "org.kde.kdeconnect.device") {
    if (member === "reachableChanged") {
      return { kind: "reachableChanged", deviceId: deviceId, reachable: !!values[0] }
    }
    if (member === "pairStateChanged") {
      return { kind: "pairStateChanged", deviceId: deviceId, pairState: Number(values[0]) || 0 }
    }
    if (member === "pairingFailed") {
      return { kind: "pairingFailed", deviceId: deviceId, error: String(values[0] || "") }
    }
    if (member === "nameChanged") {
      return { kind: "nameChanged", deviceId: deviceId, name: String(values[0] || "") }
    }
  }

  if (iface === "org.kde.kdeconnect.device.battery" && member === "refreshed") {
    return { kind: "batteryRefreshed", deviceId: deviceId, charging: !!values[0], charge: Number(values[1]) || 0 }
  }

  // The notifications plugin announces phone-notification lifecycle changes
  // with the notification id; the row data is re-read with a get-property.
  if (iface === "org.kde.kdeconnect.device.notifications") {
    if (member === "notificationPosted" || member === "notificationUpdated"
      || member === "notificationRemoved") {
      return { kind: member, deviceId: deviceId, notificationId: String(values[0] || "") }
    }
    if (member === "allNotificationsRemoved") {
      return { kind: "allNotificationsRemoved", deviceId: deviceId }
    }
  }

  // The mprisremote plugin re-broadcasts the whole current-player state as a
  // no-arg signal whenever the phone reports a change; the state itself is
  // re-read with a get-property. These events only trigger a refresh.
  if (iface === "org.kde.kdeconnect.device.mprisremote"
    && (member === "propertiesChanged" || member === "playingChanged")) {
    return { kind: "mprisChanged", deviceId: deviceId }
  }

  if (iface === "org.kde.kconnect.daemon") {
    if (member === "deviceAdded") return { kind: "deviceAdded", deviceId: "" }
    if (member === "deviceRemoved") return { kind: "deviceRemoved", deviceId: "" }
    if (member === "deviceVisibilityChanged") return { kind: "deviceVisibilityChanged", deviceId: "" }
    if (member === "pairingRequestsChanged") return { kind: "pairingRequestsChanged", deviceId: "" }
  }

  return null
}

// --------------------------------------------------------------- poll list

// "  - Name: id on address via backend (paired and reachable)"  -> row
var DEVICE_LINE = /^-\s*(.+?):\s*(\S+)\s+on\s+(.+?)\s+via\s+(.+?)\s+\((.*)\)$/

function markerToState(marker) {
  var text = String(marker || "").toLowerCase()
  // Word-boundary so "unpaired" is not read as paired.
  return {
    paired: /\bpaired\b/.test(text),
    reachable: /\breachable\b/.test(text)
  }
}

function parseDeviceList(text) {
  var rows = []
  toArray(String(text || "").split("\n")).forEach(function(line) {
    var match = DEVICE_LINE.exec(line)
    if (!match) return
    var state = markerToState(match[5])
    rows.push({
      id: match[2],
      name: match[1],
      address: match[3],
      backend: match[4],
      paired: state.paired,
      reachable: state.reachable
    })
  })
  return rows
}

// ------------------------------------------------------------ projections

// Anything that crosses into QML is reduced to primitives.
function deviceRow(device) {
  if (!device) return null
  var pairState = Number(device.pairState) || 0
  return {
    id: String(device.id || ""),
    name: String(device.name || device.id || "Unknown device"),
    reachable: !!device.reachable,
    paired: !!device.paired,
    pairState: pairState,
    pending: pairState === 1 || pairState === 2,
    charge: Number.isFinite(Number(device.charge)) ? Number(device.charge) : -1,
    charging: !!device.charging,
    error: String(device.error || "")
  }
}

// Poll rows (from parseDeviceList) are the truth for the device set, pairing
// and reachability; everything the poll does not report is inherited from the
// current state so monitor-fed details (battery, pending, errors) survive.
function mergePoll(state, rows) {
  var next = {}
  toArray(rows).forEach(function(row) {
    var prev = state[row.id] || {}
    next[row.id] = {
      id: row.id,
      name: row.name,
      paired: !!row.paired,
      reachable: !!row.reachable,
      pairState: Number(prev.pairState) || 0,
      charge: Number.isFinite(Number(prev.charge)) ? Number(prev.charge) : -1,
      charging: !!prev.charging,
      error: String(prev.error || "")
    }
  })
  return next
}

function reduceDeviceState(state, event) {
  if (!event) return state || {}
  var next = cloneMap(state || {})

  if (event.kind === "poll") return mergePoll(next, event.rows || [])

  // Daemon-level signals carry no device id; they are poll triggers, not
  // state changes.
  if (!event.deviceId || event.deviceId === "") return next
  var device = cloneMap(next[event.deviceId]) || {}

  if (event.kind === "reachableChanged") {
    device.reachable = !!event.reachable
    next[event.deviceId] = device
  } else if (event.kind === "pairStateChanged") {
    device.pairState = Number(event.pairState) || 0
    device.error = ""
    next[event.deviceId] = device
  } else if (event.kind === "pairingFailed") {
    device.pairState = 0
    device.error = String(event.error || "Pairing failed")
    next[event.deviceId] = device
  } else if (event.kind === "nameChanged") {
    device.name = String(event.name || "")
    next[event.deviceId] = device
  } else if (event.kind === "batteryRefreshed") {
    device.charge = Number(event.charge) || 0
    device.charging = !!event.charging
    next[event.deviceId] = device
  }

  return next
}

function groupDevices(rows) {
  var groups = { reachable: [], offline: [], pending: [], discovered: [] }
  toArray(rows).forEach(function(row) {
    var d = deviceRow(row)
    if (d.pending) groups.pending.push(d)
    else if (d.paired && d.reachable) groups.reachable.push(d)
    else if (d.paired) groups.offline.push(d)
    else groups.discovered.push(d)
  })
  return groups
}

// "i 80\nb true" from `busctl get-property ... charge isCharging`
function parseGetProperties(text, names) {
  var out = {}
  var lines = toArray(String(text || "").split("\n"))
  toArray(names).forEach(function(name, index) {
    var line = lines[index]
    if (!line) return
    var match = /^\s*(b|i|u|s)\s+(.*?)\s*$/.exec(line)
    if (!match) return
    var type = match[1]
    var value = match[2].replace(/^"|"$/g, "")
    if (type === "b") out[name] = value === "true"
    else if (type === "i" || type === "u") out[name] = parseInt(value, 10)
    else out[name] = value
  })
  return out
}

function parseBatteryGet(text, names) {
  return parseGetProperties(text, names)
}

// mpris state: deviceId -> { title, artist, isPlaying, artUrl }. Kept apart
// from the device rows because the 30s poll would otherwise wipe it; only the
// detail screen reads it.
function withMpris(state, deviceId, parsed) {
  var next = cloneMap(state || {})
  if (!deviceId) return next
  next[deviceId] = {
    title: String(parsed.title || ""),
    artist: String(parsed.artist || ""),
    isPlaying: !!parsed.isPlaying,
    artUrl: String(parsed.artUrl || "")
  }
  return next
}

// ------------------------------------------------------------ notifications

// The `as` reply of activeNotifications, e.g. `as 4 "5" "4" "3" "2"`.
function parseNotificationIds(text) {
  var ids = []
  var re = /"([^"]*)"/g
  var match
  while ((match = re.exec(String(text || "")))) ids.push(match[1])
  return ids
}

// A single phone-notification row projected for QML.
function notificationRow(props) {
  return {
    id: String(props.id || ""),
    appName: String(props.appName || ""),
    title: String(props.title || ""),
    text: String(props.text || ""),
    iconPath: String(props.iconPath || ""),
    hasIcon: !!props.hasIcon,
    dismissable: !!props.dismissable
  }
}

// Add or update one notification for a device. New rows go to the front;
// recency of the rendered list is enforced by sortNotifications.
function withNotification(state, deviceId, id, props) {
  var next = cloneMap(state || {})
  if (!deviceId || !id) return next
  var rows = (next[deviceId] || []).slice()
  var row = notificationRow(props)
  row.id = String(id || "")
  var found = -1
  for (var i = 0; i < rows.length; i++) {
    if (rows[i].id === id) { found = i; break }
  }
  if (found >= 0) rows[found] = row
  else rows.unshift(row)
  next[deviceId] = rows
  return next
}

function withoutNotification(state, deviceId, id) {
  var next = cloneMap(state || {})
  if (!deviceId || !id) return next
  var rows = (next[deviceId] || []).slice()
  for (var i = 0; i < rows.length; i++) {
    if (rows[i].id === id) { rows.splice(i, 1); break }
  }
  next[deviceId] = rows
  return next
}

function clearNotifications(state, deviceId) {
  var next = cloneMap(state || {})
  if (!deviceId) return next
  next[deviceId] = []
  return next
}

// kdeconnect notification ids are incrementing integers, so newest-first is a
// numeric descending sort; non-numeric ids keep their relative order.
function sortNotifications(list) {
  var rows = (list || []).slice()
  rows.sort(function(a, b) {
    var na = Number(a.id)
    var nb = Number(b.id)
    if (!isFinite(na) || !isFinite(nb)) return 0
    return nb - na
  })
  return rows
}

// ------------------------------------------------------------------ utils

function cloneMap(map) {
  var next = {}
  for (var key in map || {}) next[key] = map[key]
  return next
}

function mapValues(map) {
  var out = []
  for (var key in map || {}) out.push(map[key])
  return out
}

// Four-state grouping straight from the state map (reachable/offline/
// pending/discovered), so Panel.qml never builds the intermediate array.
function groupState(state) {
  return groupDevices(mapValues(state))
}

var SECTION_LABELS = {
  pending: "PAIRING",
  reachable: "REACHABLE",
  offline: "OFFLINE",
  discovered: "DISCOVERED"
}

function sectionLabel(section) {
  return SECTION_LABELS[section] || String(section || "").toUpperCase()
}

function pendingAction(actions, deviceId) {
  return deviceId && actions && actions[deviceId] ? actions[deviceId] : ""
}

function withPendingAction(actions, deviceId, action) {
  var next = cloneMap(actions)
  if (!deviceId) return next
  if (action) next[deviceId] = action
  else delete next[deviceId]
  return next
}

if (typeof module !== "undefined") {
  module.exports = {
    toArray: toArray,
    splitRecords: splitRecords,
    parseMonitorRecord: parseMonitorRecord,
    parseDeviceList: parseDeviceList,
    deviceRow: deviceRow,
    mergePoll: mergePoll,
    reduceDeviceState: reduceDeviceState,
    groupDevices: groupDevices,
    parseGetProperties: parseGetProperties,
    parseBatteryGet: parseBatteryGet,
    withMpris: withMpris,
    parseNotificationIds: parseNotificationIds,
    notificationRow: notificationRow,
    withNotification: withNotification,
    withoutNotification: withoutNotification,
    clearNotifications: clearNotifications,
    sortNotifications: sortNotifications,
    cloneMap: cloneMap,
    mapValues: mapValues,
    groupState: groupState,
    sectionLabel: sectionLabel,
    pendingAction: pendingAction,
    withPendingAction: withPendingAction
  }
}
