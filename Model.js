// Pure parsing/projection helpers for the kdeconnect bridge. Node-runnable
// (module.exports) so it is the plugin's single testing seam.

function toArray(values) {
  if (!values) return []
  if (Array.isArray(values)) return values.slice()
  var length = Number(values.length || 0)
  if (!isFinite(length) || length <= 0) return []
  var list = []
  for (var i = 0; i < length; i++) list.push(values[i])
  return list
}

function parseMonitorRecord(lines) {
  return null
}

function parseDeviceList(text) {
  return []
}

function deviceRow(device) {
  return null
}

function groupDevices(rows) {
  return { reachable: [], offline: [], pending: [], discovered: [] }
}

function reduceDeviceState(state, event) {
  return state
}

function cloneMap(map) {
  var next = ({})
  for (var key in map || {}) next[key] = map[key]
  return next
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
    parseMonitorRecord: parseMonitorRecord,
    parseDeviceList: parseDeviceList,
    deviceRow: deviceRow,
    groupDevices: groupDevices,
    reduceDeviceState: reduceDeviceState,
    cloneMap: cloneMap,
    pendingAction: pendingAction,
    withPendingAction: withPendingAction
  }
}
