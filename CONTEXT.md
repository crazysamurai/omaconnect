# omaconnect

An Omarchy shell plugin that manages an Android phone KDE-Connect-style: a bar widget and panel that pair devices, show battery, ring/ping, share files, push the clipboard, send SMS, and mirror phone notifications — talking to `kdeconnectd` through subprocesses.

## Language

### Devices

**device**:
A KDE Connect peer on the network. A phone is a device whose `type` is `phone`; the model does not assume only phones exist.
_Avoid_: peer, machine, node

**reachable**:
A paired device currently on the network and reachable.
_Avoid_: connected, online

**offline**:
A paired device not currently reachable.
_Avoid_: disconnected, out-of-range

**pending**:
A device with a pairing request awaiting accept or reject.
_Avoid_: pairing, unverified

**discovered**:
An unpaired device seen on the network.
_Avoid_: available, found

**primary device**:
The first reachable phone; it drives the bar widget's glyph and battery display.
_Avoid_: main phone, active device

### Features

**pillar**:
One of the six feature groups the plugin provides: pairing and battery, find-my-phone and ping, file sharing, clipboard push, SMS, and phone notifications.
_Avoid_: feature, module, capability

**pairing request**:
A phone-initiated request to pair, surfaced as an accept/reject banner in the panel.
_Avoid_: auth request, handshake

**inbox**:
The `~/Phone` directory kdeconnect's share plugin receives phone files into, watched for incoming files.
_Avoid_: received folder, drop zone

### Plumbing

**monitor**:
The long-running D-Bus signal stream (`busctl --user monitor`) that substitutes for the nonexistent `kdeconnect-cli --monitor` and feeds live device events.
_Avoid_: event stream, watcher

**poll**:
The periodic `kdeconnect-cli --list-devices` fetch that serves as truth and recovery when the monitor misses events.
_Avoid_: refresh, heartbeat
