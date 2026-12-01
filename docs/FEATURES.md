<p align="center">
  <img src="screenshots/app-icon.png" alt="Cybokron Player Identity app icon" width="96">
</p>

# Cybokron Player Identity — Feature Reference
A complete, behaviour-level description of **Cybokron Player Identity**, a native SwiftUI utility for **Xash3D FWGS / GoldSrc** players on macOS. It shows the identity the game client really uses, derives the per-server **CID** that servers see and ban by, checks IP and CID bans, and helps you act on the result.

> **Documentation version:** written for app **v2.23.0** (1006 automated tests), against behaviour specification **v5.0** ([`spec.md`](spec.md), Turkish, sanitized public copy). Where this document and the spec differ, the spec and the code win. Example hosts use reserved documentation addresses (`192.0.2.x`, `198.51.100.x`, `example.test`).

![Main window — light](screenshots/main-light.png)

## At a glance
| Item | Detail |
|---|---|
| **Platform** | macOS 14 or newer; Swift 6, SwiftUI, no third-party runtime dependencies |
| **Game** | Xash3D FWGS (`/Applications/Xash3D-FWGS.app`) with a `valve` or `gearbox` data folder |
| **Data source** | Read-only access to the engine's `.xash_id` files and `config.cfg` / `userconfig.cfg`; public IP from `api.ipify.org` (fallback `ifconfig.me`); server answers over UDP |
| **Write behaviour** | Read-only by default. Two exceptions: the `name` and `model` lines of `config.cfg` / `userconfig.cfg` (**Apply** / **Remove line**), and the **config file manager** (2.33), which may write only `config.cfg`, `userconfig.cfg` and `autoexec.cfg` of the game folder. Every write is previewed and confirmed, backed up first (snapshot + `*.appbak`), atomic, and refused while the game runs. Everything else lives in the app's own folder |
| **Languages** | 26 languages (1329 localization keys per language) shown with native names, `en` fallback for missing keys, RTL support, switchable at runtime |
| **Distribution** | Developer ID signed, Apple-notarized, stapled ZIP on GitHub Releases with `SHA256SUMS.txt`; Homebrew cask `ercanatay/tap/player-identity` |
| **Automation** | `playeridentityctl` CLI, `playeridentity://` URL scheme, three Shortcuts/Siri actions; menu-bar quick actions, profile switcher and ban-list templates in the UI |
| **Tests** | 1006 unit tests in the main scheme (temporary fixtures, fake HTTP/UDP/command runners, no network) |
| **Sandbox** | Not sandboxed (needs the game folder and self-update in `/Applications`); hardened runtime enabled |
| **Telemetry** | None |
| **License** | MIT |

## How the identity works
### The `.xash_id` file
Xash3D stores a 16-character hexadecimal value (`0-9a-fA-F`; surrounding whitespace and line ends are tolerated, any other length or character is invalid) in a file and XORs it with a fixed mask. The app reads candidate files in the engine's priority order and uses the first **readable and valid** one:

1. `~/.config/.xash_id`
2. `~/.local/.xash_id`
3. `~/.xash_id`
4. `<data root>/<gamedir>/.xash_id`

The **raw identity** (a 64-bit number, shown as 16 uppercase hex characters) is `file value XOR mask`:

| Source | Mask |
|---|---|
| Any of the three home-folder files | `0x10331C2DCE4C91DB` |
| The per-gamedir file | `0x7FFC48FBAC1711F1` |

If no file is readable and valid, the status turns **red** (identity missing/invalid).

### Shared identity on macOS
The Xash3D build shipped for macOS has no hardware serial source, so the raw identity collapses to `0000000000000000` and the `.xash_id` files contain only the mask. In practice **every macOS client derives the same CID for a given server**. The app detects a raw identity of zero and shows a permanent, non-critical **shared identity** warning (orange) instead of pretending the identity is unique.

### macOS hardware identity card (2.24)
Newer upstream engine builds derive the identity from the Mac's hardware. The **macOS Hardware Identity** card checks, read-only, whether the installed engine (`/Applications/Xash3D-FWGS.app` or the one chosen in Settings → Data → Engine app) shows static indicators of that support (evidence K1–K4: IOKit and CoreFoundation links, IORegistry access, the `IOPlatformSerialNumber` string) and combines them with the raw identity state. Indicators are not a proof of uniqueness; the card never claims that the identity is unique.

| Engine indicators | Raw identity | Card | Action |
|---|---|---|---|
| yes | non-zero | Indicators found (uniqueness not directly verified) | — |
| no | non-zero | Uncertain (no static hardware-identity verification) | **Download Compatible Engine** suggested |
| yes | zero / missing | Uncertain | **Regenerate Identity** (opens the engine while it is closed; quit it, then Refresh) |
| no | zero / missing | Not supported | **Download Compatible Engine** (official release page only) |
| unknown | any | Uncertain (engine not found / package not verifiable) | check the engine path and permissions |
| any | unreadable | Uncertain (identity file cannot be accessed) | check the file permissions |

While the engine is running, or when its process state cannot be verified, the card checks nothing (no scan, no hash, no identity read) and asks you to quit the engine and press Refresh. The app never writes or deletes `.xash_id`, never downloads or changes the engine and never shows the raw identity or the full CID (only a masked CID). There is no random identity change: the same Mac recreates the same identity.

### Install Compatible Engine (2.25)
When the card says **Not supported** (no engine indicators, identity zero or missing, engine closed), **Install Compatible Engine** installs the official Xash3D-FWGS `continuous` build (Apple Silicon only) over the engine:

1. Only the release API is read first; the confirmation shows the source, commit, asset and size, the engine path, the files that change (the engine app and the 2 game libraries of the active game folder; `.xash_id` files are only backed up), the backup location and the current masked CID.
2. **The CID may change.** The confirmation says: "This update may create a new identity (CID). A ban or account record on a server may not match the new identity." Nothing is downloaded or written until you accept it.
3. Download (size and SHA-256 from the release API), safe extraction, signature check, pre-flight, full backup, atomic swap; any failure after the swap is rolled back and verified against the backup. Cancel works only while downloading or extracting.
4. The app never opens the engine by itself: open it once (Open Engine), quit it at the main menu, press Refresh. Until the identity is verified (global and game folder identity non-zero and equal) the card says *Installed, verifying*, never *supported*. A changed identity is shown as "before → after" (masked).

If macOS blocks the first launch of the ad-hoc signed engine: System Settings → Privacy & Security → "Open Anyway" (for this app only); the app never bypasses Gatekeeper (behaviour on a clean account not measured). Intel Macs keep the release page only. Settings → Data → Engine backups lists the backups (newest 3 kept); older ones are deleted only after a confirmation. CLI: `playeridentityctl engine status`, `engine install-compatible [--yes]`, `engine backups [delete --confirm <code>]`.

### GoldSrc 48 servers (2.26)
The app tells GoldSrc protocol 48 servers (HLDS/ReHLDS, e.g. Example Server) from Source/Xash protocol 49 servers by their A2S_INFO reply:

- **Protocol:** a legacy `0x6D` reply with the GoldSrc protocol byte, or a `0x49` reply with protocol byte 48, is `goldsrc48` (when both arrive, the legacy reply is kept); a `0x49` reply with protocol byte 49 is `source49`; an empty, truncated, unrecognised or inconsistent reply is `unknown` (never a guess). Older records without the field read as `unknown`. Only `source49` servers get the CID test (connect 49); `goldsrc48` and `unknown` never get a CID.
- **CID:** on a `goldsrc48` server no CID is computed, shown or copied: the server row says **N/A** ("CID is not used on this server"), the menu bar has no CID to copy and an old saved CID of that server is removed by the next successful refresh that gets the GoldSrc reply (a failed refresh removes nothing). `source49` keeps the existing CID; `unknown` follows the existing behaviour.
- **Join game:** `goldsrc48` starts the engine with `open --env XASH3D_BASEDIR=<data root> … -dev 1 -log +connect <host>:<port> gs` (the engine writes its console to `<data root>/engine.log`); `source49` and `unknown` with `+connect <host>:<port>`. The newest A2S result decides; a later failed query does not undo a known GoldSrc result.
- **Ban status:** a GoldSrc 48 server is never shown as "No block". The automatic check (no connect 49, no CID) gives **GoldSrc: unverified**. After you leave the game, Refresh reads the last GoldSrc connect block of `engine.log` (read-only): only a block for this server's address, from the last 24 hours and not older than this session's last Join Game counts. "Server issued disconnect. Reason: You have been banned from this server." makes the row **Server ban**; another server's or an older block is ignored.
- **Diagnosis:** a GoldSrc 48 server never receives the real CID (a server claiming Source 49 first gets a CID-less capability probe with the all-zero placeholder CID; "older protocol ( 48 )" ends it there); after the GoldSrc challenge the app sends one GoldSrc connect 48 probe (null ticket, random CD key, only your player name; no identity, no CID) — **only when you start the diagnosis** (the Diagnose button, the menu bar or `playeridentityctl diagnose … --confirm`), never automatically or periodically. Verdicts: **banned** (a ban text in the probe's answer or in the engine log) or **ban status could not be verified** (silence, a ping, a refusal for another reason or an accepted null-ticket probe never mean "no ban"). The card shows "CID is not used on this server", the probe's answer and its limit, the engine log evidence, a request text for the server administrator and the `gs` join path. The app never says whether a ban is an account, SteamID or IP ban and never claims to lift it.

### The CID
The value a server sees is not the raw identity. It is derived per server:

```text
CID = lowerHex( MD5( littleEndian64(rawIdentity) || serverIPBytes ) )
```

- IPv4 address → 4 bytes; IPv6 address → 16 bytes.
- The special "local machine" row (no address) hashes only the 8 identity bytes.
- The result is always **32 lowercase hexadecimal characters**.

Because the server address is part of the hash, the **same player has a different CID on every server**. The CID is therefore *server specific*: a CID ban on one server says nothing about another, and the CID shown for a hostname server is computed from the **resolved IP**, not the name.

Reference vectors (raw identity = 0, checked by unit tests):

| Server address | CID |
|---|---|
| `127.0.0.1` | `e3f650e2c5f1293838ba8e934ba3b796` |
| Local machine (no IP bytes) | `7dea362b3fac8e00956a4952a3d4f474` |

### When the CID is recomputed
CIDs are recalculated immediately, without any network request, whenever an input changes: the server's host or port, the selected gamedir, or the data root. A hostname is resolved with the system resolver (`getaddrinfo`, first IPv4, otherwise first IPv6) and cached for **five minutes**; the resolved address is shown next to the server and used both for the CID and for the ban check. A hostname that does not resolve marks only that row as invalid and does not change the overall status.

### The identity fields
| Field | Meaning |
|---|---|
| **Identity source** | The file the raw identity was read from (home path shortened, full path in a tooltip) |
| **Gamedir** | The game folder inside the data root (`valve`, `gearbox`, …). Auto-discovered among first-level folders containing `.xash_id` or `config.cfg`; `valve` is the default if present |
| **Data root** | The folder the game data is read from, normally `~/Library/Application Support/Xash3D FWGS`. Changeable in Settings; the app never writes there except the `name`/`model` edits described below |

The record the app saves (`profile.json`) stores the last observed identity, so it can report **identityChanged** if the raw identity differs on a later check.

## Main window
![Main window — dark](screenshots/main-dark.png)

The window has a minimum size of 720×520 and follows the system light/dark appearance.

### Toolbar
- **Status** — one overall colour plus text: green (everything passed and matches the saved record), orange (something differs or cannot be verified), red (critical failure: identity missing/invalid, no public IP, corrupt record, a ban). Clicking it opens **What should I do?** with every current suggestion and a copy button.
- **Unsaved badge** — shown when there are unsaved changes (hidden in the narrowest toolbar layout); extra reasons are summarised as "· +N more".
- **Last check** — time of the most recent refresh (`HH:mm:ss`).
- **Refresh (⌘R)** and **Save (⌘S)**.
- While servers are being checked, the toolbar reads "Checking N servers…". The toolbar switches to a compact layout when horizontal space runs out, and the title flexes.
- **History (⌘Y)**, the **Ban Matrix** window and **Settings** are reachable from the app's menus and toolbar.
- **Share card** — the 1200×630 PNG is created from a server row's menu (see [Server management](#server-management)). Besides the server, CID, player and date it shows **STATUS** (Banned / Not banned / Could not be verified / Not checked) and **BAN TYPE** (IP ban / IP range ban / CID ban / Server connection ban (type unknown) / Could not be determined / —) from the row's last ban check; red and orange values always carry a symbol. A GoldSrc 48 card has no CID row and its QR carries only `sunucu`, `adres`, `durum`, `ban` and `surum=goldsrc48` (no CID, raw ID, serial, ticket or password); Source 49 cards keep the CID row and the CID QR.

Quitting or closing with unsaved changes asks for confirmation.

### Update banner
When a newer stable release exists, a banner shows "New version X.Y.Z" with **Install**, **Release notes** and **Ignore**. Install always asks for confirmation first and states the reason when installation is blocked (for example while a restore is running). See [Updates](#updates).

### Profile card
| Row | Content |
|---|---|
| **Player name** | Dropdown with recent names plus "New name…" |
| **Player model** | Dropdown of installed models (with thumbnails) plus manual entry |
| **Raw identity** | Monospace, with the shared-identity warning when zero |
| **Identity source** | File path, "Show in Finder" |
| **Gamedir** | Picker of discovered gamedirs |
| **Data root** | Current folder with **Choose Folder…** |
| **Apply (⌘⏎)** | Writes name/model after a diff preview; an "unsaved/pending changes" counter shows how many edits are not applied |

Empty and error states ("No identity found", "Couldn't read identity") offer **Scan Again**. Details of editing are in [Name and model editor](#name-and-model-editor).

### Network card
![Settings — general](screenshots/settings-general-light.png)

| Row | Content |
|---|---|
| **Public IP** | Large and copyable; looked up via `https://api.ipify.org?format=json` (8 s timeout) with `https://ifconfig.me/ip` as fallback. If both fail the status is red |
| **Range** | The `/24` and `/16` of the public IP (IPv6: `/64` and `/48`), e.g. `Range: 198.51.100.0/24 · 198.51.0.0/16` |
| **Local IPs / Interfaces** | Every non-loopback, non-link-local interface address with its name (`en0 · 192.0.2.10`), IPv4 first; active/inactive state and kind (physical, tunnel, bridge) |
| **VPN / Egress** | "VPN active" when a `utun*` interface exists **and** the default route uses it. Because NAT gives one egress IP, the card shows a single "Egress: IP · interface" line; with a VPN active it warns that **the ban result belongs to the VPN exit** |

Ban checks are always made from the egress IP.

### Servers table
| Column | Content |
|---|---|
| Status icon, label, `host:port` | Row identity; the resolved IP is shown for hostnames |
| **CID** | Monospace; click to copy with a "Copied" confirmation |
| **Map · Players · Ping** | From the A2S_INFO reply, e.g. `de_dust2 · 9/26 · 42 ms`; hidden if the server did not answer |
| **Ban status** | Icon + text (never colour alone); last check time in a tooltip |

- **Grouping:** by group (sorted sections, ungrouped servers under "Other"/last) or "No grouping".
- **Search:** "Filter servers" field, focused with ⌘F.
- **Filters:** *Banned*, *Favorites*, *Watched* chips plus a filter-options menu ("Show only", "Group by", "Hide unresolved hosts", "Clear Filters"). Filters combine.
- A row menu offers more actions (details, edit, favorite, watch, share card, join game, Fix, delete). When ban checks are disabled, the table shows "Ban checks are off" with a link to Settings.

### Reasons list
Each reason has an icon, text and a one-line suggestion. Typical entries:

| Level | Examples |
|---|---|
| 🔴 Red | identity file missing or invalid, no public IP, corrupt record, IP ban, CID ban |
| 🟠 Orange | changed public IP, changed name/model, no baseline record yet, shared identity, unreachable server, ban type unverified, no local IP |
| 🟢 Green | no reasons — all critical checks passed and everything matches the saved record |

Suggestions are actions such as "renew your IP", "appeal with this text", "save a baseline".

## Server management
### Adding, editing, removing
- **Add** from the **+** menu: label, host (IPv4, IPv6, or an RFC 1123 hostname up to 253 characters) and port (default **27015**).
- **Edit** the same fields plus group, favorite, watch, notes, appeal and ban-list URL in the details sheet.
- **Remove** via the row's context menu or hover control.
- `host:port` is validated on entry; IPv6 requires brackets (`[2001:db8::1]:27015`). Ports must be 1–65535.
- Every change recalculates status immediately and marks the record **unsaved** until you press **Save (⌘S)**.

### Labels, groups, favorites, watched
- **Label** defaults to the host.
- **Group** — pick an existing group or type a new one; groups appear as sorted sections, ungrouped servers last.
- **Favorites** (★) sort first inside a section and can be filtered.
- **Watched** (🔔) servers produce [notifications](#notifications); a bell badge marks them.
- **Ordering** uses ▲/▼ inside a section and is persisted. Drag-and-drop reordering is not implemented.

### Search and filter semantics
Search matches the label/host text; the three filter chips (*banned*, *favorites*, *watched*) are cumulative with each other and with search. An empty result shows "No server matches the filter" with **Clear Filters**.

### Duplicates
A duplicate is the same host **and** port. Duplicates are flagged in the import preview, skipped by the URL scheme and refused by `servers add` in the CLI. Duplicate entries inside one pasted list are collapsed.

### Import from text or URL
**+ → Add from URL / pasted list…** accepts up to **100** entries (one per line or comma-separated):

- `host:port` (IPv4, hostname, bracketed IPv6);
- GameTracker links `https://www.gametracker.com/server_info/<host>:<port>/` (query and fragment ignored);
- `steam://connect/<host>:<port>` links.

Surrounding whitespace, `http`/`https` and a trailing `/` are tolerated; a missing port means 27015. The sheet shows a **preview**: label, host, port, "already exists" flag and invalid lines with the reason. Valid new entries are pre-selected; you can change the selection. Only confirmed entries are added (⌘V pastes, ⌘⏎ adds).

### Notes, appeals and ban-list URL
- A free-text **note** per server, up to **2,000 characters**; changes are written to the history (old → new, cut to 500 characters).
- A per-server **ban-list URL template** (`https`, with at least one of `{cid}`, `{ip}`, `{host}`, `{port}`), for example `https://panel.example.test/bans?q={cid}`. **Search in ban list** opens it in the default browser with URL-encoded values; the app never scrapes the page.

### The "unsaved" model
Edits live in memory until **Save**. New rows from imports, the URL scheme and the CLI-independent UI are marked **unsaved** ("Kaydedilmedi" in Turkish). Closing, restoring a backup or importing settings with unsaved changes prompts you; restore offers **Save first** (on by default).

## Ban checks
![Ban matrix — dark](screenshots/ban-matrix-dark.png)

For every server the app runs one UDP probe sequence per refresh and reuses the A2S_INFO reply for server details. **No spawn packet is ever sent**, so you never actually enter the game.

### The sequence
1. **A2S_INFO** — `FF FF FF FF` + `TSource Engine Query` + `00`. A `0x6D` (GoldSrc) or `0x49` (Source) reply means the server is alive; `0x41` is a challenge that the app answers once. The reply also yields name, map, players/max and ping (round-trip time). No answer within 4 s → *unreachable*; the later steps are skipped.
2. **getchallenge** — `FF FF FF FF` + `getchallenge` + `\n`. A reply body containing `banned` (case-insensitive) → **IP banned**. A `0x41` challenge → IP OK, and the challenge value is kept for step 3. No/unknown reply → *unknown*.
3. **connect 49** (only if a challenge was received) — a modern-protocol connect packet carrying the CID as `uuid` (`prot=cidtest; uuid=<cid>; …`). The check stops immediately after the handshake answer. A server whose A2S_INFO reply is GoldSrc 48 gets neither this packet nor a CID; its result is *GoldSrc: unverified* until the engine log shows the server's answer (2.26).

### Result matrix
| Result | Meaning | Shown as |
|---|---|---|
| `clear` | IP OK and CID OK (`client_connect`, `0x42`) | 🟢 No block |
| `banned` (IP) | `getchallenge` reply says banned | 🔴 IP ban |
| `cidBanned` | `errormsg` / `disconnect` / `0x39` reply to connect 49 mentioning a ban | 🔴 CID ban |
| `rangeBanned` | After an IP change the same `/16` (IPv6 `/48`) is still IP-banned | 🔴 IP range ban |
| `unverified` | Server rejected the client with a ban-like answer but the type is unknown (plugin/SQL ban possible) | ⚪ Ban type unverified, raw reply shown |
| `notApplicable` | A server of unknown protocol rejects the modern connect ("older protocol") — CID cannot be tested | ⚪ CID check not applicable (counts as no CID block when IP is OK) |
| `goldSrcUnverified` | GoldSrc 48 server (2.26): no connect 49, no CID; a null-ticket check cannot prove "no ban" | 🟠 GoldSrc: unverified |
| `goldSrcBanned` | GoldSrc 48 server: the engine log of the last GoldSrc connection to it says the server banned it | 🔴 Server ban |
| `error` / unreachable | No A2S answer in 4 s | ⚪ Unreachable (orange overall, not critical) |
| `error` / DNS | Hostname does not resolve | Row shown as invalid host; overall status unaffected |
| `unknown` | Reply missing or unrecognised | ⚪ Undetermined |

Any `banned` result turns the overall status **red** and adds a reason; unreachable/unknown makes it **orange**.

### Range detection
The app compares the old and new public IP after a Fix attempt: if the IP changed but the **same `/16`** is still banned, it reports a **range ban** and no longer suggests renewing the IP. A different `/16` that is still banned keeps the generic "still banned" message with an extra hint that a CID or plugin ban is possible. A `/24` match with a different `/16` is not a range ban.

### CID ban and "ban type unverified"
`cidBanned` is an engine-level CID/uuid ban proven by the `connect 49` reply. "Ban type unverified" means the server refused but the evidence does not identify the system (engine IP, engine CID or plugin/SQL such as AMXX/AMXBans); the raw reply text is displayed so the admin can classify it.

### Checks off
**Settings → General → Ban checks → "Check ban status automatically"** (on by default). While off, **no ban packets are sent**, the Ban column shows "Checks off" and Fix reports that no recheck was made. (Xash3D running does not disable checks; it only blocks config writes and triggers a confirmation before *Join game*.)

### Network cost and limits
- 4 s timeout per step, 12 s maximum per server, **one attempt per server per refresh**, at least **10 s** between two checks of the same server, no automatic retries.
- All checks are cancellable together with the refresh.
- The CLI uses the same limits; `ban --timeout` changes the per-step timeout.

## Acting on a ban
**No client can remove a server-side ban.** Fix is honest about this and never claims "solved" without proof. It is visible only for IP-banned, CID-banned and unreachable rows.

### IP ban flow
1. **Confirmation page**: current public IP, what will be done, expected downtime (5–20 s), a risk note, **Start / Cancel**.
2. The old IP (A) is stored. The primary interface is the default route's interface.
3. **Network renewal** with a fixed allowlist of commands: Wi-Fi is switched off for 3 s and on again; Ethernet gets a DHCP lease renewal (one-time macOS administrator prompt — the app never sees the password). Cancelling the prompt is distinguished from a prompt failure.
4. The app waits up to **45 s** for the network (public IP polled every 3 s).
5. New IP (B):
   - A ≠ B → the ban check runs again: clear → "Solved: IP changed (A → B), ban lifted"; still banned → "range/plugin possible"; same `/16` → **range ban**.
   - A = B → "IP did not change", with the next steps: open the router page (`http://<gateway>`) for a PPPoE/WAN reconnect, use a VPN, try again after a few hours (time-limited ban).
6. The interface is always left enabled (a failed flow still tries the `on` command). One Fix runs at a time, with a lock, and it is cancellable.

An ISP static IP, CGNAT or a router that keeps its PPPoE session can leave the IP unchanged; the app reports exactly what happened. Ban duration and subnet are not readable remotely.

### CID ban flow
Nothing can be fixed locally. The sheet explains this and offers **Copy unban message**, **Open server page**, **Check again**.

### Unreachable flow
No network command is run; only **Check again** and **Open server page**.

### The unban/appeal message
The generated text contains the filled-in server name and `host:port`, check time (local and UTC), player name, **CID (32 hex)**, egress IP, gamedir, the raw server reply, the **kind of check** (`engine IP (getchallenge)`, `engine CID (connect 49)` or "unknown, may be plugin/SQL"), a suspected range line when applicable (`Possible range ban: 198.51.0.0/16 (old IP: A, new IP: B)`), a request for the ban expiry and reason, and an **admin checklist**:

1. find the entry with `listid` and `listip`;
2. engine ID ban: `removeid <id>` + `writeid`;
3. engine IP ban: `removeip <ip>` + `writeip`;
4. AMXX: `amx_unban <ip>` (IP only) or the ban-manager menu;
5. SQL/AMXBans: delete from the panel/database;
6. check `sv_filterban`;
7. restart, verify with `listid`/`listip`, invite the player to reconnect.

Three independent systems can ban a player (engine ID, engine IP, plugin/SQL); clearing one does not clear the others, and without `writeid`/`writeip` the ban returns after a map change or restart.

### Appeal tracking
Each server can hold one **appeal**: channel (Discord, Telegram, forum, e-mail, other), status (`sent → answered → accepted / rejected`), sent date, follow-up date and a summary. Status changes build a timeline of up to 20 events, and the follow-up date can be postponed by **+1 day** or **+3 days**. When the follow-up date passes, **one** notification is produced (it respects notification settings and quiet hours and is not repeated). Saving an appeal writes an `appeal` history event.

### Server page and check again
The server page opens `https://www.gametracker.com/server_info/<host>:<port>/` ("Contact the admin"); the app never scrapes it. **Check again** re-runs only that server's check, subject to the 10 s limit. There is no Discord or webhook integration.

## Name and model editor
![Server notifications and details](screenshots/server-notifications-light.png)

*(The screenshot shows a server's detail sheet with its notification section.)*

### Effective value and sources
The game executes `config.cfg` first and `userconfig.cfg` afterwards, so a `name`/`model` line in `userconfig.cfg` **wins**. The app always shows the effective value and its source ("config.cfg" or "userconfig.cfg (overrides config.cfg)"). Within a file the **last** occurrence of a key wins, quotes are removed and inner spaces kept. A missing key is an orange warning, not an error.

### Removing an override
When `userconfig.cfg` overrides the value, a warning explains that in-game changes will not stick and offers **Remove line**: the file is backed up to `userconfig.cfg.appbak-<stamp>`, only that key is commented out, and a `configOverrideRemoved` history event is written. This is refused while the game is running.

### Apply
1. Press **Apply (⌘⏎)**. If nothing changes, Apply is disabled.
2. A **diff preview** lists each file with line numbers and `-`/`+` lines. Nothing is written until you confirm; cancelling changes nothing.
3. Writes are byte-preserving: only the target keys change, LF/CRLF endings are kept, all occurrences are updated, missing keys are appended, and the write is atomic. One rolling `*.appbak` is kept per file; the game's own `config.cfg.bak` is never touched.

### Game running lock
Apply and Remove line are **refused while Xash3D is running** (a process whose name starts with `xash3d`), because the engine rewrites `config.cfg` on exit and would undo the edit.

### Validation
Names and models are validated before writing. **Name:** 1–31 characters (trimmed) and at most 31 UTF-8 bytes; `"`, `\`, line breaks and control characters are rejected. **Model:** 1–32 characters from `A-Z a-z 0-9 _ -` only (no spaces or quotes). An invalid value shows an inline error and Apply stays disabled.

### Model previews
The dropdown merges model folder names from `<gamedir>/models/player/`, `<data root>/valve_downloads/models/player/` and `<data root>/<gamedir>_downloads/models/player/`, de-duplicated and sorted; the current value is always kept. Rows and the card show a thumbnail from the model's own BMP (case-insensitive extension) for both `valve` and `gearbox` models, with the file path as a tooltip, or a person icon when no preview exists. A note reminds you that **some servers force a model server-side**, so your choice may not be visible there.

## History
![History — dark](screenshots/history-dark.png)

`history.jsonl` is an append-only log of meaningful **transitions** (the same state is not written twice). The History window (⌘Y) lists newest first.

### Event types
| `kind` | When |
|---|---|
| `refresh` | Overall status changed after a refresh |
| `ipChanged` | Public IP differs from the stored one |
| `banAppeared` / `banLifted` | A server's ban status changed (type included) |
| `identityChanged` / `nameChanged` / `modelChanged` | Observed identity, name or model changed |
| `apply` | Name/model written by Apply |
| `fixAttempt` | A Fix run finished (result, range ban, failure) |
| `appUpdateAvailable` | A newer release was found |
| `appeal` | An appeal was saved (`old`/`new` = status, `note` = channel) |
| `note` | A server note changed |
| `watchBanAppeared` / `watchBanLifted` | Ban transition on a watched server |
| `watchOffline` / `watchOnline` | Watched server became unreachable / came back |
| `watchMapChanged` | Watched server changed map (old → new) |
| `configOverrideRemoved` | The `userconfig.cfg` override line was commented out |

### Fields
Each line is `{ts, kind, serverID?, host?, old?, new?, note?}` with ISO-8601 timestamps. Unreadable lines are skipped on load.

### Filters and display
Filter by **Type** and **Server**; rows show icon + label, server, relative time (full time in a tooltip) and details. Empty history ("No entries yet") and filter-without-match states have separate messages.

### Export
- **JSON** — the entries as pretty-printed JSON with the field names above.
- **Markdown** — one table whose columns are `ts | kind | serverID | host | old | new | note`, with `|` and newlines escaped.

### Write serialization
History writes are serialized: loading, appending and compacting run on one queue, so a refresh cannot drop rows.

### Retention
The newest **5,000** entries or **90 days**, whichever limit is hit first.

## Metrics
![Metrics — light](screenshots/metrics-light.png)

### Sampling
Every ban check appends one sample to `metrics.jsonl`: `{ts, serverID, host, online, ping, players, maxPlayers, map}`. The app, the Fix flow and the CLI all feed it (deduplicated per server per second); `playeridentityctl ban --no-metrics` opts out.

### Charts
The server details show **Swift Charts** graphs for ping (ms) and player count over the last 24 hours, with **offline gaps** shaded and a header with the **24-hour uptime** percentage (`online samples / total samples`). Charts read their summary for VoiceOver ("N points, lowest …, highest …"). Data can be exported as JSON or CSV.

### Retention and states
30 days and at most 5,000 samples per server, pruned automatically. With no data in the last 24 hours the card shows "No data in the last 24 hours." A failing `metrics.jsonl` write is surfaced as a status line instead of being silent.

## Ban matrix
### Columns
A dedicated window lists every server against **Server**, **Address**, **IP ban**, **CID ban**, **Range** and **Last check**. Cells show icon + text: *Banned*, *Clear*, *Unknown*, *Not applicable*, or "—" when never checked or unreachable. "Ban type unverified" rows are marked separately.

### Order and counters
Banned rows sort first, then unverified, unknown/unreachable, clear, not yet checked; equal ranks keep list order. A summary line reads "N servers · M banned".

### Export
**Export CSV…** writes an RFC 4180 file (commas, quotes and line breaks escaped); **Copy** places the same table on the clipboard.

### Narrow windows
Columns are prioritised and truncated text gets a tooltip. With no servers: "No servers yet."

## Notifications
![Server notifications](screenshots/server-notifications-light.png)

### Permission and channel
Notifications use macOS Notification Center (`UNUserNotificationCenter`). Permission is requested only just before the first notification. If macOS denies it, Settings shows a warning and appeal reminders wait until it is granted. A notification counts as "delivered" only if sending actually succeeded; failed sends do not enter the de-duplication list.

### Event types
| Event | Notified when |
|---|---|
| Ban appeared / lifted | Any server (IP or CID, type in the text) |
| IP changed, identity changed, Fix result | Application-level transitions |
| Watched server offline / back online / map changed | Only for servers with the 🔔 switch |
| Appeal follow-up due | Once per appeal |

"Back online" is notified only after at least **10 minutes** offline; identical transitions are de-duplicated within 10 minutes.

### Global switches and quiet hours
**Settings → General → Notifications**: a master switch plus *Ban changes*, *Offline/online changes* and *Map changes* (all on by default). **Quiet hours** (default 23:00–08:00) suppress notifications; the window may **cross midnight**, and start = end means an empty window. History entries are **still written** during quiet hours or when notifications are muted.

### Per-server overrides
The server details have a **Notifications** section (stored as an optional `notifications` object; "inherit" is the default):

| Setting | Values | Effect |
|---|---|---|
| Mode | `inherit` / `all` / `bansOnly` / `off` | *all* ignores category switches; *bansOnly* keeps ban appeared/lifted; *off* silences the server. The master switch is never overridden |
| Ping threshold (ms) | empty/0 = off, 1–5000 | "Back online" and "map changed" are notified only while ping ≤ threshold |
| Minimum players | empty/0 = off, 1–256 | The same two events need at least this many players |
| Quiet hours | inherit / apply to this server / don't apply | *Apply* uses the general window even if quiet hours are off; *Don't apply* lets this server through |

- Thresholds hold back **only** online and map events of watched servers; ban and unreachable notifications are never held back. A threshold that cannot be evaluated (no ping/player count in the reply) holds the event back.
- An event below a threshold is **written to the history but not notified**.
- Mode and quiet-hours overrides also apply to ban notifications of unwatched servers; Fix results and appeal reminders follow the general settings only.
- Invalid thresholds (letters, signs, decimals, too large) are rejected in the sheet and OK stays disabled; a hand-edited record with unknown values falls back to *inherit* / 0.

### Baseline behaviour
The **first check only records the baseline** (`watch-state.json`) — it never notifies. There is **no background checking when the menu-bar mode is off**; the UI notes this. With the menu-bar mode on, the 30-minute loop evaluates watched servers.

## Menu bar and login
- **Show in menu bar** (default off) adds a status item with a green/orange/red icon and a menu: status text, last check time, **Refresh (⌘R)**, **Settings…**, **Show**, **Quit**. While enabled, the window can be closed without quitting and the app refreshes **every 30 minutes** (ban probes obey the normal limits). The Dock icon stays visible. The menu uses the new language on its next open.
- **Launch at login** (default off) uses `SMAppService.mainApp`. Registration errors and "waiting for approval in System Settings → General → Login Items" are shown in Settings.
- Xash3D running does not change menu-bar behaviour; it only matters for config writes and *Join game*.

## CLI reference
`playeridentityctl` ships inside the app (`Contents/Helpers`) and is linked into `PATH` by the Homebrew cask (`/opt/homebrew/bin/playeridentityctl`). Output text is English and not localized.

### Global flags
| Flag | Meaning |
|---|---|
| `--json` | Machine-readable output with a stable `schemaVersion: 1` (per command) |
| `--version` | Print the version (takes no command) |
| `--help` | Print usage |

### Exit codes
| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Usage error (or confirmation declined) |
| `2` | Network, resolution, download, validation or write error |
| `3` | `ban`: a ban was found. Data commands: not found (no data, no record, no such file/server, server already added). `update`: nothing to install |
| `4` | `update --check` only: an update is available |

### Commands
```sh
playeridentityctl cid 198.51.100.10 --json
playeridentityctl ban example.test:27015 --json
playeridentityctl ban 192.0.2.10:27015 --no-metrics --timeout 4
playeridentityctl status --json
playeridentityctl update --check --json
playeridentityctl update --install --yes --app /Applications/PlayerIdentity.app --json
playeridentityctl backup --out ~/Desktop --json
playeridentityctl restore ~/Documents/playeridentity-backup-20261112-093015.zip
playeridentityctl servers list --json
playeridentityctl servers add play.example.test:27016 --label Demo --group EU --watch
playeridentityctl servers remove 2 --yes
playeridentityctl diagnostics --out ~/Desktop
playeridentityctl diagnose 1 --json
playeridentityctl trend 1 --days 30
playeridentityctl report 1 --out -
playeridentityctl diagnose --macos-identity --json
playeridentityctl --version
```

| Command | Syntax and behaviour | Notable JSON fields |
|---|---|---|
| `cid` | `cid <ip> [--raw-id <hex>] [--json]` — derive the CID for an address (local identity unless `--raw-id`) | `host`, `rawIDSource`, `cid` |
| `ban` | `ban <host:port> [--cid <hex>] [--timeout <s>] [--no-metrics] [--json]` — the same checks as the app; appends one metrics sample unless `--no-metrics`; exit `3` if banned | `host`, `port`, `address`, `cid`, `status` |
| `status` | `status [--json]` — summary of the saved record (servers, ban states, watched count) | `version`, servers with `cid`, `ban`, `appeal`, `lastCheckedAt` |
| `update --check` | Compare the installed app (the bundle containing the CLI) with the newest stable release; exit `0` current / `4` available | `current`, `latest`, `updateAvailable`, `asset`, `sha256`, `notesURL` |
| `update --install` | Download and verify like the app does (HTTPS, size, SHA-256, signature/team/bundle/version, Gatekeeper), back up data, replace the app; **does not relaunch** | `from`, `to`, `installed`, `relaunchRequired` |
| `backup` | `backup [--out <path>] [--json]` — full backup ZIP; default `~/Documents/playeridentity-backup-<time>.zip`; a folder gets that name inside it; an existing file is never overwritten | `path`, `counts`, `files`, `skipped`, `complete` |
| `restore` | `restore <zip> [--yes] [--json]` — validates manifest/checksums/counts, writes `backups/pre-restore-<time>.zip`, puts files in place (rolled back on failure) | `backup`, `preRestoreBackup`, `keptPrevious`, `restored` |
| `servers list` | `servers list [--json]` — servers with their 1-based **index** in `profile.json` | `servers[]` (index, id, label, host, port, group, favorite, watch, order, cid, ban) |
| `servers add` | `servers add <host:port> [--label <t>] [--group <g>] [--watch] [--json]` — import-sheet rules, GameTracker/`steam://` links accepted; an existing entry is refused | `server`, `recordBackup` |
| `servers remove` | `servers remove <host:port\|index> [--yes] [--json]` — an address that appears twice must be removed by index | `removed`, `recordBackup` |
| `diagnostics` | `diagnostics [--out <path>] [--json]` — the redacted ZIP (default `~/Documents/PlayerIdentity-diagnostics-<time>.zip`); its `errors.json` is empty (the log belongs to the running app) | `path`, `files`, `redacted` |
| `diagnose` | `diagnose <host:port\|index> [--timeout <s>] [--json] [--fail-on-ban]` — connection diagnosis; adds a `history.jsonl` line; exit `0` ok, `4` ban verdict with `--fail-on-ban`, `3` not found | verdict, steps, engine log |
| `trend` | `trend <host:port\|index> [--days 7\|30\|all] [--json]` — diagnosis trend from the history | trend counts |
| `report` | `report <host:port\|index> [--days 7\|30\|all] [--unmasked] [--out <path>\|-]` — Markdown report of the last diagnosis (masked unless `--unmasked`) | — |
| `diagnose --macos-identity` | `diagnose --macos-identity [--json]` — macOS hardware identity health, read-only and offline; exit `0` supported, `1` unsupported, `2` unknown (also a rejected engine override), `3` error; `PLAYERIDENTITYCTL_ENGINE_APP` checks another `.app`. Never prints the raw identity or a full CID; never claims uniqueness | `state`, `process_state`, `static_support`, `evidence`, `raw_state`, `cid_masked`, `requested_engine_path`, `effective_engine_path`, `override_rejected`, `reject_reason`, `engine_hash_short`, `uniqueness_verified`, `app_version`, `timestamp` |

### Confirmation, backups and the running app
- `update --install`, `restore` and `servers remove` ask **y/N on a terminal**. Without a terminal (script, pipe) they refuse unless **`--yes`** is given.
- `servers add/remove` write `profile.json` (honouring the `PLAYERIDENTITYCTL_SNAPSHOT` environment variable) and keep the previous version as **`profile.json.appbak-<time>`**.
- **A running app keeps its own list** until reopened; its next Save would replace the CLI's change. The same applies after `restore`: reopen the app.
- `backup`, `restore`, `servers` and `diagnostics` never use the network.
- With a Homebrew install, `brew upgrade --cask player-identity` keeps the cask version in step after `update --install`.

## Profiles (multiple identities)
Profiles let one app instance switch between several game setups (for example two data roots or game folders).

| Field | Meaning |
|---|---|
| `id` | Stable identifier |
| `name` | Display name |
| `dataRoot` | Folder holding the engine's `.xash_id` data |
| `gamedir` | `valve` or `gearbox` folder |
| `createdAt` | Creation time |

`profile.json` stores `profiles: [Profile]` and `activeProfileID`. On first launch after the upgrade the existing single `dataRoot`/`gamedir` pair migrates into a profile named **Default**.

### Switching and managing
- A **profile picker** sits in the main toolbar; **Settings → General → Data** lists profiles with **Add**, **Rename**, **Delete** and **Make default**.
- On a switch the identity source, gamedir and data root are re-resolved and the **identity and CIDs are recomputed** (no network involved).
- The **server list is shared** by all profiles. History and metric rows are tagged with `profileID` and `profileName`; older rows without these fields remain readable and are shown as untagged.
- The switch is **blocked while the game is running** (config-write risk); a read-only notice explains why.

### Rules
| Rule | Behaviour |
|---|---|
| Minimum | At least one profile always remains |
| Deleting the active profile | Falls back to the first profile |
| Delete | Asks for confirmation; cannot be undone |
| Duplicates | A second profile with the same `dataRoot` + `gamedir` is rejected with a warning |

## Ban-list templates
The **Ban list** field of a server offers ready-made URL templates:

| Template | Intended for |
|---|---|
| SourceBans++ | SourceBans++ ban pages |
| AMXBans | AMXBans ban pages |
| HLstatsX | HLstatsX player pages |
| Generic (CID) | Any site keyed by CID |
| Generic (IP) | Any site keyed by IP |

Placeholders: `{cid}`, `{ip}`, `{host}`, `{port}`, for example:

```
https://bans.example.test/search?cid={cid}&server={host}:{port}
```

- **Validation:** `https` only, at least one placeholder, no whitespace, at most 2048 characters. An invalid pattern is not saved and an error row is shown.
- **Encoding:** substituted values are URL-encoded (a CID is hex and unchanged; hosts need it).
- **Storage:** the choice is stored **per server**; **Apply to all servers** copies it to every server.
- Existing hand-written patterns are preserved and keep working.

## URL scheme
The app registers the `playeridentity` scheme so a link on a web page, in a chat or from a terminal adds servers:

```sh
open "playeridentity://add?host=example.test&port=27015&label=Demo&group=EU&watch=1"
open "playeridentity://add?host=198.51.100.10&host=198.51.100.11:27016&host=%5B2001:db8::1%5D"
```

| Parameter | Behaviour |
|---|---|
| `host` | Required; may be repeated or comma-separated. Each value follows the import rules (`host:port`, bracketed IPv6, GameTracker and `steam://connect/` links) |
| `port` | Applies to hosts given without one; otherwise 27015 |
| `label` | Applies to every added server (default: the host) |
| `group` | An existing group keeps its spelling |
| `watch=1` | Marks every added server as watched |

- Invalid entries are ignored and reported; duplicates are skipped.
- The main window comes to the front and an alert reports how many servers were added, which were already present and which were invalid (and why).
- Added rows are **unsaved** ("Kaydedilmedi") until you press **Save**.
- Nothing is added while a restore, erase or settings import is running.

## Server browser
Finds GoldSrc servers without leaving the app (spec §70).

- **Master protocol:** queries the GoldSrc master server over UDP, paging through the address list until it ends.
- **Limits:** the query stops after **30 seconds** or **5,000 addresses**, whichever comes first; a partial list is flagged as incomplete.
- **A2S collection:** each address is enriched with A2S_INFO (name, map, players, ping, password flag); servers that do not answer are dropped from the list.
- **Filters and sorting:** filter by map, name, minimum players, password and maximum ping; sort by name, players or ping. Very long lists show the first rows with a hint to narrow the filter.
- **Actions:** add a server to your list, run a diagnosis on it or refresh a single row.
- **Cache:** addresses are cached in memory for five minutes and on disk for 24 hours.
- **Privacy:** only server addresses are stored on disk (no player data); the list is fetched from the master server only when you open or reload the browser.

## Menu bar quick actions
With **Show in menu bar** on, the menu gains identity shortcuts above the existing items:

| Item | Behaviour |
|---|---|
| Status line | Overall status plus the time of the last check |
| **Copy CID** | Copies the CID for the selected (or first) server |
| **Copy raw identity** | Copies the raw identity string |
| Server submenu | Per server: **Copy CID** and **Check again** |

- After a copy the menu shows **"Copied"** for 2 seconds.
- A clipboard failure is never swallowed: an error row stays in the menu until the next successful action, and the failure is recorded in `errors.json` with area `clipboard`.
- With the menu bar off these items do not exist; main-window behaviour is unchanged.

## Backup and restore
![Backup and restore](screenshots/backup-restore-light.png)

### What a full backup contains
A ZIP named `playeridentity-backup-YYYYMMDD-HHmmss.zip` with:

| File | Content |
|---|---|
| `manifest.json` | `schemaVersion: 1`, `appVersion`, `createdAt`, `kind` (`manual`, `auto`, `pre-restore`, `pre-update`), record date, counts (servers, history entries, metric samples, watched servers), per-file `bytes`/`lines`/`sha256`, a combined `contentSHA256`, optional `skipped` list |
| `profile.json` | The record (identity, servers, notes, appeals, settings snapshot) |
| `history.jsonl` | Event log (only decodable lines) |
| `metrics.jsonl` | Metric samples (only decodable lines) |
| `watch-state.json` | Last seen state of watched servers (if present) |

**Excluded:** game files, config backups (`*.appbak`), update downloads and app backups, logs. A file that exists but is unreadable or corrupt is left out and listed in `skipped` (`unreadable`, `corrupt`, `corrupt-lines`); the backup result then warns "N files skipped, this backup is incomplete".

### Restore
1. Choose a ZIP. The app validates the manifest and schema, and **recomputes counters and the record date from the files**; a mismatch rejects the backup.
2. A **preview** shows the record date, server count, history/metric line counts and version compatibility; a backup with missing files states that the current versions of those files will be deleted.
3. Unsaved changes are warned about with **Save first** (on by default; a failed save aborts the restore).
4. A **pre-restore backup** (`backups/pre-restore-YYYYMMDD-HHmmss.zip`) is written before anything is overwritten.
5. Files are extracted to a staging folder, parsed, and moved into place atomically. The UI reloads afterwards.

### Rollback safety
If placing files fails, the previously set-aside files are moved back first. If the rollback is complete, the error says "current data was not changed" and the staging folder is removed. If any rollback step fails, the staging folder (`.restore-<UUID>/previous`) is **kept**, the error says the restore could not be completed and gives its path. Restore and erase share a single data-operation lock; while it is held, refresh, save, install, auto-backup and data-root changes are refused. Restore is refused while an update runs, and runs in the background with progress steps.

### Automatic backups
On by default (**Settings → General → Data**): at most **one per day**, at launch, as `backups/auto-YYYYMMDD.zip`. If the content equals the newest automatic backup (combined SHA-256), nothing is written. The **5 newest** automatic backups are kept. Backups are also taken before an update install and before a restore. If an automatic backup fails, the day marker is rolled back, the error is shown in Settings and it is retried at the next launch.

## Settings import and export
### Scope and file
Export writes `playeridentity-settings-YYYYMMDD-HHmmss.json` with `{ schemaVersion: 1, appVersion, exportedAt, scope, settings, servers }`.

| Scope | Included |
|---|---|
| **Settings only** (`settingsOnly`) | Language, notification master switch, categories and quiet hours, menu bar, launch-at-login preference, update preferences, ban check, automatic-backup preference, gamedir |
| **Settings + servers** (`settingsAndServers`) | Additionally the servers: label, host, port, group, favorite, watch, note, appeal, ban-list URL |

**Never exported or imported:** ban and metric history, CID values, the identity. `dataRoot` is **excluded by default** (so another Mac is not pointed at a local folder); an opt-in switch includes it.

### Import behaviour
- The file is schema-validated: missing or unsupported version, broken JSON and wrong types are rejected; unknown fields are ignored; only JSON files are accepted (no symlinks or special paths).
- A **preview** reports how many settings and servers, conflicting servers (same `host:port`) and invalid lines.
- **Merge** (default): settings apply; matching servers are updated, local-only servers are kept, new ones are added. **Replace**: the server list is replaced after keeping the previous record as `profile.json.appbak-<time>`.
- `dataRoot` is applied only if included, and only if it is an absolute, existing directory without `..`, not `/` (compared after resolving symlinks, so `/var` ≡ `/private/var`; a leading `~` is expanded). Invalid paths are flagged in the preview and rejected again at apply time.
- **Preview equals apply:** an unusable `dataRoot` is marked **"cannot be applied"** in the preview and is *not* counted among the changes; at apply time it is not skipped silently but reported as `skippedFields: ["dataRoot"]`. A path that resolves to the current one is not a change.
- A result summary lists added/updated/skipped counts, invalid entries, data-root and launch-at-login side effects. The result leaves rows **unsaved**.
- Imports take the shared data-operation lock and are refused while a restore or erase runs.

### Reset and erase
- **Reset Settings…** restores default preferences and keeps servers, record, history, metrics, backups, data root and gamedir.
- **Erase All Data…** empties only the app's own folder (record, history, metrics, watch state, updates, `*.appbak`). Game files, the data root and preferences are untouched. An optional "Export settings first" (off by default) aborts the erase if the export fails. It is disabled while an update runs, reports leftover items by name and reloads from disk after a partial delete.

## Sync

Optional folder-based sync keeps profiles, servers, watched servers, notes and preferences in step across Macs (spec §71). No CloudKit or App Group is used.

### Format
The app reads and writes `playeridentity-sync.json` (`schemaVersion: 1`) in a folder you choose (iCloud Drive, a network disk or USB). A local ledger (`sync-state.json`) tracks what was last synced. The file is **unencrypted plain JSON**, and the interface says so.

### Merging
Records merge by **last write**; deletions propagate to the other Macs.

### Atomic writes and damaged files
The file is written atomically. If the remote file is damaged, it is kept aside as `playeridentity-sync.json.corrupt-<time>` instead of overwriting local data.

### Privacy: fields never written
Ban-list tokens, RCON passwords, CIDs, ban and metric history are **never** written to the sync file.

## RCON console

A read-only server console over RCON (spec §72). It reads the player list, the IP list and the bans with fixed commands.

- **Allowlist:** only `status`, `stats`, `listip`, `banlist` and `users` can be sent. There is no free-text input.
- **No write commands:** nothing can be banned, unbanned or changed; any other command is refused before it is sent.
- **Keychain:** the RCON password is stored only in the macOS Keychain and is never written to `profile.json`, the sync file, reports or logs.
- **Plain UDP warning:** RCON is unencrypted UDP, so the password travels over the network in the clear; the interface warns about it.
- **Limits:** output is cut at 64 KB; ban output shows only the first lines. The console is localized into all 26 languages.

## Connection diagnosis

When a server refuses a connection, the engine usually says nothing useful. **Diagnose Connection** (⌘D in the server sheet) runs the same handshake the game does, step by step, and turns the result into one plain-language verdict.

| Step | What it proves |
|---|---|
| DNS | the host name resolves to an address |
| A2S_INFO | the server answers on UDP and reports map, players and ping |
| getchallenge | the server accepts the IP / the IP is banned |
| connect 49 | the CID is accepted or banned (GoldSrc 48 servers never get it) |
| GoldSrc connect 48 | GoldSrc 48 servers only, and only for a diagnosis you start: the server accepts, bans or rejects the GoldSrc connection (with its message) |

- **Verdicts:** server offline, DNS failure, timeout, protocol mismatch, IP ban, CID ban, range ban, unverified CID, VPN conflict, checks disabled; "no ban" is only reported when steps 2–4 succeeded.
- **Engine log evidence:** the tail of `qconsole.log` (or `console.log`, 512 KB / 200 lines) is matched against known engine errors; a direct engine ban message can override the probe verdict. Files are only read, never written.
- **Shareable report:** Markdown with the verdict, the step table and the log matches; CID and IP are masked by default (unmasked only after confirmation) and the file is named `playeridentity-diagnose-<host>-<time>.md`.
- **History:** every run is recorded as a `diagnose` event; the server entry is never modified.
- **Trend:** the server sheet summarises past diagnoses over 7 days, 30 days or all time — number of runs, counts per verdict and a strip of the last 10 runs (green: no ban, red: ban, orange: inconclusive).
- **Menu bar:** every server's submenu has a *Diagnose* action; progress is shown inline and the result appears as one line (`CID ban · 1.2 s`). Ban verdicts post a single notification that respects quiet hours and per-server settings.
- **Ban matrix column:** the matrix shows a "Last 7 days" summary per server (run count and dominant verdict); it is part of CSV and copy output and hides first on narrow windows.
- **Range-ban alert:** when the verdict is `rangeBanned`, the card explains that the whole `/24`–`/16` range is blocked and that renewing the IP is not enough; the notification offers a "Copy Unban Message" action.
- **Report history:** the shared report ends with a "History (last 10 runs)" table (time, verdict, duration) and states the selected window.
- **Shortcuts:** "Diagnose Server" returns the verdict and duration; "Copy Diagnosis Report" copies the masked report. Launch the app once so macOS indexes the actions.
- **CLI:** `diagnose`, `trend` and `report` commands with `--json` (`schemaVersion: 1`) and exit codes `0/4/1/2/3` for scripting.
- **Launch with logging:** a button opens Xash3D with `-condebug` and confirms when `qconsole.log` appears.
- **Launch summary:** if a server collected two or more ban verdicts in the last 7 days, the main window opens with a summary card, dismissible for the day.
- **Spotlight:** servers are indexed in Spotlight and open the matching detail view.
- **Limits:** the app never lifts a ban; verdicts rest on server responses and the engine log, never on guesses.

## Server details, ban record and VPN guidance

- **Server details** (spec §68.1): the server page can query **A2S_PLAYER** and **A2S_RULES** on demand (never automatically) and shows the player list (name, score, time) and a searchable rules list. When `sv_password` is set, the diagnosis returns a `passwordProtected` verdict.
- **Ban record** (spec §68.2): optionally set a per-server JSON endpoint (`{cid}` / `{ip}` template, optional bearer token stored only in the Keychain). The record shows reason, admin, start and remaining time; the unban message is enriched with it and lookup errors are shown instead of hidden.
- **VPN guidance** (spec §68.3): changing the VPN cannot lift a **CID ban** (the CID derives from the server address and your identity file), but a different VPN exit can help against an **IP ban**; range bans need an exit in another range.

## Ban-expiry reminders

- **Reminders** (spec §69.1): when the ban record shows a timed ban, the app schedules a notification ten minutes before it ends and once when it ends. Quiet hours defer delivery, each server can opt out, and the same alert is never delivered twice.

## Widget

- **WidgetKit** (spec §69.2): small and medium desktop widgets show the overall status, a shortened CID and your first servers with their ban state. They read a local snapshot written by the app (no IP addresses, no network access from the widget).

## Updates
![Updates settings](screenshots/settings-updates-light.png)

### Check
The feed is the GitHub releases API (stable, non-draft, non-prerelease, semantic-version sorted). The app checks at launch (24-hour throttle), every 6 hours while running, and on demand (**Settings → Updates → Check Now** or the menu). Checks have timeouts. **Automatic download** is opt-in (off by default); **automatic install never happens**.

### Download and verification
Assets are `PlayerIdentity-<version>-macos.zip` and `SHA256SUMS.txt`. Everything below must pass, otherwise nothing is installed and the download is deleted:

1. HTTPS only (HTTP only for `127.0.0.1` in tests);
2. asset size;
3. SHA-256 from `SHA256SUMS.txt`;
4. unzip (`ditto -x -k`);
5. `codesign --verify --deep --strict`;
6. TeamIdentifier, bundle identifier (`tr.ercanatay.playeridentity`) and version equal to the release;
7. **Gatekeeper**: `spctl -a -vv -t exec` must report exit code 0, `accepted` **and** a `Notarized Developer ID` source.

**Verification details**
- `spctl` output is parsed independent of line endings (`\n` / `\r\n`) and surrounding whitespace; the *notarized* text is matched case-insensitively.
- **`rejected` is never accepted**, under any condition.
- If `spctl` itself cannot run (tool missing, restricted environment) the check falls back to `codesign --verify --deep --strict` plus TeamIdentifier, bundle identifier and version. The fallback is logged as `spctlUnavailable`, the user is told, and the CLI reports `verification: "codesign"` in its JSON (otherwise `"gatekeeper"`).

Helper processes have a 120 s limit and are terminated (then killed) on timeout or cancel.

### Update-flow data backup
Before an install the app takes a data backup. If a readable file cannot be included, the backup is marked **`partial`** and the result carries `skippedCount` plus the first 5 skipped paths (redacted) with the reason.

| Situation | Behaviour |
|---|---|
| Backup complete | Install continues |
| Backup `partial` (GUI) | A prompt says "N files could not be backed up"; the install continues **only if you confirm**. Without confirmation it is cancelled and the app is unchanged |
| Backup `partial` (CLI) | Result field `partialBackup`; without `--yes` (or a terminal `y`) the install stops with `partialBackupDeclined` |
| Cleanup | The 5-file limit is kept; `partial` backups are deleted first, before older complete ones |

### Install and rollback
A data backup is taken first (see above). The current app moves to `updates/backup/PlayerIdentity-<old>.app`, the new app is placed, quarantine is cleared, and the app relaunches. If copying or unpacking fails the backup is restored automatically; if even that fails, the backup path is shown. If `/Applications` is not writable, a one-time administrator prompt or a "move the app to Applications" hint appears.

### Downgrade
**Settings → Updates → Version history** lists the last 20 stable releases with the current one marked. **Go back to this version** is available for older releases only (the same version is disabled). The confirmation sheet names the target, warns that an older version may not read newer data and has **Back up data first** (on by default), which writes `updates/backups/data-<from>-to-<to>-<stamp>/` (`profile.json`, `history.jsonl`, exported defaults, `snapshot-info.json`); up to **10** data backups are kept. Installation uses the same verification chain (an unsigned older release is refused). On first launch after the downgrade, if the record schema is unsupported, **Restore from backup** is offered; restoring needs your confirmation. A failed relaunch is shown as a localized banner with **Relaunch**.

### Error states
Checksum, size, team, bundle, version, signature or Gatekeeper mismatch; HTTP refusal; timeout; cancel; a running restore/erase blocking install (the reason is displayed and **Install** disabled); a stale pre-downloaded file that no longer matches (deleted). Failures are also recorded in `errors.json` (area `update`).

## Diagnostics
**Settings → General → Create diagnostics bundle…** (or `playeridentityctl diagnostics`) writes a ZIP named `PlayerIdentity-diagnostics-YYYYMMDD-HHmm.zip`:

| File | Content |
|---|---|
| `app-info.json` | App, version, build, OS, architecture, language, `generatedAt`, **`errorLogStatus`** (`ok` or `writeFailed`) |
| `snapshot.redacted.json` | The record with IPs masked and the home path replaced; `{"state":"missing"}` / `corrupt` when applicable |
| `history.tail.jsonl` | Last 200 history lines, redacted |
| `metrics.tail.jsonl` | Last 500 metric lines, redacted |
| `update-state.json` | Last check, latest version/URL, ignored version, auto-check/auto-download preferences |
| `errors.json` | The persistent error log, redacted |

### Redaction
IP addresses are masked and the user's home folder path is replaced in every file, so the bundle can accompany a bug report without personal data. Bundles are created only when you ask for one.

### Persistent error log
`errors.json` (next to the record) keeps the **last 50** app errors (time, area, message), areas `update`, `backup`, `metrics`, `watch`, `login`. It is written **atomically**, held as a 50-entry ring buffer, loaded at launch, and **created as an empty array** when missing, so diagnostics always contain the file; a damaged file is ignored. Recording an error **never shows anything new to the user** — it exists for diagnostics only; a failed write is reflected in `errorLogStatus`. The CLI's package contains an empty `errors.json`.

## Connection quality and route test (2.31)
**Connection quality** (server details) measures **three layers**, each at **2 probes per second** for 15, 30 (default) or 60 seconds, with a 1000 ms timeout; a reply after the timeout is counted as lost and shown as *late*.

| Layer | Method | What it tells |
|---|---|---|
| **Local network** | ICMP echo to the default gateway (`SOCK_DGRAM`/`IPPROTO_ICMP`, no root) | Wi-Fi / modem problems; on a VPN the row says "VPN tunnel — local network not measured" |
| **Path** | ICMP echo to the server IP | The internet path; "no reply — common, not a problem" when the server blocks ICMP |
| **Server** | A2S_INFO, one temporary UDP socket per attempt; the `0x41` challenge answer is the reply and is never answered | The game server itself |

Per layer: sent, received, late, loss %, min / average / median / p95 / max, **jitter** (mean absolute difference of consecutive successful RTTs; needs ten successes), spike count (RTT above twice the median and above median + 50 ms).

| Rating | Server layer |
|---|---|
| **Good** | loss < 1 %, jitter < 10 ms, p95 < 100 ms |
| **Fair** | loss < 5 %, jitter < 25 ms, p95 < 180 ms |
| **Poor** | anything else |
| **Could not be measured** | the server never answered |

One diagnosis sentence, the first rule that fits: gateway loss ≥ 2 % or jitter ≥ 15 ms → local network (cable / closer to the router on Wi-Fi); else ICMP loss ≥ 2 % → internet path; else A2S loss ≥ 2 % → the server; ICMP blocked and A2S clean → no sentence; everything clean → "clean".

Rules: one test per server at a time and a 60 s cooldown; at most four tests at once; a test ends when the Mac goes to sleep or you cancel it. The details show a live chart (lost attempts as red lines, VoiceOver summary), the result card, **Copy** and the last five tests; the menu bar server submenu shows one summary line; **⌘T** starts or cancels. Results: `quality.jsonl` (50 per server, 90 days; a write error is shown) and a `Quality test` history event. CLI: `playeridentityctl quality <host[:port]> [--duration 15|30|60] [--no-icmp] [--json]` (exit 0 good, 10 fair, 11 poor, 3 not measurable). App Intent: *Test Connection Quality*. No URL scheme starts a test.

**Route test** runs `/usr/sbin/traceroute -n -q 3 -w 1 -m 30 <ip>` (`traceroute6` for IPv6) with `LC_ALL=C`, for **1–5 rounds** (default 3), one process per round, **120 s** in all (a cut-off result says "time limit"). A silent `*` is no answer.

| Stop | Meaning |
|---|---|
| 1st | local gateway |
| 10/8, 172.16/12, 192.168/16 | local network |
| 100.64/10 | carrier (CGNAT) |
| gray | loss on that stop only — the router ignores queries (rate limit), traffic passes |
| red | loss ≥ 5 % from this stop to the target: "Loss starts at stop N…" |
| orange | median up ≥ 40 ms over the previous stop and kept to the end |

A silent target is normal for game servers ("if the earlier stops are fine, it is not a problem"). An issue at stop 1–2 adds "your local network or modem". **Settings → General → Privacy → Show the network owner in route tests** (off by default) asks Team Cymru DNS (`origin.asn.cymru.com`) for each public stop. **Copy** masks the first two stops and every private address ("local network") unless **Show full addresses** is ticked for that copy. Results: `routes.jsonl` (20 per server, 90 days) and a `Route test` history event. CLI: `playeridentityctl route <host[:port]> [--rounds 1..5] [--asn] [--json]` (exit 0 no problem, 12 persistent loss or delay jump, 3 traceroute could not be run). Both files are part of the full backup and are not synced.

## Server comparison (2.31)
⌘-click **2–4** rows in the server list (or *Add to Comparison* in the row menu), then **Compare** (toolbar, row menu, **⌥⌘C**); with 1 or more than 4 rows it is disabled (*Select 2–4 servers*). The window is separate and remembers the last selection.

| Mode | Source | Values |
|---|---|---|
| **History** (default; 24 h / 7 d) | `metrics.jsonl` + `quality.jsonl` | median ping, p95 ping, online ratio, average players, busiest hour, last quality badge + date; **fewer than 10 samples → "Not enough data"** |
| **Live** (*Measure live, 30 s*) | A2S quality test, no ICMP, **1 probe per second** per server, four streams at most, §86 rules (one test per server, 60 s cooldown) | the §86.4 values; also stored in `quality.jsonl` |

Pictures: overlaid ping-over-time lines, loss % bars, and a **7-day busy-hours heat map** (hour × server, average players; a server with fewer than 50 samples is gray). **Recommendation:** score = p95 ping + 20 × loss % + (online < 95 % ? 50 : 0); the lowest is recommended; a **banned** server (ban check, or the newest diagnosis `banned` / `rangeBanned`) or an **unreachable** one is never recommended and says so; scores within ±5 → *No clear difference.* A loss that was never measured adds nothing and shows "—". **Export PNG** (a picture of the content) and **CSV**; names never carry an address (a label that is or contains an IP or the host becomes *Server N*).

## Free-slot wait (2.32)
While a server is **full** (`players ≥ maxPlayers`), **Notify When a Slot Opens** (row menu, server details, menu bar server submenu) starts a wait. The sheet asks for **free slots needed** (1–4, default 1), **wait at most** (15 min / **30 min** / 1 h / 2 h) and **count bots as free slots** (off by default). A last ban decision of banned / rangeBanned asks "Wait anyway?". **Three waits** at most; a second wait on one server shows the running one.

| Topic | Behaviour |
|---|---|
| Watching | A2S_INFO every **10 s** (5–30 s in Settings › Notifications); free slots = `maxPlayers − players` (+ `bots` if counted) |
| Silence | 3 unanswered queries in a row → "no answer", the wait goes on; 5 minutes of silence → it ends ("The server is not responding") |
| Time and sleep | The limit is **wall-clock time**; queries stop while the Mac sleeps; waking up past the limit ends the wait ("Time is up") |
| Slot opens | **Time-sensitive** notification "A slot opened on X (N/M) — map …" with **Join**, **Keep Waiting**, **End**; Join uses the normal join flow with its confirmations; **the game never starts by itself** and the identity is never touched |
| Refilled | No reaction within 60 s and the server filled again → the notification is updated; Keep Waiting re-arms the next full → free transition |
| Quiet hours | Not applied (you started the wait) unless **Waits follow quiet hours** is on |
| Staying open | Runs with the window closed in menu bar mode; without the icon the last window asks whether the app stays open (Yes: icon for this session); quitting with a wait asks first |
| `waits.json` | Not used to restore waits; after a crash the window reports that waits were cut off |

Interface: ⏳ on the row, a wait card in the details, "Waits (N)" with **End** in the menu bar, `waitEnded` history events. CLI: `playeridentityctl wait <host[:port]> [--slots 1..4] [--timeout 15m|30m|1h|2h] [--interval 5..30] [--count-bots] [--json]` (exit 0 slot free, 3 time is up, 4 server silent; never starts the game). URL: `playeridentity://wait?host=…&port=…&slots=2` opens the sheet only. App Intent: *Wait for a Free Slot*.

## Map rules (2.32)
**Server details › Notifications › Map rules** (one server) and **Settings › Notifications › Map rules (all watched servers)**. A rule: maps (exact name, or a trailing `*` such as `de_*`; not case sensitive; **20 per rule, 50 rules** in all), optional **minimum players** (0–64) and **minimum free slots** (0–4), on/off. The map field suggests names from `metrics.jsonl`.

| Topic | Behaviour |
|---|---|
| Evaluation | In the normal watch checks of **watched** servers; **no extra query** |
| Trigger | **Once per map session** (until the map name changes), when all conditions are first met; later checks on the same map do not repeat it |
| Baseline | The first observation never notifies; a rule created / turned on while the server is already on a matching map is silent — the editor says "Right now already on de_dust2 (12/20)." |
| Unwatched server | The rule does not run; the editor offers "Rules only run on watched servers. Turn watching on?" |
| Notification | "X → de_dust2 (14/20)" with **Join**, and **Notify When a Slot Opens** (§89 sheet) while the server is full; quiet hours and the server's mode (§56) apply |
| History | `mapRuleMatched` |
| Sync | `map-rules.json` rides in the §71 sync file; per rule id the newest change wins |
| CLI | `playeridentityctl maprules list \| add (--server <host[:port]> \| --all-watched) --maps a,b [--min-players N] [--min-free-slots N] \| remove <id> [--json]` |

## Config file manager (2.33)
The **Config Files** window (main window toolbar). It reads and, after your confirmation, writes **only** `config.cfg`, `userconfig.cfg` and `autoexec.cfg` in the game folder.

| Topic | Behaviour |
|---|---|
| Every write | Difference preview + confirmation → game not running → snapshot (`preWrite` / `preRestore`) → `*.appbak` → atomic replace; line endings, BOM and encoding kept; unrecognised lines and comments untouched; a file changed since the preview is not overwritten |
| Snapshots | `cfg-snapshots/<profile>/<gamedir>/<YYYYMMDD-HHMMSS>/` + `manifest.json`; manual, before a write, change detected (launch / Refresh, ≤ 1 a day), before a restore; 30 per game folder (oldest *change detected* first, *manual* last); `rcon_password` shown as ••••, stored as is |
| Differences | By setting (Key bindings · Network · Display · Sound · Mouse/input · Other; changed / added / removed) or raw line diff; current ↔ backup or backup ↔ backup |
| Restore | All, or the ticked settings; "N settings restored"; history `cfgRestored` |
| Sets | Named subsets of cvars and binds; Apply merges (change the key's line, append when missing); binds + archived cvars → `config.cfg`, other cvars → `userconfig.cfg`; one set per profile, asked on profile switch, never automatic |
| Not allowed in a set | `rcon_password`, `connect`, `retry`, `reconnect`, `quit`, `exit`, `kill`, `disconnect`, `writecfg`, `motd_write`, `cl_filterstuffcmd`, `exec` outside the game folder / with `..`, and `;` chains containing them |
| Sharing | `.picfgset`: `{schemaVersion: 1, name, entries: [{kind, key, value}]}`; the import preview lists what is left out |
| Sync / backup | `cfg-sets.json` is synced (newest change per set wins); snapshots are not; both are in the full backup |
| CLI | `playeridentityctl cfg snapshot \| list \| diff <a> [<b>] \| restore <id> [--keys k1,k2] --yes \| sets list \| sets apply <name> --yes [--json]`; without `--yes` a writing command previews; exit 5 while the game runs |

## Config health check (2.33)
**Config Files → Health**. It reads the effective values of **seven network / performance settings only** — `rate`, `cl_updaterate`, `cl_cmdrate`, `ex_interp`, `cl_cmdbackup`, `fps_max`, `cl_dlmax` (a fixed white list; nothing that gives a visual advantage) — and suggests values. It never changes anything by itself.

| Setting | Check | Suggestion |
|---|---|---|
| `rate` | < 20000 | 25000 (the server's `sv_maxrate` if lower) |
| `cl_updaterate` | < 30, or above `sv_maxupdaterate` | the server's ceiling (60 when unknown) |
| `cl_cmdrate` | < `cl_updaterate`, or > 105 | `cl_updaterate`, at most 105 |
| `ex_interp` | ≥ 0.1 with `cl_updaterate` ≥ 30 | 0.01 |
| `fps_max` | < `cl_cmdrate` (0 = unlimited: no rule) | at least `cl_cmdrate`, 100 is standard |
| `cl_cmdbackup` | last quality test: A2S loss ≥ 2 % and value < 4 | 4–6 |
| `cl_dlmax` | < 512 | 1024 |

Inputs: the effective values (`userconfig.cfg` > `config.cfg` > engine default), the picked server's **A2S_RULES** limits (`sv_maxrate`, `sv_minrate`, `sv_maxupdaterate`, `sv_minupdaterate`; "Server rules could not be read; general values were used." when the query fails) and your last quality test. Each suggestion: severity (info / suggestion / warning), current → recommended, one-sentence reason, source ("server rule" / "general"). The header is always: "These are suggestions; the server's rules come first. Some tournament servers require certain values." **Apply** / **Apply Selected** use the §91 write path (preview, confirmation, snapshot, `*.appbak`, atomic replace, refused while the game runs); **Hide This Suggestion** is kept per key and per profile. A Fair / Poor quality result links here. CLI: `playeridentityctl cfg check [--server host:port] [--json]` (reads only; exit 0 no suggestion, 13 suggestions).

## Discord-ready report (2.34)
**Report…** (server details, quality card). Sources: ban check, diagnosis, quality, route, ban record / appeal, or the full report. Formats: Discord Markdown or plain text; language: English (default) or the app language. Content: title, server + `host:port`, date (UTC + local), player name, full CID, **public IP masked as `203.0.x.x`** (the "Show the full IP" switch shows it, with a "share only with the server admin" warning), short lines such as "Quality: Good · 0% loss · jitter 4 ms (30 s)". Never in a report: the raw identity, LAN addresses, computer / user names, file paths, route-stop addresses.

Over 2000 characters the report is split at line ends into "Part i/n" messages (the preview shows a character counter and suggests the evidence ZIP). Delivery: **Copy**; **Open Discord** (`discord://`, else `https://discord.com/app`); optional **webhook per server** — URL must match `https://(discord.com|discordapp.com|ptb.discord.com|canary.discord.com)/api/webhooks/<id>/<token>`, stored **only in the Keychain** (service `tr.ercanatay.playeridentity.discordwebhook`; never in a backup, sync or export), posted only when you press Send, 30 s between sends per webhook, HTTP 429 `retry_after` respected, no mention can ping anyone, an evidence ZIP (≤ 8 MB, otherwise text only) can be attached. After a copy / send for a server without an appeal record the app asks whether to create one (channel Discord, status sent).

CLI: `playeridentityctl report <host[:port]> [--source ban|diagnose|quality|route|all] [--format discord|text] [--lang en|app] [--full-ip]` prints only. Without these options `report` is still the §67 diagnosis report.

## Server owner mode (2.34)
**Edit a server → My server** (at most 10). Monitoring runs in the menu bar mode only (the app asks "Turn it on?" when it is off). A2S_INFO every 60 s (30–300 s), independent of the watch loop; if a watch / refresh check from the last 60 s exists it is used, so the same server is never asked twice. Raw samples: `metrics.jsonl` (30 days); 5-minute summaries `{ts, serverID, samples, okSamples, pingMin, pingAvg, pingMax, playersAvg, playersMax, maps}`: `owner-metrics.jsonl` (90 days).

| Situation | Result |
|---|---|
| 3 failed checks in a row (2–10) and the local internet is up (ipify) | Outage starts at the first failed check; notification |
| 3 failed checks and the local internet is down | No outage; the stretch is "no measurement (your connection)" |
| Mac asleep / app closed | "No measurement": not an outage, out of the uptime; an open outage ends at the last measurement (no "back" alert) |
| 2 successful checks in a row | Outage ends ("X is back after 14 min") |
| 5-minute p95 above the limit (200 ms) / N hours without players (off by default) | Alert once, re-armed after recovery |

Quiet hours hold owner alerts back unless **Owner alerts ignore quiet hours** is on. **Owner Panel** (server details): uptime 24 h / 7 d / 30 d / 90 d (successful ÷ all measurements; "no measurement" excluded, the coverage percentage shown under it), outage list, weekday × hour heat map of the average players, peak players, map share, the read-only RCON console (§72; no writing RCON), settings and exports. Exports: CSV (summaries), JSON (uptime, outages, summaries), **status page** `status.html` + `status.json` (one file with inline CSS / SVG, no external request, `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; img-src data:`; name, `host:port` unless hidden, last state, 30 / 90 day uptime, last 10 outages, 24 h player chart; no player IP, CID or identity). The app does not host the page.

CLI: `playeridentityctl owner status | incidents [--days N] | export --format csv|json|html --out <path> [--server host:port|index] [--hide-address]`. Exit 0 ok, 1 usage, 2 write error, 3 no server marked / not found.

## Status snapshot for the iPhone companion (2.35, Mac side)
With a sync folder chosen (§71) the app writes `status-snapshot.json` into it — atomically, at most every 30 s, after a check round, a wait change, an owner outage and when the folder is chosen (a change inside the 30 s goes out with the next trigger). Without a sync folder nothing is written or created. Schema: `{schemaVersion: 1, writtenAt, appVersion, servers: [{id, label, host, port, lastCheck, verdict, cid, players?, maxPlayers?, map?, watched, owner}], waits: [{id, serverID, label, host, port, startedAt, needSlots, players?, maxPlayers?, map?}], ownerIncidents: [last 10: {id, serverID, start, end?, durationSec?, lastMap?}], quality: {serverID: {ts, verdict, lossPct, jitterMs?, durationSec}}}`. `writtenAt` is ISO 8601 UTC. The CID is the server entry's full CID (none for GoldSrc 48 servers); there is no raw identity, no public / LAN address of yours, no note and no path. A write error is logged once (error log, `sync`) until a write works again.

## iPhone companion (Companion 1.0, Mac 3.0)
A separate, **read-only** iOS 18 app (`PlayerIdentityCompanion`, bundle `tr.ercanatay.playeridentity.companion`) that shows what the Mac wrote into `status-snapshot.json`. There is no server and no push: the Mac and the phone only share the sync folder.

- **Setup:** on the Mac choose a sync folder **inside iCloud Drive** (Settings → Data → Sync Folder) and press Refresh once; on the phone tap **Choose Folder** (`UIDocumentPickerViewController`) and pick the same folder. The app keeps a security-scoped bookmark of it. Without a `status-snapshot.json` in the folder it explains these steps again.
- **Servers:** label, the Mac's last decision badge (Banned / No block / Unreachable / Unknown / Not checked yet), "On the Mac 12 min ago", players and map. Pull to refresh re-reads the file.
- **Details:** the last decision, the **CID** (copy), the last quality test (verdict, loss, jitter, time), the Mac's summary, and **Live Query** — an A2S_INFO from the phone to that server (players, map, ping labelled *measured from this phone*). The live result never replaces the Mac's decision.
- **Waits:** the Mac's active waits, read only (they are started and ended on the Mac). **Owner:** the owner servers' last state and their outages (the last ten).
- **Freshness:** when `writtenAt` is more than an hour old a strip says "Last data from the Mac 3 hr. ago — the Mac may be off or asleep."
- **Notifications:** `BGAppRefreshTask` re-reads the file and posts **local** notifications for a ban decision change (banned ↔ no block), an owner outage starting / ending, and a wait whose slot opened. They are not instant: iOS decides when background refresh runs; the Mac's notifications are the instant ones.
- **Widget:** small / medium, the same layout as the Mac widget (§69.2), fed from a copy of the snapshot in the companion's own App Group container.
- **What it never does:** check a ban (the phone's public IP differs from the Mac's, so the answer would be wrong), write into the sync folder, change an identity, send telemetry. Its only network use is the Live Query (UDP A2S_INFO, one attempt, 3 s).
- **Shared code:** the `PlayerIdentityShared` Swift package (`Shared/`) holds only the `StatusSnapshot` model and the A2S_INFO client (Network.framework); the Mac app imports it. Nothing macOS specific (engine, cfg, identity files, processes) is in it.
- **Languages:** the companion has its own compact catalog (`tools/companion_l10n.py`, 53 keys × 26 languages); Turkish and English are written out, the other 24 languages show English until they are translated.

## Accessibility and keyboard
| Key | Where | Action |
|---|---|---|
| ⌘F | Main window | Focus the server search field |
| Tab / ⇧Tab | Main window | The search field and server table are always stops; the filter chips, options, ban matrix button and **+** menu join in reading order when *Keyboard navigation* is on in System Settings → Keyboard |
| ↑ / ↓ | Server table | Previous / next server (first press starts at top / bottom) |
| Home / End | Server table | First / last server |
| Return | Server table | Open the selected server's details |
| Esc | Server table | Clear the selection (otherwise Esc reaches the sheet/window as usual) |
| ⌘R / ⌘S / ⌘⏎ / ⌘Y | Window | Refresh / Save / Apply / History |

- **Focus ring:** the search field and table draw a 2 pt accent ring inside the focus-halo token, at least **3 : 1** against every surface; the selected row has an accent tint and a leading bar.
- **VoiceOver:** chips read "N servers, On/Off"; ★/🔔 switches read the action and "Favorite/Watching: On/Off"; the ban cell reads "Ban: <status>" with the last check; charts read their summary; rows with custom notification settings read "Custom notifications: <mode>".
- **High contrast:** every text token stays at WCAG AA (≥ 4.5 : 1) on every surface in light, dark and both high-contrast variants; *Increase contrast* uses the strong border token.
- **Targets:** clickable controls are at least **24 × 24 pt**.
- **Colour independence:** status is always conveyed by icon and text, never by colour alone.

## Languages

The interface ships in the same 26 languages as cybokron.com: Turkish, English, German, French, Spanish, Italian, Portuguese, Dutch, Swedish, Polish, Czech, Romanian, Hungarian, Greek, Bulgarian, Ukrainian, Russian, Arabic, Persian, Hindi, Simplified Chinese, Japanese, Korean, Indonesian, Azerbaijani (Azərbaycanca) and Vietnamese (Tiếng Việt).

- **Selection:** Settings → Language offers *System* plus the 26 languages, each shown with its native name. The choice applies immediately; the system language decides the default.
- **Fallback:** if a language is missing a key, the English value is shown; the app never shows a raw key.
- **Resources:** `Localizable.strings` (977 keys) and `InfoPlist.strings` per language; the product name is "Cybokron Player Identity" in every language except Turkish ("Cybokron Oyuncu Kimlik Kartı").
- **RTL:** Arabic and Persian switch the whole interface to right-to-left, independent of the macOS language. Text is translated; icons and arrows keep their meaning.
- **Label widths:** every language is checked against a 190 pt limit for short labels, so buttons never truncate.
- **Shortcuts phrases:** App Intent phrases are localized in all 26 languages (`tools/l10n/shortcuts/<lang>.json`); the toolchain verifies that every phrase contains the `${applicationName}` placeholder exactly once.
- **Quality gate:** `tools/check-l10n-parity.sh` compares every language against English — key sets, format placeholders and empty values — and fails the build pipeline on a mismatch.

## Shortcuts and Siri
Three App Intents are exposed to Shortcuts and Siri, with Turkish and English phrases that contain the app name automatically:

| Action | Parameter | Result |
|---|---|---|
| **Check Server Ban** | `Server` (chosen from saved servers) | Speaks/returns the server's ban status |
| **Show My CID** | `Server` | Returns `CID for <server>: <32-hex>` |
| **Refresh** | none | Refreshes and returns the overall status |

Example phrases: "Check server ban with Cybokron Player Identity", "Show my CID with Cybokron Player Identity", "Refresh Cybokron Player Identity". Errors are explicit: no saved record, no servers, server not found, more than one match (choose the server), identity file missing, address could not be resolved. Launch the app once so macOS indexes the shortcuts.

## Data and privacy
### Files
```text
~/Library/Application Support/tr.ercanatay.playeridentity/
├── profile.json        # your record: identity, servers, notes, appeals, settings snapshot
├── history.jsonl       # append-only event log (5,000 entries / 90 days)
├── metrics.jsonl       # ping/player samples (5,000 per server / 30 days)
├── watch-state.json    # last seen state per watched server
├── errors.json         # last 50 app errors (diagnostics only)
├── backups/            # auto-YYYYMMDD.zip (5), pre-restore-*.zip, manual copies
├── updates/            # downloads, staging, app backups, data backups (10)
└── *.appbak            # backups of config files the app edited
```

Game data is read from `~/Library/Application Support/Xash3D FWGS/<gamedir>` and, for models, from `valve_downloads` / `<gamedir>_downloads`.

### Network access
| Purpose | Endpoint |
|---|---|
| Public IP | `https://api.ipify.org?format=json`, fallback `https://ifconfig.me/ip` |
| Ban checks and server info | The servers you configured, **UDP** |
| Update check and download | `https://api.github.com/repos/ercanatay/player-identity/releases` and the release assets |
| Host names | System DNS resolver |
| Connection quality (2.31) | The server and your default gateway: **ICMP echo** and UDP A2S_INFO, only when you start a test |
| Route test (2.31) | `/usr/sbin/traceroute` process, only when you start it; optional Team Cymru DNS TXT (`origin.asn.cymru.com`) when "Show the network owner" is on (off by default) |
| iPhone companion (Companion 1.0) | Only the server you query with **Live Query**, UDP A2S_INFO, when you press it; no HTTP, no ban check |

There is **no telemetry**. Notes, history and the record are never uploaded. The ban-list URL and the server page are opened in your browser only when you click.

### Limits of writing
The app never writes game files except (1) the `name` and `model` keys of `config.cfg` / `userconfig.cfg` after confirmation, with backups, and (2) from 2.33 the **config file manager** flows (restore, apply a set): only `config.cfg`, `userconfig.cfg` and `autoexec.cfg` in the game folder, each time with a difference preview and your confirmation, an automatic snapshot **and** a `*.appbak` copy first, an atomic replace, line endings and encoding kept, unrecognised lines and comments untouched, and a refusal while the game is running. **Erase All Data** is limited to the app's own folder.

## Security and distribution
- Releases are signed with a **Developer ID** certificate, **notarized** by Apple and **stapled**; the hardened runtime is on.
- A `vX.Y.Z` tag builds the release, signs, notarizes, staples, verifies, publishes a GitHub release with the ZIP and **`SHA256SUMS.txt`**, and updates the Homebrew cask. The release job **fails** if the cask's `version`/`sha256` does not match the published `SHA256SUMS.txt`.
- The cask lives in this repository (`Casks/`); the tap is the separate `ercanatay/homebrew-tap` repository (synced with a deploy key, or `scripts/sync-tap.sh`).
- CI: build + tests, **CodeQL (Swift)** on pushes, pull requests and weekly, **Dependabot** for GitHub Actions, **secret scanning** with push protection, and a spec sanitization gate.
- Verify a download yourself:

```sh
codesign --verify --deep --strict /Applications/PlayerIdentity.app
spctl -a -vv -t exec /Applications/PlayerIdentity.app     # accepted, Notarized Developer ID
xcrun stapler validate /Applications/PlayerIdentity.app
shasum -a 256 -c SHA256SUMS.txt
```

- The vulnerability reporting process is in `SECURITY.md`.

## Limits and known behaviour
- **macOS shared identity:** all macOS clients derive the same raw identity (zero), so the CID for a given server is identical across Macs.
- **GoldSrc protocol 48:** such servers never see a CID. Their ban status is *unverified* until the engine log of a real `gs` connection (Join Game) shows the server's answer; the app's null-ticket probe can never prove "no ban".
- **ISP and range bans:** an IP renewal cannot help against a `/16` range ban, a static IP, CGNAT or a kept PPPoE session. Ban duration and the ban system (engine/plugin/SQL) are not readable remotely.
- **Server does not answer:** the result is *unreachable* or *unknown* — never a guess of "clear" or "banned".
- **VPN:** checks always use the egress IP; with a VPN active the result belongs to the VPN exit.
- **Ban-list URL template:** `https`, at least one of `{cid}`, `{ip}`, `{host}`, `{port}`; opened in the browser, never scraped.
- **Game rewrites config:** Xash3D rewrites `config.cfg` on exit, so edits are refused while it runs.
- **Servers may force a model** server-side.
- **A running app vs the CLI:** CLI edits to the record are seen by the app only after it is reopened.
- **Expiry reminders (spec §69.3):** reminders are planned while the app runs; nothing is scheduled while it is closed.
- **No push of data:** the app never uploads anything; "Fix" never executes server commands.

## Troubleshooting
| Symptom | Cause and fix |
|---|---|
| **No identity found** | None of the four `.xash_id` paths is readable. Start Xash3D once, check the data root in Settings, then **Scan Again** |
| **Invalid identity** | The file is not exactly 16 hex characters. Restore it by launching the game, or remove the broken file so the engine recreates it |
| **Host shows a DNS error** | The hostname does not resolve; check spelling or use the IP. Only that row is affected |
| **"Game is running" when applying** | Quit Xash3D, then Apply or Remove line; the engine rewrites `config.cfg` on exit |
| **Name/model keeps reverting** | `userconfig.cfg` overrides `config.cfg`; use **Remove line** (with backup). If only one server shows another model, the server forces it |
| **No notifications** | Check macOS permission (Settings shows a warning if denied), the master and category switches, quiet hours, the server's mode/thresholds, and that the server is watched. Remember the first check only records a baseline, and there is no background check unless the menu-bar mode is on |
| **Update failed** | See the banner/Settings message and `errors.json` in a diagnostics bundle. Typical: Gatekeeper not "Notarized Developer ID", checksum/size mismatch, a restore blocking install. Use `brew upgrade --cask player-identity` as an alternative |
| **Restore rejected** | Manifest/schema or counter mismatch, a corrupt file, an update in progress, or another data operation running. The current data is left unchanged |
| **CLI change not visible in the app** | A running app keeps its own list; reopen it (and do not Save before that, or the app's list replaces the change) |
| **IP ban persists after the IP changed** | Probably a range ban; use another network (hotspot, VPN outside the range) or ask the admin |
| **Shortcuts do not list the app** | Launch the app once, then reopen Shortcuts |

## Glossary
| Term | Meaning |
|---|---|
| **CID** | The 32-hex client identifier a server sees: `MD5(raw identity ‖ server IP bytes)`. Different for every server |
| **Raw identity** | The 64-bit value from `.xash_id` XOR the mask, shown as 16 hex characters; `0` on macOS |
| **Mask** | The fixed constant XORed with the file value: `0x10331C2DCE4C91DB` (home files) or `0x7FFC48FBAC1711F1` (gamedir file) |
| **A2S** | Valve's server-query protocol; `A2S_INFO` returns name, map, players and lets the app measure ping |
| **Challenge** | A server-issued number that must be echoed in the next packet (`getchallenge` → `connect`) |
| **Gamedir** | The game folder inside the data root (`valve`, `gearbox`, …) |
| **Data root** | The folder the game data is read from, normally `~/Library/Application Support/Xash3D FWGS` |
| **Unban appeal** | The generated message sent to a server admin with the CID, IP, time, raw reply and a removal checklist |
| **Range ban** | A ban on a whole IP block (`/16`, IPv6 `/48`) rather than a single address; changing IP inside the block does not help |
| **Egress IP** | The public IP your traffic leaves from (the VPN exit when a VPN is active) |
| **Manifest** | `manifest.json` inside a backup ZIP, listing files, counts and checksums |
