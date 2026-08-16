# omaconnect — Omarchy phone-management plugin

A third-party Omarchy shell plugin (bar-widget + panel) that manages an Android
phone KDE-Connect-style. Backend is the **`kdeconnect`** Arch package
(`kdeconnectd` daemon + `kdeconnect-cli`); the plugin is the native Quickshell
UI on top. Six pillars: pairing + battery, find my phone + ping, file sharing,
clipboard sync, SMS messaging, phone notifications on desktop.

**Constraint that shapes the design:** Quickshell 0.3.0 has no generic D-Bus
module, so the plugin talks to `kdeconnectd` through `kdeconnect-cli`
subprocesses — a long-running `--monitor` stream for live events (battery,
pairing, reachability) + one-shot calls for actions. Phone notification
mirroring is free: `kdeconnectd` posts them to `org.freedesktop.Notifications`,
which Quickshell's notification service already serves.

## Phase 0 — Backend setup

1. `omarchy pkg add kdeconnect` (drops in `kdeconnectd` + `kdeconnect-cli`;
   D-Bus auto-activated, no systemd unit needed).
2. Read the installed `kdeconnect-cli --help` to pin exact flags and
   `--monitor` line format for this version.
3. If a firewall is active, allow UDP/TCP 1714–1764.
4. Create a dedicated inbox `~/Phone` and point kdeconnect's incoming-file dir
   at it (via `kdeconnect-settings`/config); pair the phone from the panel or
   CLI (`kdeconnect-cli -d <id> --pair`, accept code on Android).
5. Verify `org.freedesktop.Notifications` is claimed on the session bus so
   phone notifications land.

## Phase 1 — Scaffold

`~/.config/omarchy/plugins/omaconnect/`

- `manifest.json` — schemaVersion 1, id `omaconnect`, kinds `["bar-widget"]`,
  `entryPoints.barWidget = "Panel.qml"`, barWidget displayName "Phone",
  category "Network", defaultSection `right`. Validate with
  `omarchy plugin validate`.

## Phase 2 — Backend bridge

- `Model.js` — pure parsing helpers: monitor-line parser, device row
  projection, grouping (reachable/paired/offline/discovered).
- `Panel.qml` — owns the long-running `Process` running
  `kdeconnect-cli --monitor` (`SplitParser` for line events:
  `deviceAdded/deviceRemoved/reachableChanged/pairRequested/pairingChanged/batteryChanged`)
  + a ~10s polling `Timer` for truth from `kdeconnect-cli --list-devices`.
- One-shot action helpers: `--pair/--unpair`, `--ring`, `--ping`, `--share`
  (files via existing `omarchy file select`), `--send-clipboard` /
  `--receive-clipboard` (paired with `wl-copy`), `--send-sms --destination`.
- Inbox watcher: `inotifywait -m ~/Phone` → `notify-send` when the phone pushes
  a file.

## Phase 3 — Panel UI

Modeled on the `omarchy.bluetooth` panel conventions (extends `qs.Ui.Panel`,
`moduleName`/`ipcTarget`, shared cursor navigation, `qs.Ui`/`qs.Commons`
styling):

- **Bar button**: phone glyph, state-driven (offline/reachable/battery %).
- **Device list**: paired devices by reachability; pair-request banner
  (accept/reject).
- **Device detail**: status + battery + action grid — Ring, Ping, Send file,
  Push clipboard, Pull clipboard, Send SMS, Unpair.
- **SMS composer**: number + message fields with send feedback.

## Phase 4 — Wire in

- `omarchy plugin enable omaconnect --section right`; shell hot-reloads. Verify
  with `omarchy-shell shell rescanPlugins` if a reload stalls.
- End-to-end test each pillar; check `omarchy debug --no-sudo --print` / QML
  console for errors.

## Out of scope (post-MVP)

Remote input (phone→desktop), screen mirroring (scrcpy), media remote,
run-command.
