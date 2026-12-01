# Security Policy

## Supported versions

Only the **latest released version** receives security fixes. Older versions are not patched; update to the
latest release (in-app update or `brew upgrade --cask player-identity`).

| Version | Supported |
|---|---|
| Latest release (see [Releases](https://github.com/ercanatay/player-identity/releases/latest)) | Yes |
| Older releases | No |

## Reporting a vulnerability

Please **do not** open a public issue for security problems.

Report privately through GitHub's **private vulnerability reporting**:

1. Go to the repository's **Security** tab.
2. Choose **Report a vulnerability**.
3. Describe the issue, the affected version, the macOS version and steps to reproduce.

Include a `playeridentityctl --version` or the app version from *About*. If the report contains personal data
(IP addresses, CID, home paths), redact it or use the redacted diagnostics bundle from *Settings → General*.

## Verifying a release

Released builds are signed with a Developer ID certificate, notarized by Apple and stapled. Verify a download
before running it:

```sh
# Code signature (deep, strict)
codesign --verify --deep --strict --verbose=2 /Applications/PlayerIdentity.app

# Gatekeeper assessment: expect "accepted" and "source=Notarized Developer ID"
spctl -a -vv -t exec /Applications/PlayerIdentity.app

# Notarization ticket is stapled
xcrun stapler validate /Applications/PlayerIdentity.app

# Checksum of the downloaded ZIP against the published SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt
```

The Homebrew cask installs the same notarized build and its checksum is pinned in the cask.

## What the app writes

The app is read-only by default. Files it writes:

| Path | Purpose |
|---|---|
| `~/Library/Application Support/tr.ercanatay.playeridentity/profile.json` | Your record: identity, servers, notes, appeals, settings |
| `.../history.jsonl`, `.../metrics.jsonl`, `.../watch-state.json` | Event log, ping/player samples, watched-server baseline |
| `.../updates/` | Update downloads, staging, app and data backups |
| `.../*.appbak-*` | Backups made before the app changes a file |
| `config.cfg`, `userconfig.cfg` (game folder) | The `name` and `model` lines, only after you confirm **Apply** or **Remove line**; and (2.33) whatever you confirm in the config file manager (restore, apply a set). Backups are kept as `*.appbak` and as snapshots. |
| `autoexec.cfg` (game folder) | Only from the config file manager, after a difference preview and your confirmation; no other game file is ever written. |
| `.../cfg-snapshots/`, `.../cfg-sets.json` | Config backups (device specific) and config sets (synced between your Macs) |
| `.../owner-metrics.jsonl`, `.../owner-incidents.jsonl`, `.../owner-gaps.jsonl` | (2.34) Owner mode: 5-minute summaries, outages and "no measurement" stretches of the servers you marked "My server" (90 days; in the full backup, not in the sync folder). No player address, CID or identity. |
| `<sync folder>/status-snapshot.json` | (2.35) Only when a sync folder is chosen: the servers with their last decision and CID, active waits, last owner outages, last quality result, for the iPhone companion. No raw identity, no address of yours, no notes, no paths. Written atomically, at most every 30 s |
| `status.html`, `status.json` | Only when you export a status page: one self-contained file, no external requests, no player address, CID or identity; you host it yourself |
| Diagnostics ZIP | Only when you ask for it; IPs and the home path are redacted |

Writes to game files are refused while the game is running; each one takes a snapshot and a `*.appbak` copy first and replaces the file atomically. The game's own `config.cfg.bak` is never touched.

**iPhone companion (Companion 1.0):** it only *reads* `status-snapshot.json` from the folder you pick (a security-scoped bookmark) and never writes into that folder. It writes only its own preferences (the bookmark and the notification baseline) and a copy of the last snapshot in its own App Group container for the widget. It never checks a ban, never changes an identity and sends no telemetry.

## Network access

| Purpose | Destination |
|---|---|
| Public IP lookup | `api.ipify.org`, fallback `ifconfig.me` (HTTPS) |
| Release feed | `api.github.com` (HTTPS) |
| Ban and server checks | The servers you add, over UDP, rate-limited |
| Hostname resolution | System DNS resolver |
| Owner mode (optional) | A2S_INFO (UDP) to the servers you marked "My server", about once a minute, only while the menu bar mode is on; the "is my own internet up" check uses `api.ipify.org` (HTTPS) and runs only when an outage is about to be announced |
| Discord report (optional) | Only a webhook **you** saved for a server (`discord.com` family, HTTPS), only when you press Send; the URL lives in the Keychain only |
| iPhone companion: Live Query | A2S_INFO (UDP) from the phone to the one server you opened, only when you press **Live Query** (one attempt, 3 s); the companion makes no HTTP request at all |

The app sends no telemetry and does not upload your record, notes or history anywhere.

## Update verification chain

In-app updates only install a build that passes every step; any failure aborts and deletes the download:

1. Download over **HTTPS** only from the GitHub release feed.
2. Check the asset **size**.
3. Compare the **SHA-256** with the entry in `SHA256SUMS.txt`.
4. Unzip, then run `codesign --verify --deep --strict`.
5. Check the **TeamIdentifier** and the **bundle identifier**.
6. Check that the **version** equals the release being installed.

The current app is moved to `updates/backup/` before replacement, the quarantine attribute is cleared, and the
app rolls back automatically if the install fails. Automatic install never happens without your action;
automatic download is opt-in.

## Scope

In scope: the macOS app, `playeridentityctl`, the update mechanism, the Homebrew cask and release workflow.
Out of scope: Xash3D FWGS itself and game servers, which are third-party software.
