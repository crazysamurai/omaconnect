# omaconnect — native KDE Connect bar widget

Status: ready-for-agent

> Implementation notes: scaffold done (manifest validated, enabled, live in the right bar section). Model.js done — parsers, reducer, grouping, `node --test` 17/17 green against real captured fixtures. Panel.qml implemented and live — monitor (`busctl --user monitor`), 30s poll (`kdeconnect-cli --list-devices`), battery (`busctl get-property`), inbox watcher (`inotifywait ~/Phone`), pair/unpair/ring/ping/clipboard/sms/share, accept/reject pairing. Live-load verified: all subprocesses spawn in the running shell, no QML warnings. Awaiting interactive e2e (phone-side matrix) and pair round-trip.

## Problem Statement

Managing an Android phone with KDE Connect today means running the full `kdeconnect-app` — a foreign Qt tray application sitting in an Omarchy-native shell. There's no native way to see phone state, pair, ring, share files, push the clipboard, or send SMS from the bar, and the phone's notifications appear only through the app.

## Solution

A native Omarchy bar-widget plugin, `samurai.omaconnect`, in the bar's right section. It talks to the existing `kdeconnectd` daemon via `kdeconnect-cli` one-shot calls and a live D-Bus signal stream (`busctl --user monitor org.kde.kdeconnect.daemon`) with a polling fallback — no second app, no second Quickshell process. It covers pairing + battery, find-my-phone + ping, file sharing, clipboard push, SMS, and phone notifications (free via the shell's notification service), replacing `kdeconnect-app`.

## User Stories

1. As an Omarchy user, I want a phone glyph in the bar, so I can see my phone's connection state at a glance.
2. As an Omarchy user, I want the bar glyph to show battery percentage when a phone is reachable, so I can check charge without opening anything.
3. As an Omarchy user, I want the bar glyph to reflect offline state, so I can tell the phone is out of reach.
4. As an Omarchy user, I want to click the glyph to open a phone panel, so I can manage my device.
5. As an Omarchy user, I want to close the panel with Escape or the shell hide route, so it behaves like every other bar widget.
6. As an Omarchy user, I want to see my reachable devices listed first, so I can act on an online device immediately.
7. As an Omarchy user, I want to see paired-but-offline devices, so I know they exist even when out of range.
8. As an Omarchy user, I want to see unpaired devices discovered on the network, so I can pair a new phone.
9. As an Omarchy user, I want a banner when the phone initiates a pairing request, so I can accept or reject it.
10. As an Omarchy user, I want to pair a discovered device from the panel, so I can connect without opening the phone app.
11. As an Omarchy user, I want to see a selected device's status and battery in a detail view, so I know its health.
12. As an Omarchy user, I want to unpair a device, so I can stop trusting it.
13. As an Omarchy user, I want the panel to update live when reachability changes, so I never see stale state.
14. As an Omarchy user, I want to ring a device, so I can find a misplaced phone.
15. As an Omarchy user, I want to ping a device, so I can verify the link works.
16. As an Omarchy user, I want to send files from the desktop to a phone via the Omarchy file picker, so I can move files without cables.
17. As an Omarchy user, I want files the phone sends me to land in a dedicated inbox, so they don't mix with Downloads.
18. As an Omarchy user, I want a desktop notification when the phone pushes a file, so I notice incoming files.
19. As an Omarchy user, I want to push my desktop clipboard to the phone, so I can paste on mobile.
20. As an Omarchy user, I want to compose an SMS with a phone number and message, so I can text from the desktop.
21. As an Omarchy user, I want confirmation when an SMS is sent, so I know the action succeeded.
22. As an Omarchy user, I want phone notifications mirrored to the desktop, so I don't miss them while at the machine.
23. As an Omarchy user, I want to manage more than one device, so multiple pairs are supported.
24. As an Omarchy user, I want the bar to show the primary device, so the glyph stays meaningful with several devices.
25. As an Omarchy user, I want keyboard cursor navigation through the panel, matching the bluetooth widget's conventions.
26. As an Omarchy user, I want the widget to survive `kdeconnectd` being stopped or restarted, so the shell never crashes.
27. As an Omarchy user, I want enable/disable/reload to work cleanly, so the widget is removable without side effects.

## Implementation Decisions

- **Plugin identity**: id `samurai.omaconnect`, kind `bar-widget`, entry point is `Panel.qml` directly (the bluetooth/agents pattern, not the clock's `BarWidget.qml` wrapper). `barWidget.defaultSection` = `right`, `category` = Network, displayName "Phone". Manifest validated against `omarchy plugin validate` rules (schemaVersion 1, required fields, safe relative entry point, no symlinks, non-`omarchy.*` id).
- **Dev/install layout**: the repo is the canonical source; the running plugin is a `git clone` of it at `~/.config/omarchy/plugins/samurai.omaconnect` (a symlink is rejected by the validator). Enable with `--section right`; iterate in the checkout, push back to the repo.
- **Live event source**: `busctl --user monitor` (unfiltered) as a long-running subprocess (Quickshell `Process`), parsed in Model.js by matching `Path` prefix `/modules/kdeconnect` — the kconnect signals are emitted on the `org.kde.kdeconnect` bus name; `org.kde.kconnect.daemon` is the *interface* name, not a bus name to filter on (verified by introspection + captured traffic). Output is multi-line records separated by blank lines; the panel buffers lines and parses a complete record at each boundary. Replaces the nonexistent `kdeconnect-cli --monitor` (ADR-0001). Restart with 5s→60s backoff if the monitor exits.
- **Poll truth**: `kdeconnect-cli --list-devices` at startup and every ~30s as a resilience/truth net. The `-l` status marker set is exactly four strings (verified from the binary): `(paired and reachable)`, `(paired)`, `(reachable)`, `(unpaired)`. Battery values come from `busctl --user get-property …/<device>/battery org.kde.kdeconnect.device.battery charge isCharging` since `-l` doesn't print them; live updates arrive via the `refreshed(b i)` signal.
- **Event vocabulary consumed**: device `reachableChanged(b)/pairStateChanged(i)/pairingFailed(s)/nameChanged(s)`; battery `refreshed(b i)`; daemon `deviceAdded/deviceRemoved/deviceVisibilityChanged/pairingRequestsChanged` carry no device id and are used as poll triggers only (state changes come from the poll snapshot). Pending is derived from device-level `pairStateChanged` (1 = we requested, 2 = peer requested) — the daemon `pairingRequests` `a{oa{ss}}` property is not parsed.
- **Four-state device model**: a device is in exactly one of `reachable` (paired + reachable), `offline` (paired + unreachable), `pending` (pair-requested), or `discovered` (unpaired, seen). Reachability and pairing are resolved into this partition. The primary device — first reachable phone — drives the bar glyph.
- **Actions**: `kdeconnect-cli -d <id>` one-shots for `--pair`, `--unpair`, `--ring`, `--ping`, `--share <path>` (files picked via `omarchy file select --multiple`), `--send-clipboard`, and `--send-sms "<msg>" --destination <number>`. Pair-request accept/reject uses `busctl --user call … acceptPairing/cancelPairing` because the CLI has no such flag.
- **Clipboard push**: `--send-clipboard`; if the Wayland clipboard read fails at implementation, fall back to `--share-text "$(wl-paste)"`. Pull-clipboard is dropped from MVP — no CLI or D-Bus receive path exists in kdeconnect 26.04.3 (ADR-0002).
- **Inbox**: `~/Phone`, configured as the share plugin's `incoming_path` in `~/.config/kdeconnect/<device-id>/config`; watched with `inotifywait -m -e close_write -e moved_to` → `notify-send`.
- **Notifications pillar**: zero widget code — `kdeconnectd` posts to `org.freedesktop.Notifications`, which the shell already owns.
- **State reduction in Model.js**: a pure `applyEvent(state, event) → state` reducer (device rows, four-state groups, pair requests, pending actions) lives in the node-runnable Model.js; Panel.qml only feeds it and renders. This is the single testing seam.
- **Runtime hygiene**: no second Quickshell process; subprocesses inherit the session environment (requires `--user` on `busctl`); actions resolve the live device at send-time, never holding live QObjects in model data (primitives-only projections, per the bluetooth plugin's segfault footgun).

## Testing Decisions

- **Seam**: `Model.js` only — pure, node-runnable, exercised with the built-in `node --test` runner (no new dependencies). QML/panel glue is verified by the manual e2e matrix, not unit tests.
- **What makes a good test**: only external behavior. Feed real captured inputs and assert observable outputs: a monitor record (or `kdeconnect-cli -l` text) in → typed event / device row / group partition out; a sequence of events → the exact device-state transitions a user would observe (reachable→offline, pairing request → pending, accept → reachable, etc.). No assertions on QML internals, process spawning, or UI.
- **Fixtures**: captured live from the paired phone via `busctl monitor` and `kdeconnect-cli -l`, frozen under a test fixtures directory — including edge shapes (pairingFailed, battery refreshed while charging, multi-device listings).
- **Prior art**: none in this repo (first test suite). The bluetooth plugin is the structural reference for Model.js style (pure functions, `module.exports`, primitives-only rows) but ships no tests; fixtures-from-the-live-daemon is the project-specific technique.

## Out of Scope

- Pull clipboard (phone→desktop) — no CLI/D-Bus path in kdeconnect 26.04.3 (ADR-0002)
- `kdeconnect-app` integration or coexistence; it is stopped and replaced
- Remote input, screen mirroring (scrcpy), media remote, run-command, mount/sftp browsing
- SMS conversation history / contact resolution — plain number + message only
- Multi-device file sharing fan-out in one action, drag-and-drop file targets
- Notification filtering/management from the panel
- Marketplace publishing, i18n, `omarchy plugin update` distribution plumbing

## Further Notes

- Environment facts that shape the build: `kdeconnect 26.04.3-1`, Quickshell 0.3.0 (no generic D-Bus module), `org.freedesktop.Notifications` owned by the shell, one paired reachable phone currently on the network.
- The source `omaconnect.md` contains three errors corrected by this spec: `kdeconnect-cli --monitor` doesn't exist, `--receive-clipboard` doesn't exist, and `omarchy debug --no-sudo --print` isn't a command (use `qs log -p "$OMARCHY_PATH/shell" --tail 100`).
- E2E verification of ring/ping/SMS actually touches the user's real phone; expect this during the test matrix.
- Phase 0 prep (inbox dir + `incoming_path`, stopping `kdeconnect-app`) happens before the plugin is wired in.
