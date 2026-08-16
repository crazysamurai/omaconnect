const { test } = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const Model = require("../Model.js")

const fixture = (name) =>
  fs.readFileSync(path.join(__dirname, "..", "fixtures", name), "utf8")

test("splitRecords splits the monitor fixture into 9 records", () => {
  const records = Model.splitRecords(fixture("monitor-signals.txt"))
  assert.equal(records.length, 9)
})

test("parseMonitorRecord maps each kconnect signal", () => {
  const records = Model.splitRecords(fixture("monitor-signals.txt"))
  const events = records.map(Model.parseMonitorRecord)

  assert.deepEqual(events[0], {
    kind: "reachableChanged",
    deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
    reachable: false
  })
  assert.deepEqual(events[1], {
    kind: "pairStateChanged",
    deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
    pairState: 1
  })
  assert.deepEqual(events[2], {
    kind: "pairingFailed",
    deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
    error: "canceled"
  })
  assert.deepEqual(events[3], {
    kind: "nameChanged",
    deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
    name: "Nothing Phone 2a Plus"
  })
  assert.deepEqual(events[4], {
    kind: "batteryRefreshed",
    deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
    charging: true,
    charge: 80
  })
  assert.deepEqual(events[5], { kind: "pairingRequestsChanged", deviceId: "" })
  assert.deepEqual(events[6], {
    kind: "reachableChanged",
    deviceId: "999999999999",
    reachable: true
  })
})

test("parseMonitorRecord drops non-kconnect traffic", () => {
  const records = Model.splitRecords(fixture("monitor-signals.txt"))
  const events = records.map(Model.parseMonitorRecord)
  assert.equal(events[7], null) // dbus NameOwnerChanged
  assert.equal(events[8], null) // method_call sendPing
})

test("parseMonitorRecord maps mprisremote changes to a refresh trigger", () => {
  const events = Model.splitRecords(fixture("monitor-mpris.txt")).map(Model.parseMonitorRecord)
  assert.deepEqual(events, [{
    kind: "mprisChanged",
    deviceId: "6af4e27ac77842aaa9c4b298873b05f6"
  }])
})

test("parseMonitorRecord maps notification lifecycle signals", () => {
  const events = Model.splitRecords(fixture("monitor-notifications.txt")).map(Model.parseMonitorRecord)
  assert.deepEqual(events, [
    {
      kind: "notificationPosted",
      deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
      notificationId: "5"
    },
    {
      kind: "notificationUpdated",
      deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
      notificationId: "5"
    },
    {
      kind: "notificationRemoved",
      deviceId: "6af4e27ac77842aaa9c4b298873b05f6",
      notificationId: "2"
    },
    {
      kind: "allNotificationsRemoved",
      deviceId: "6af4e27ac77842aaa9c4b298873b05f6"
    }
  ])
})

test("parseNotificationIds reads the activeNotifications reply", () => {
  assert.deepEqual(
    Model.parseNotificationIds(fixture("notifications-active.txt")),
    ["5", "4", "3", "2"]
  )
})

test("parseGetProperties reads a notification object", () => {
  const props = Model.parseGetProperties(fixture("notification-props.txt"),
    ["appName", "title", "text", "iconPath", "hasIcon", "dismissable"])
  assert.equal(props.appName, "WhatsApp")
  assert.equal(props.title, "Decathlon India")
  assert.ok(props.text.startsWith("Proudly forged in India"))
  assert.equal(props.hasIcon, true)
  assert.equal(props.dismissable, true)
  assert.equal(props.iconPath, "/tmp/kdeconnect_samurai/09a841e3731fdd7ee3941bc39b713703")
})

test("withNotification adds newest rows at the front and updates in place", () => {
  let state = Model.withNotification({}, "d1", "2", { appName: "A", title: "t2", text: "", iconPath: "", hasIcon: false, dismissable: true })
  state = Model.withNotification(state, "d1", "5", { appName: "A", title: "t5", text: "", iconPath: "", hasIcon: false, dismissable: true })
  assert.deepEqual(state.d1.map((r) => r.id), ["5", "2"])
  state = Model.withNotification(state, "d1", "5", { appName: "A", title: "t5b", text: "y", iconPath: "", hasIcon: false, dismissable: true })
  assert.equal(state.d1[0].title, "t5b")
  assert.deepEqual(state.d1.map((r) => r.id), ["5", "2"])
})

test("withoutNotification and clearNotifications drop rows", () => {
  let state = Model.withNotification({}, "d1", "2", {})
  state = Model.withNotification(state, "d1", "5", {})
  state = Model.withoutNotification(state, "d1", "2")
  assert.deepEqual(state.d1.map((r) => r.id), ["5"])
  state = Model.clearNotifications(state, "d1")
  assert.deepEqual(state.d1, [])
})

test("sortNotifications orders by descending numeric id", () => {
  const sorted = Model.sortNotifications([{ id: "3" }, { id: "5" }, { id: "2" }])
  assert.deepEqual(sorted.map((r) => r.id), ["5", "3", "2"])
})

test("parseDeviceList parses a single reachable device", () => {
  const rows = Model.parseDeviceList(fixture("devicelist-single.txt"))
  assert.equal(rows.length, 1)
  assert.deepEqual(rows[0], {
    id: "6af4e27ac77842aaa9c4b298873b05f6",
    name: "Nothing Phone 2a Plus",
    address: "192.168.1.38",
    backend: "LAN",
    paired: true,
    reachable: true
  })
})

test("parseDeviceList maps all four status markers", () => {
  const rows = Model.parseDeviceList(fixture("devicelist-mixed.txt"))
  assert.equal(rows.length, 4)
  assert.equal(rows[0].paired, true)
  assert.equal(rows[0].reachable, true)
  assert.equal(rows[1].paired, true)
  assert.equal(rows[1].reachable, false)
  assert.equal(rows[2].paired, false)
  assert.equal(rows[2].reachable, true)
  assert.equal(rows[3].paired, false)
  assert.equal(rows[3].reachable, false)
})

test("parseDeviceList handles the empty listing", () => {
  assert.deepEqual(Model.parseDeviceList(fixture("devicelist-empty.txt")), [])
})

test("deviceRow projects primitives and derives pending", () => {
  const row = Model.deviceRow({
    id: "abc",
    name: "Phone",
    reachable: true,
    paired: true,
    pairState: 2,
    charge: 55,
    charging: false,
    error: ""
  })
  assert.deepEqual(row, {
    id: "abc",
    name: "Phone",
    reachable: true,
    paired: true,
    pairState: 2,
    pending: true,
    charge: 55,
    charging: false,
    error: ""
  })
})

test("reduceDeviceState applies a poll snapshot", () => {
  const rows = Model.parseDeviceList(fixture("devicelist-single.txt"))
  const state = Model.reduceDeviceState({}, { kind: "poll", rows })
  assert.equal(state["6af4e27ac77842aaa9c4b298873b05f6"].reachable, true)
})

test("reduceDeviceState applies device signals", () => {
  let state = Model.reduceDeviceState({}, {
    kind: "poll",
    rows: Model.parseDeviceList(fixture("devicelist-single.txt"))
  })
  const id = "6af4e27ac77842aaa9c4b298873b05f6"

  state = Model.reduceDeviceState(state, { kind: "reachableChanged", deviceId: id, reachable: false })
  assert.equal(state[id].reachable, false)

  state = Model.reduceDeviceState(state, { kind: "pairStateChanged", deviceId: id, pairState: 2 })
  assert.equal(state[id].pairState, 2)
  assert.equal(state[id].error, "")

  state = Model.reduceDeviceState(state, { kind: "pairingFailed", deviceId: id, error: "canceled" })
  assert.equal(state[id].pairState, 0)
  assert.equal(state[id].error, "canceled")

  state = Model.reduceDeviceState(state, { kind: "batteryRefreshed", deviceId: id, charge: 80, charging: true })
  assert.equal(state[id].charge, 80)
  assert.equal(state[id].charging, true)
})

test("reduceDeviceState ignores daemon-level triggers", () => {
  let state = Model.reduceDeviceState({}, { kind: "poll", rows: [] })
  state = Model.reduceDeviceState(state, { kind: "deviceAdded", deviceId: "" })
  state = Model.reduceDeviceState(state, { kind: "pairingRequestsChanged", deviceId: "" })
  assert.deepEqual(state, {})
})

test("reduceDeviceState poll preserves monitor-fed detail", () => {
  const id = "6af4e27ac77842aaa9c4b298873b05f6"
  let state = Model.reduceDeviceState({}, {
    kind: "poll",
    rows: Model.parseDeviceList(fixture("devicelist-single.txt"))
  })
  state = Model.reduceDeviceState(state, { kind: "batteryRefreshed", deviceId: id, charge: 42, charging: false })
  state = Model.reduceDeviceState(state, { kind: "pairStateChanged", deviceId: id, pairState: 1 })
  state = Model.reduceDeviceState(state, {
    kind: "poll",
    rows: Model.parseDeviceList(fixture("devicelist-single.txt"))
  })
  assert.equal(state[id].charge, 42)
  assert.equal(state[id].pairState, 1)
  assert.equal(state[id].reachable, true)
})

test("groupDevices partitions into the four buckets", () => {
  const rows = Model.parseDeviceList(fixture("devicelist-mixed.txt"))
  const before = Model.groupDevices(rows)
  assert.equal(before.pending.length, 0)
  assert.equal(before.reachable.length, 1)
  assert.equal(before.reachable[0].id, "6af4e27ac77842aaa9c4b298873b05f6")
  assert.equal(before.offline.length, 1)
  assert.equal(before.offline[0].id, "abc123def456")
  assert.equal(before.discovered.length, 2)
  assert.deepEqual(
    before.discovered.map((d) => d.id).sort(),
    ["999999999999", "def456789abc"]
  )

  rows[0].pairState = 2 // phone now pending
  const after = Model.groupDevices(rows)
  assert.equal(after.pending.length, 1)
  assert.equal(after.pending[0].id, "6af4e27ac77842aaa9c4b298873b05f6")
  assert.equal(after.reachable.length, 0)
})

test("parseBatteryGet maps typed values to names", () => {
  const out = Model.parseBatteryGet("i 80\nb true", ["charge", "isCharging"])
  assert.equal(out.charge, 80)
  assert.equal(out.isCharging, true)
})

test("parseBatteryGet tolerates missing lines", () => {
  const out = Model.parseBatteryGet("i 80", ["charge", "isCharging"])
  assert.equal(out.charge, 80)
  assert.equal(out.isCharging, undefined)
})

test("parseGetProperties maps strings with spaces and booleans", () => {
  const out = Model.parseGetProperties(
    's "HUGE LIGHT BUFFS AND NERFS! WoT 2.4"\ns "QuickyBaby"\nb true\ns "file:///tmp/art.jpg"',
    ["title", "artist", "isPlaying", "artUrl"]
  )
  assert.equal(out.title, "HUGE LIGHT BUFFS AND NERFS! WoT 2.4")
  assert.equal(out.artist, "QuickyBaby")
  assert.equal(out.isPlaying, true)
  assert.equal(out.artUrl, "file:///tmp/art.jpg")
})

test("withMpris normalizes a parsed snapshot", () => {
  const state = Model.withMpris({}, "abc123", {
    title: "Song",
    artist: "Band",
    isPlaying: true,
    artUrl: "file:///tmp/art.jpg"
  })
  assert.deepEqual(state.abc123, {
    title: "Song",
    artist: "Band",
    isPlaying: true,
    artUrl: "file:///tmp/art.jpg"
  })
  const cleared = Model.withMpris(state, "abc123", { title: "", artist: "", isPlaying: false, artUrl: "" })
  assert.equal(cleared.abc123.title, "")
  assert.equal(cleared.abc123.isPlaying, false)
  assert.equal(cleared.abc123.artUrl, "")
})

test("sectionLabel maps sections to display text", () => {
  assert.equal(Model.sectionLabel("pending"), "PAIRING")
  assert.equal(Model.sectionLabel("reachable"), "REACHABLE")
  assert.equal(Model.sectionLabel("offline"), "OFFLINE")
  assert.equal(Model.sectionLabel("discovered"), "DISCOVERED")
  assert.equal(Model.sectionLabel("weird"), "WEIRD")
})

test("pendingAction and withPendingAction set and clear", () => {
  let actions = Model.withPendingAction({}, "abc", "ring")
  assert.equal(Model.pendingAction(actions, "abc"), "ring")
  actions = Model.withPendingAction(actions, "abc", "")
  assert.equal(Model.pendingAction(actions, "abc"), "")
  assert.deepEqual(actions, {})
})

test("groupState groups straight from the state map", () => {
  const id = "6af4e27ac77842aaa9c4b298873b05f6"
  let state = Model.reduceDeviceState({}, {
    kind: "poll",
    rows: Model.parseDeviceList(fixture("devicelist-single.txt"))
  })
  state = Model.reduceDeviceState(state, { kind: "batteryRefreshed", deviceId: id, charge: 81, charging: true })
  const groups = Model.groupState(state)
  assert.equal(groups.reachable.length, 1)
  assert.equal(groups.reachable[0].id, id)
  assert.equal(groups.reachable[0].charge, 81)
  assert.equal(groups.charging, undefined) // groups are the four device buckets
  assert.equal(groups.offline.length, 0)
})
