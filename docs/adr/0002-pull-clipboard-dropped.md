# ADR-0002: Pull clipboard dropped; `kdeconnect-app` replaced

Phone-to-desktop clipboard pull has no supported path in kdeconnect 26.04.3-1: `kdeconnect-cli --receive-clipboard` does not exist and the daemon's clipboard D-Bus surface exposes only `sendClipboard`. Desktop-side clipboard receive is handled by the `kdeconnect-app` Qt tray application.

omaconnect replaces `kdeconnect-app` rather than coexisting with it, so pull clipboard is out of scope for the MVP; push clipboard (`--send-clipboard`) remains. Consequences: a full-featured desktop app is no longer required for pairing, battery, find-my-phone, file receive, or notification mirroring (all verified to work from `kdeconnectd` alone), and the trade-off is recorded so nobody re-proposes "just add pull clipboard via the app" without re-opening this decision.
