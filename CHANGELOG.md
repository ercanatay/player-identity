# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [3.0.0] - 2026-12-01

### Added
- **iPhone companion 1.0** (spec §95, `PlayerIdentityCompanion`, iOS 18+, bundle `tr.ercanatay.playeridentity.companion`) — a **read-only** view of the Mac's `status-snapshot.json`: pick the Mac's sync folder in iCloud Drive with the document picker (a security-scoped bookmark is kept; without a snapshot in the folder the setup explains how to put the Mac's sync folder into iCloud Drive). **Servers** (label, the Mac's last decision badge, "On the Mac 12 min ago", players / map, pull to refresh), **Details** (last decision, CID with Copy, last quality result, the Mac's summary, **Live Query**: a phone-side A2S_INFO with players / map / ping *measured from this phone*), **Waits** (read only), **Owner** (owner servers and their last outages) and a **freshness strip** when `writtenAt` is over an hour old ("Last data from the Mac 3 hr. ago — the Mac may be off or asleep.").
- **Background notifications** (spec §95.5): `BGAppRefreshTask` re-reads the snapshot and posts local notifications for a ban decision change (banned ↔ no block), an owner outage starting / ending and a wait whose slot opened — with the note that they are not instant and depend on iOS background refresh.
- **iOS widget** (small / medium) with the Mac widget's layout (§69.2, now shared as `PlayerIdentityWidget/StatusWidgetLayout.swift`), fed from the snapshot copy in the companion's own App Group container.
- The companion's own compact catalog (`tools/companion_l10n.py`, 53 keys × 26 languages; Turkish and English written out, the other 24 languages English placeholders for now); `tools/check-l10n-parity.sh` checks it too.

### Changed
- **`PlayerIdentityShared` Swift package** (`Shared/`, spec §95.2): the `StatusSnapshot` model moved there from the Mac core (the Mac keeps the builder and the writer and imports the package), plus a new A2S_INFO-only client on Network.framework (one attempt, 3 s deadline; the challenge reply is answered inside it). The file format is unchanged byte for byte.
- The Mac widget draws through the shared layout; its look and texts are unchanged.

### Safety
- The phone **never** checks a ban, **never** writes into the sync folder (it writes only its preferences and its App Group widget copy), changes no identity and has no telemetry; its only network use is the Live Query. Tests: a recording file system sees no write into the sync folder in any flow, source scans find no ban-check code, HTTP or Mac core source in the companion, and the live query sends A2S_INFO only.

## [2.35.0] - 2026-12-04

### Added
- **Status snapshot for the iPhone companion** (spec §95.3, Mac side) — when a sync folder is chosen (§71), the app writes `status-snapshot.json` into it: `{schemaVersion: 1, writtenAt (ISO 8601 UTC), appVersion, servers: [{id, label, host, port, lastCheck, verdict, cid, players?, maxPlayers?, map?, watched, owner}], waits, ownerIncidents (last 10), quality: {serverID: last result}}`. Atomic (temporary file + rename), **at most every 30 s**, after a check round, a wait change or an owner outage and when the folder is chosen. It is the only new file; nothing is written (or created) without a sync folder. It holds **no raw identity, no public or LAN address of yours, no notes and no file paths** — the CID is the full CID of the server entry. A write error is logged once in the error log (area `sync`) until a write works again. The iPhone app itself comes later (95b).

## [2.34.0] - 2026-12-03

### Added
- **Discord-ready report** (spec §93) — **Report…** in the server details and the quality card: pick a source (ban check, diagnosis, quality, route, or the full report), Discord Markdown or plain text, English (default) or the app language. The preview shows a character counter; over 2000 characters it is split into "Part i/n" messages. The public IP is masked as `203.0.x.x` unless you switch on **Show the full IP** (with the "share only with the server admin" warning). The full CID is included; a raw identity, LAN addresses, computer / user names and file paths never are.
- **Copy** (default), **Open Discord** (`discord://`, else the web app) and an optional **per-server webhook**: the URL is validated (`discord.com` / `discordapp.com` / `ptb.` / `canary.`), kept **only in the Keychain** (never in backups, sync or exports), sent only when you press Send, 30 s per webhook, HTTP 429 `retry_after` respected, the HTTP result shown; an evidence ZIP up to 8 MB can be attached (over it, only the text goes, and you are told). After a copy / send without an appeal record the app asks whether to create one (channel Discord, status sent).
- CLI: `playeridentityctl report <host[:port]> --source ban|diagnose|quality|route|all [--format discord|text] [--lang en|app] [--full-ip]` prints the report (never sends). Plain `report <host>` stays the §67 diagnosis report; the Discord report starts when `--source`, `--format`, `--lang` or `--full-ip` is given.

- **Server owner mode** (spec §94) — mark up to 10 servers as **My server** (edit the server; it needs the menu bar mode, the app asks "Turn it on?"). The app queries A2S_INFO every **60 s** (30–300), independent of the watch loop and **never twice** for the same server (a watch / refresh check from the last 60 s is used). Raw samples go to `metrics.jsonl` (30 days) and **5-minute summaries** to `owner-metrics.jsonl` (90 days).
- **Outage detection:** 3 failed checks in a row (2–10) → the **local internet is confirmed** (ipify) before anything is announced; if your own connection is down the stretch is "no measurement (your connection)", not an outage. A sleeping Mac or a closed app is "no measurement" too (out of the uptime). 2 successes end an outage. `owner-incidents.jsonl` holds `{id, serverID, start, end?, durationSec?, lastMap, lastPlayers, confirmedLocalOnline}`; the no-measurement stretches are in `owner-gaps.jsonl`.
- **Alerts:** outage start / end ("X is back after 14 min"), high response time (5-minute p95 over a limit, default 200 ms) and an empty server (N hours, off by default). Quiet hours hold them back unless **Owner alerts ignore quiet hours** is on.
- **Owner Panel** (server details): uptime for 24 h / 7 d / 30 d / 90 d with the measured-coverage percentage, outage list, busy-hours heat map (weekday × hour), peak concurrent players, map share, the read-only RCON console (no writing RCON), the monitoring settings and exports.
- **Export:** CSV (5-minute summaries), JSON, and a **status page** — `status.html` (one file, inline CSS / SVG, no external request, CSP `default-src 'none'; style-src 'unsafe-inline'; img-src data:`) plus `status.json`: name, `host:port` (can be hidden), last state, 30 / 90 day uptime, last 10 outages, player chart; never your IP, CID or identity. The app does not host it.
- CLI: `playeridentityctl owner status | incidents [--days N] | export --format csv|json|html --out <path> [--server …] [--hide-address]` (reads the owner files; owner mode itself runs in the app).

## [2.33.0] - 2026-12-03

### Added
- **Config file manager** (spec §91) — a new **Config Files** window (toolbar button): backups on the left, the difference on the right; **Back Up · Compare · Restore · Sets**. A yellow strip and disabled write buttons while the game runs.
- **Write exception (spec §1 / §91.2):** besides the `name` / `model` edit, the app may now write the **`config.cfg`, `userconfig.cfg` and `autoexec.cfg`** of the game folder — nothing else, ever — only through the restore and set-apply flows, each time with a **difference preview and your confirmation**, an automatic **snapshot** and the `*.appbak` copy first, an **atomic** replace (temporary file + rename), line endings / BOM / encoding kept, unrecognised lines and comments untouched (byte-exact round trip), and a **refusal while the game is running** (checked again right before each write; a file changed since the preview is not overwritten).
- **Snapshots:** `cfg-snapshots/<profile>/<gamedir>/<YYYYMMDD-HHMMSS>/` with `manifest.json` (`createdAt`, `reason`, per-file `sha256` / `size`). Reasons: manual, before a write, change detected (at launch and on Refresh when the files differ from what the app last saw; at most one a day), before a restore. 30 per game folder; the oldest *change detected* goes first, *manual* last. `rcon_password` is stored but always shown as ••••.
- **Differences:** lines are read as `bind` / `unbind` / cvar / `alias` / `exec` / comment / other; the **settings** view groups by Key bindings · Network · Display · Sound · Mouse/input · Other (a fixed table; unknown cvars → Other) with changed / added / removed; the **raw diff** tab is a line diff. Current ↔ backup and backup ↔ backup.
- **Restore:** everything (per file) or only the settings you tick; a *before a restore* snapshot first; "N settings restored"; history `cfgRestored`.
- **Config sets:** a named subset of cvars and binds. **Apply** merges: a line of the key changes, a missing key is appended, nothing else is touched. Binds and **archived** cvars go to `config.cfg`, other cvars to `userconfig.cfg` (the engine rewrites `config.cfg` on exit; one table in code). A profile can use one set: switching to it asks "Apply the config set of this profile?" (never automatic).
- **Never in a set / rejected on import:** `rcon_password`, `connect`, `retry`, `reconnect`, `quit`, `exit`, `kill`, `disconnect`, `writecfg`, `motd_write`, `cl_filterstuffcmd`, an `exec` outside the game folder (or with `..`), and `;` chains containing them. **Share** as `.picfgset` (`{schemaVersion: 1, name, entries: [{kind, key, value}]}`); the import preview lists what the forbidden list leaves out.
- **Sync / backup:** `cfg-sets.json` joins the folder sync (per set id the newest change wins); the snapshots are device specific and not synced. Both are in the full backup (the snapshots as one `cfg-snapshots.json` entry).
- **CLI** `playeridentityctl cfg snapshot | list | diff <a> [<b>] | restore <id> [--keys k1,k2] --yes | sets list | sets apply <name> --yes [--json]`; the writing commands only preview without `--yes`; exit 5 while the game runs.
- 70 new localization keys (`cfg.*`, `history.kind.cfgRestored`).
- **Config health check** (spec §92) — the **Health** page of the Config Files window: it reads the effective values (`userconfig.cfg` > `config.cfg` > engine default) of **seven network / performance cvars only** (`rate`, `cl_updaterate`, `cl_cmdrate`, `ex_interp`, `cl_cmdbackup`, `fps_max`, `cl_dlmax`; a fixed white list — nothing that gives a visual advantage is, or will be, checked) and suggests values. With a server picked it asks **A2S_RULES** for `sv_maxrate` / `sv_minrate` / `sv_maxupdaterate` / `sv_minupdaterate`; if that fails it says "Server rules could not be read; general values were used." and uses the general values. The last §86 quality test (loss, jitter) feeds the `cl_cmdbackup` rule. Each suggestion shows severity (info / suggestion / warning), current and recommended value, a one-sentence reason and its source ("server rule" / "general"); the header "These are suggestions; the server's rules come first. Some tournament servers require certain values." is always shown.
- **Apply** (one suggestion or the ticked ones) goes only through the §91 write path — difference preview, your confirmation, snapshot, `*.appbak`, atomic replace, refused while the game runs; nothing is ever changed by itself. "Hide this suggestion" is kept per key and per profile. A Fair / Poor quality result links to the health check.
- **CLI** `playeridentityctl cfg check [--server host:port] [--json]` reads only; exit 0 no suggestion, 13 suggestions.
- 35 new localization keys (`cfghealth.*`); `cl_cmdbackup` joins the archived cvars of the §91 target table.

## [2.32.0] - 2026-12-02

### Added
- **Free-slot wait** (spec §89): while a server is full (`players ≥ maxPlayers`), **Notify When a Slot Opens** in the server row menu, in the details and in the menu bar server submenu opens a sheet — **free slots needed** 1–4 (default 1), **wait at most** 15 min / 30 min (default) / 1 h / 2 h, **count bots as free slots** (off). If the last ban decision is banned / rangeBanned it asks "You are banned on this server; you may not get in even if a slot opens. Wait anyway?". At most **three waits** at a time; a second wait on the same server shows the running one.
- **Watching:** A2S_INFO every **10 s** (5–30 s in Settings › Notifications). Free slots = `maxPlayers − players` (+ `bots` when counted). Three unanswered queries in a row show "no answer" and the wait goes on; five minutes without an answer end it ("The server is not responding"). The time limit is **wall-clock time**: while the Mac sleeps the queries stop, and waking up past the limit ends the wait ("Time is up").
- **When a slot opens:** a **time-sensitive** notification "A slot opened on X (N/M) — map de_dust2" with **Join**, **Keep Waiting** and **End**. Join goes through the normal join flow (GoldSrc 48 / Steam confirmations included); the game **never** starts by itself and the identity is never touched. If nobody reacts for 60 s and the server fills again, the notification is updated ("The slot filled again; still waiting."). Quiet hours do not hold it back, because you started the wait — unless **Waits follow quiet hours** (Settings, off by default) is on.
- **The app has to stay open:** the wait keeps running with the window closed in menu bar mode. Without the menu bar icon, closing the last window asks "A wait is running; keep the app open in the background?" (Yes shows the menu bar icon for this session). Quitting with a running wait asks first.
- **Interface:** ⏳ on the server row, a wait card in the details (players, time left), "Waits (N)" in the menu bar with an **End** button per wait, `waitEnded` history events (`joined`, `ended`, `timeout`, `noResponse`, `interrupted`, `quit`, `serverRemoved`).
- **`waits.json`** only records that waits were cut off: waits are **not** restored after a restart; after a crash the main window says "N wait(s) were cut off … and ended".
- **CLI** `playeridentityctl wait <host[:port]> [--slots 1..4] [--timeout 15m|30m|1h|2h] [--interval 5..30] [--count-bots] [--json]` — blocks; exit 0 a slot is free, 3 time is up, 4 the server does not answer. It never starts the game.
- **URL** `playeridentity://wait?host=…&port=…&slots=2` opens the start sheet (it never starts a wait). **App Intent** "Wait for a Free Slot" (defaults; a ban decision, a second or a fourth wait are refused).
- **Map rules** (spec §90): server details › Notifications › **Map rules**, and Settings › Notifications › **Map rules (all watched servers)**: list, add, edit, delete, on/off. A rule names maps (exact, or ending in `*` like `de_*`; not case sensitive; 20 per rule, 50 rules in all) and optionally **at least N players** (0–64) and **at least N free slots** (0–4). The map field suggests the map names seen in `metrics.jsonl`.
- **How it runs:** rules ride on the existing watch checks of **watched** servers (no query of their own). A rule fires **once per map session** (until the map name changes), when all its conditions are first met. The first observation (baseline) never notifies; a rule created or turned on while the server is already on a matching map stays silent and the editor says "Right now already on de_dust2 (12/20)." A rule of an unwatched server does not run: the editor offers "Rules only run on watched servers. Turn watching on?".
- **Notification** "X → de_dust2 (14/20)" with **Join**, and **Notify When a Slot Opens** (§89 start sheet) while the server is full; quiet hours and the server's notification mode (§56) apply, the general "map changes" switch does not (a rule is an explicit wish). History: `mapRuleMatched`.
- **Sync (§71):** `map-rules.json` is part of the sync file (`mapRules` records; per rule id the newest change wins, a deletion deletes everywhere). Sync files without rules keep their old shape.
- **CLI** `playeridentityctl maprules list | add (--server <host[:port]> | --all-watched) --maps <a,b,de_*> [--min-players N] [--min-free-slots N] | remove <id> [--json]` edits `map-rules.json`; the running app reads it at its next check.
- 30 new localization keys (`maprule.*`, `history.kind.mapRuleMatched`).
- 60 new localization keys (`wait.*`, `settings.wait*`, `history.kind.waitEnded`, `intent.wait.*`).

## [2.31.0] - 2026-12-01

### Added
- **Connection quality test** (spec §86): server details → **Connection quality** measures loss, jitter and delay on three layers — the **local network** (ICMP echo to the default gateway), the **path** (ICMP echo to the server IP; a server that blocks ICMP shows "no reply — common, not a problem") and the **server** (A2S_INFO). Duration 15 / 30 / 60 s (default 30), **2 probes per second** per layer, 1000 ms timeout; a reply after the timeout is counted as lost and shown as "late". ICMP needs no extra permission (`SOCK_DGRAM`/`IPPROTO_ICMP`); every A2S attempt uses its own temporary UDP socket and the `0x41` challenge answer counts as the reply (it is never answered).
- **Numbers and rating**: sent / received / late / loss %, min / average / median / p95 / max, **jitter** (mean difference of consecutive successful round trips; "could not be measured" under 10 samples) and spike count. The rating is **Good / Fair / Poor / Could not be measured** from the A2S layer, and **one** sentence names the likely cause (local network, internet path, server, or clean) — the first rule that fits. On a VPN the gateway row says "VPN tunnel — local network not measured".
- **Good manners**: one test per server at a time, a 60 s cooldown after it, at most four tests at once; a test ends when the Mac goes to sleep ("the Mac went to sleep, the test was interrupted") and when you cancel it (sockets closed).
- **Details**: duration picker, **Start test** / **Cancel test** (⌘T), progress bar, live Swift Charts graph (lost attempts as red lines, Reduce Motion respected, VoiceOver summary), a result card (badge, three-layer table, sentence, interface type, date) with **Copy** (report and route test have their places, disabled), and the last five tests. The menu bar server submenu shows one line, `Quality test: Good · 0% loss · 4 ms jitter`.
- **Storage**: `quality.jsonl` (per server 50 results / 90 days); a write error is shown in the details (never silent); the history gets a `Quality test` event.
- **CLI**: `playeridentityctl quality <host[:port]> [--duration 15|30|60] [--no-icmp] [--json]` — exit codes 0 good, 10 fair, 11 poor, 3 not measurable. **App Intent** "Test Connection Quality" (a 15 s test of the chosen server). No URL scheme starts a test.
- 53 new localization keys (`quality.*`, `history.kind.qualityTest`, `intent.quality.*`).
- **Route test** (spec §87): button on the quality card → sheet. Runs `/usr/sbin/traceroute -n -q 3 -w 1 -m 30` (IPv6: `traceroute6`, `LC_ALL=C`) for 1–5 rounds (default 3), at most 120 s in all (cut-off result says "time limit"). Stops: gateway / local network / carrier (CGNAT) / internet; gray = rate-limited stop, red = loss from here to the target, orange = delay jump that stays; silent target explained. Table, median chart, VoiceOver summary, **Copy** (masks the first two stops and private addresses unless "Show full addresses").
- **Settings › General › Privacy › Show the network owner in route tests** (off by default; off = no DNS query). On: Team Cymru DNS TXT for public stops.
- **CLI** `playeridentityctl route <host[:port]> [--rounds 1..5] [--asn] [--json]` — exit 0 no problem, 12 persistent loss or delay jump, 3 traceroute failed. Results in `routes.jsonl` (20 per server / 90 days) and a `Route test` history event.
- **Route test corrections** (spec §87.8): a delay jump now counts only when a later *answering* stop is high as well; at the last answering stop it is gray "not verifiable" (no red/orange, exit 0). After 5 silent stops in a row behind the last answering stop `traceroute` is ended early (`-m 30` stays; remaining TTLs not measured), so rounds finish and the 120 s "time limit" is not hit.
- **Server comparison** (spec §88): ⌘-click 2–4 rows of the server list (or "Add to Comparison" in the row menu), then **Compare** in the toolbar, the row menu or ⌥⌘C (disabled with the hint "Select 2–4 servers" for 1 or more than 4). A separate window remembers the last selection. **History** (default; 24 hours / 7 days) reads `metrics.jsonl` + `quality.jsonl`: median and p95 ping, online ratio, average players, busiest hour, last quality badge and date; fewer than 10 samples → "Not enough data". **Measure live (30 s)** runs an A2S quality test on the compared servers (no ICMP, 1 probe per second each, four streams at most, the §86 rules) and writes the §86.4 values to the table and `quality.jsonl`. Pictures: overlaid ping lines, loss bars, a 7-day busy-hours heat map (rows with fewer than 50 samples gray). Recommendation line: score = p95 + 20 × loss % + 50 if online < 95 %, lowest wins; banned or unreachable servers never; within ±5 → "No clear difference.". Export **PNG** (window picture) and **CSV**; names never carry an address (an address-like label becomes "Server N").
- 47 new localization keys (`compare.*`).
- **Full backup** (§49) now carries `quality.jsonl` and `routes.jsonl`.
- 39 new localization keys (`route.*`, `settings.privacy`, `settings.routeASN*`, `history.kind.routeTest`).

## [2.30.0] - 2026-11-28

### Added
- **Hover previews** (spec §84): rest the pointer on a **map** (name or thumbnail) for one second to see the map image at 2× (320×240, smooth) with its name, or on a **server name** to see its **GameTracker card** (rank and percentile, last scan, players, bots, monthly average, Server Manager with **Copy**, clan, country, "Open on GameTracker"; without data a note and **Refresh**). The card stays while the pointer is inside it and closes when it leaves; a map preview closes at once (150 ms fade, none with Reduce Motion). Only one preview exists; a row alone never opens a card; leaving before the second cancels. Escape, a click or scroll outside, a menu or sheet, a closing window and an inactive app close it. The panel is a non-activating floating panel (never takes focus), sits 8 pt right of and below the pointer, never under it and never off the screen, and is hidden from VoiceOver (the same information is in the server details: Return).
- **Map thumbnail** (34×24, 4 pt corners) in its own **Image** column right of the map (spec §84.8; the column order is Server · Country · CID · Map · Image · Players · Ping · Ban status; the header is a photo symbol labelled "Map image" and does not sort; resting on the map name or the thumbnail opens the big preview, a click on the thumbnail opens the details; narrow windows hide the Image column together with the map and the fold threshold rose to 912 pt): the image of the map the server plays now (game folder from GameTracker, live A2S map name), loaded lazily and cached per image; a generic map symbol while loading or without an image (no banner there); a click opens the server details. 
- **Settings › General › Server List › Hover previews** (on by default). Off: no hover panel ever opens.
- 5 new localization keys (`settings.hoverPreviews*`, `hover.noInfo`, `hover.openOnGameTracker`, `servers.column.mapImage`).

## [2.29.1] - 2026-11-28

### Fixed
- **Details menu label** (spec §83): the row menu and the ⋯ menu entry that opens the server details read "Notes and Appeal…" (the wrong string). It now reads **Server details** (TR *Sunucu ayrıntıları*). The details window title (`server.details.title`) says "Server details" as well, and "Notes and Appeal…" stays only for the notes and appeal content.
- **Return in the server list**: with no selected row it selects the first visible row and opens its details; with no visible row it moves to the search field.
- **Map image**: when GameTracker has no map image (404 or `nomap`) the details panel shows the server banner (`banner_560x95.png`); if that cannot be loaded either, the placeholder stays. Images load only in the details panel, are cached in memory per server (Refresh loads them again) and a click opens the GameTracker page.
- 1 new localization key (`server.detailsMenu`); `server.details.title` reworded.

## [2.29.0] - 2026-11-28

### Added
- **Live server list** (spec §82): each row shows its map, players (`9/32`) and ping from A2S_INFO; the toolbar says **Last updated: 2 min ago** (redrawn every 30 seconds) and **Updating…** while a refresh runs.
- **Light refresh**: the toolbar button, ⌘R, the menu bar item and Settings › **Refresh Now** only run the network steps (DNS when needed, A2S_INFO, ban check) and do not read the identity or config again; a second press cancels the first. The full refresh (start, Retry) is unchanged.
- **Auto refresh** (Settings › General › Server List; off by default): interval 1, 2, 5, 10, 15 (default), 30 or 60 minutes, only while the app runs. The menu bar timer is the same timer and uses this interval (it used to be a fixed 30 minutes). After sleep one round runs if one is due. Both settings live in `profile.json` (`autoRefreshServers`, `refreshIntervalMinutes`).
- **Good manners with many servers**: at most 4 A2S checks at once with 0–250 ms of jitter before each; a server known to be offline is skipped for one round and a server that failed three times in a row is left alone for 15 minutes; after a round in which nobody answered the wait grows 30 s → 60 → 120 … up to 10 minutes and returns to normal after an answer. GameTracker is never asked automatically.
- **Separate, sortable columns** (spec §82.9): the former map · players · ping column is now **Map**, **Players** and **Ping**; with **Country** every header sorts on click (ascending → descending → list order, one sort at a time, empty values last, players numeric then maximum). They fold into the server tooltip in narrow windows (below 860 pt).
- **CLI**: `servers refresh [--all|--watched] [--json]` (light refresh; JSON has the number of updated servers and the duration) and `servers auto-refresh [on|off] [--minutes N]`.
- 16 new localization keys (`topbar.lastUpdated`, `topbar.updating`, `settings.serverList`, `settings.autoRefresh*`, `settings.refreshNow`, `servers.column.map|players|ping*`, `servers.sort.*`).

### Changed
- The toolbar shows a relative "Last updated" time instead of "Last check: HH:mm:ss".

## [2.28.0] - 2026-11-28

### Added
- **Server country** (spec §80): the server list has a sortable **Country** column (flag emoji + ISO code, `—` when unknown) and a **Refresh Country** row menu item. The country comes from the GameTracker server page (`/images/flags/<cc>.gif`), is stored with the server (`country`, `countryCheckedAt`) and is never guessed. A failed lookup (timeout, HTTP error, no flag) is just "unknown": adding a server always completes.
- **GameTracker facts** (spec §81): one cached request per server also reads the rank and percentile, the last scan time, current players / maximum, bots, the monthly average, the **Server Manager**, the clan (name and URL) and the 160×120 map image. The server list shows a small rank badge (`#12`, only when GameTracker has a rank); the details panel has a **GameTracker** section (rank `#12 · %97`, relative last scan time, `9/32`, bots, monthly average, Server Manager with **Copy**, clan, map image, **Open GameTracker page**, **Refresh**, a loading skeleton and an "unavailable" line).
- **When it is asked**: when a server is added (app and CLI; `--no-country` skips it) and when the details panel is first opened — best effort, never blocking, at most one request at a time, cached for 7 days; **Refresh** and `servers refresh-country` / `servers gt --refresh` ask again. There is no background scan and no timer.
- **One switch** in Settings (`gametrackerEnabled`, on by default; the older `countryLookupEnabled` value migrates) with the note that the server address is sent to gametracker.com. Off means no request at all; stored values stay. Only GET, no cookies, nothing about players, SteamID or your IP is stored.
- **CLI**: `servers add … [--no-country]`, `servers refresh-country <host:port|index> | --all`, `servers gt <host:port|index> [--refresh] [--json]`; `servers list --json` shows `country`, `countryCheckedAt`, `gameTracker`, `gameTrackerCheckedAt`.
- 20 new localization keys (`servers.column.country*`, `servers.country.*`, `settings.countryLookup*`, `gt.*`); the two settings texts name GameTracker.

## [2.27.2] - 2026-11-27

### Fixed
- **The broker runs in its own folder** (spec §78): the app starts the broker with the folder of its binary as working directory, so a broker that looks for its Steam library next to itself finds it.
- **The ticket generator is always set explicitly** (spec §78): both methods put `+set cl_ticket_generator <value>` on the launch line — `revemu2013` for Standard, `steam` for Steam — so a value the engine saved in `config.cfg` can no longer turn a Standard join into a Steam one. The app still writes nothing to the game folder.

### Added
- **A broker outdated by a Steam restart is noticed** (spec §79): a broker whose process started before the Steam client is *stale* (read-only check of the two start times; no Steam credential or ticket is read). When Steam quits, a broker the app started is stopped; one you started yourself is only marked stale.
- The row menu then reads **With Steam identity (restart broker)**, and Settings › Connection Paths shows "Steam restarted — restart the broker" with a **Restart** button (restarts with the `<host>:<port>` argument). Nothing is started or connected until you choose it; a failure shows a clear message with a pointer to the settings.
- 5 new localization keys (`steam.join.steamAuthRestart`, `steam.state.stale`, `steam.settings.stale`, `steam.settings.restart`, `steam.error.stale`).

## [2.27.1] - 2026-11-27

### Added
- **Broker discovery** (spec §77): the usual places are checked read-only (`~/Documents/steam-broker/steam-broker`, `~/Applications/Steam Broker.app/Contents/MacOS/steam-broker`, `/opt/homebrew/bin/steam-broker`, `/usr/local/bin/steam-broker`); only executable regular files count (no symbolic links or folders). Settings › Connection Paths has **Use Found Broker**, which writes the first candidate with your confirmation and never replaces a path that is already set (it only tells you that another broker was found).
- **Clearer Steam entry in the row menu**: without a broker path it is disabled with the help text "Choose the Steam broker path in Settings › Connection Paths"; with a path and a stopped broker it reads **With Steam identity (start broker)** and starts the broker after the privacy consent; a broker that fails to start or listen shows an error with a button to the settings.
- 7 new localization keys (`steam.join.steamAuthStart`, `steam.settings.useFound*`, `steam.settings.notFound`, `steam.settings.foundOther`, `steam.error.settingsHint`); `steam.join.disabledHint` reworded.

## [2.27.0] - 2026-11-27

### Added
- **Join with a Steam identity** (spec §76, optional, off by default): the server row's context menu has **Join with ▾ › Standard / With Steam identity / Steam broker settings…**. The Steam method connects through a local Steam broker the user provides (a third-party tool; the app ships no broker code and no Steam library) and adds only `+set cl_ticket_generator steam` to the launch line — no game configuration file is written and no bind is touched. The **Standard** method's launch line is unchanged. The Steam entry is disabled with a hint until a broker binary path is set, and is marked *Recommended* on GoldSrc 48 servers (the choice stays with the user).
- **Privacy consent at every selection** (no "always" option): connecting with a Steam identity reports the SteamID of the real Steam account to the server. Nothing is started before the user confirms.
- **Settings › Connection Paths**: broker binary path (text field + chooser), port (default 27420 on `127.0.0.1`), live state (not configured / not running / listening / unreachable / *Steam session required*), **Start Broker**, **Stop Broker**, **Check Path**. The app stops only a broker it started itself; the Steam session is estimated only from whether the Steam client process runs (no Steam ID, ticket or cookie is read or stored).
- **Per-server memory** (`identity-memory.json`): last method, last result and date per server; the server row shows **Steam ✓** / **Steam ✗** from the real answer in `engine.log` (connected, disconnect reason, or timeout = undecided). The file holds nothing but the server key, the method, the result and the date.
- **CLI**: `playeridentityctl join --server <host:port> [--identity standard|steam-auth] [--yes] [--json]`; the JSON has an `identity` field (`standard` / `steam_auth`). `steam-auth` fails with a clear error when no broker is configured, and never starts the broker.
- 34 new localization keys (`steam.*`) in all 26 languages.

## [2.26.1] - 2026-11-27

### Added
- **Share card: STATUS and BAN TYPE** (spec §33.1): the 1200×630 card now shows the row's ban status and ban type next to the server, read from the last ban check (no network call). STATUS: **Banned** (IP, range, CID or GoldSrc server ban), **Not banned** (CID OK), **Could not be verified** (GoldSrc unverified, CID unknown, unknown, unreachable), **Not checked**. BAN TYPE: **IP ban**, **IP range ban** (when a range ban is known from the current Fix result or from the history; it wins over a plain IP ban), **CID ban**, **Server connection ban (type unknown)** for GoldSrc (no account, SteamID or IP claim), **Could not be determined**, or "—". A GoldSrc 48 server never reads "Not banned", and there only the GoldSrc ban proof counts: an older Source result saved for the server (e.g. a CID ban) reads *Could not be verified* / *Could not be determined*.
- Colour is never the only signal: a banned status is red with an octagon symbol, an unverified status or uncertain type orange with a triangle; definite IP/CID types red.

### Changed
- **GoldSrc 48 card**: no CID row at all (previously "N/A"), and the QR holds a status-only text — `sunucu=<name>`, `adres=<host:port>`, `durum=<banned|clear|unverified|notChecked>`, `ban=<ip|ipRange|cid|goldSrc|unknown|none>`, `surum=goldsrc48` — never a CID, raw ID, serial, ticket, password or path; a note under the QR says so. **Source 49 cards** keep the CID row and the CID QR unchanged, with STATUS and BAN TYPE added.
- Card layout: server name, status and ban type are measured whole (no character cut before the layout) and wrap to two lines; when the block still does not fit, it shrinks step by step to 75 % (floor), and only then a line ends with "…". The player name and the date never shrink: they wrap to two lines in their own columns. Captions are upper-cased in the card language (Turkish "TARİH").
- A Source 49 row without a CID has no CID row (no "—" placeholder) and no QR.
- The share card is rendered once, after the range ban kept in the history is read; until then the sheet shows a progress indicator and **Copy** / **Save** are disabled.
- 12 new localization keys (`shareCard.status*`, `shareCard.banType*`, `shareCard.qr.statusOnly`) in all 26 languages.

## [2.26.0] - 2026-11-26

### Added
- **GoldSrc 48 servers** (spec §75): the A2S_INFO reply decides the server protocol — a legacy `0x6D` reply with the GoldSrc protocol byte (47/48) or a Source-layout `0x49` reply with protocol byte 48 is `goldsrc48`; a `0x49` reply with protocol byte 49 is `source49`; an empty, truncated, unrecognised or inconsistent reply is `unknown` (no guess). When a server sends both replies, the legacy reply is kept (it is awaited for at most 0.3 s). The parser keeps the Source 49 layout and also stores the game folder, the game description and the legacy reply's address string (never used to connect). Older records without the field read as `unknown`.
- **No real CID to GoldSrc servers**: the real CID is derived and sent only to a server that proved Source 49 (this check's A2S reply or the known protocol), and only after a **CID-less capability probe**: connect 49 with the all-zero placeholder CID (`00000000000000000000000000000000`, never derived from the identity) goes first; a server that answers it with "older protocol ( 48 )" is GoldSrc 48 and never receives the real CID (in the diagnosis it is not even computed). The real CID goes in a second packet **only** when the capability probe was explicitly accepted and the overall time budget is not used up; a ban text to the placeholder is a general/IP ban (no second packet, never a CID ban), and any other or no answer leaves the CID check undecided (`cidUnknown`, `banned: null` — never "not banned"). The automatic check and the diagnosis use the same rule (no legacy `getchallenge steam`/connect 48 without the user's confirmation). A GoldSrc 48 or unknown server gets no connect 49 at all, in the automatic check, the diagnosis and `playeridentityctl ban`. An "older protocol 48" answer makes the server's effective protocol `goldsrc48` (saved with the result: CID N/A, Join Game with `gs`; the diagnosis gives *ban status could not be verified*, not a protocol mismatch) and the result *GoldSrc: unverified*, never "No block".
- **CID on GoldSrc 48 servers**: the row says **N/A** ("CID is not used on this server"), also when its hostname no longer resolves (the protocol is decided before the address); the menu bar has no CID to copy, the share card and the appeal text say N/A, and an old saved CID of the server is removed by the next successful refresh that gets the GoldSrc reply (a failed refresh removes nothing; a failed write is logged as `serverProtocol`). Source 49 servers keep the existing CID.
- **Join game** on a GoldSrc 48 server runs `/usr/bin/open --env XASH3D_BASEDIR=<data root> -a <engine> --args -game <dir> -dev 1 -log +connect <ip>:<port> gs` (no shell; the allowlist accepts exactly this shape): the engine writes its console to `<data root>/engine.log` (with `open` the working directory is `/`, so without `XASH3D_BASEDIR` the log would be lost). Source 49 and unknown servers keep `+connect <ip>:<port>`. The newest A2S result decides; a later failed query does not undo a known GoldSrc result. When the game is running, the confirmation rebuilds the plan with the protocol known at that moment (and launches nothing if the row's address changed meanwhile).
- **GoldSrc ban status from the engine log**: after you leave the game, Refresh (and every diagnosis, also when its A2S query times out) reads the last GoldSrc connect block of `<data root>/engine.log`, read-only, once per refresh and for every server — independent of the network results (a just-added server, an A2S time-out, a DNS failure or ban checks turned off do not stop it; while the hostname does not resolve, the last resolved IP and the server's saved A2S address string are matched, IP literals only, with the row's port); only a fresh Source 49 result of the server wins over it. Only a block for this server's address (host or resolved IP and port), from a session of the last 24 hours and not older than this session's last Join Game counts; another server's or an older block is ignored. "Server issued disconnect. Reason: You have been banned from this server." makes the row **Server ban** (red). A proven ban is kept while later results are unknown, unreachable or unverified; only a newer engine session (or a server that proves Source 49) replaces it — and then with *unverified*, never "no block". A log that exists but cannot be read is written to the error log (`serverProtocol`).
- **One ban-text classifier** for probe replies, the engine log, the UI and the CLI: the standalone word "banned" not negated by one of the three words before it ("You have been banned from this server", "you are banned") — never "bandwidth limit exceeded", "unbanned (from this server)", "you were unbanned", "(you are) not banned from this server", "never banned", "no longer banned".
- **The GoldSrc decision is saved**: a refresh that decides GoldSrc 48 (A2S reply, connect answer or engine log) writes the protocol and the result into the saved record together with the removal of the legacy CID; after a restart a server that times out stays GoldSrc 48 (CID N/A, `gs`, engine log still read). A server known as GoldSrc 48 never reads as "not banned" in the CLI either (`banned: null` after an A2S time-out or a DNS failure; `status --json` derives the protocol from the saved GoldSrc result).
- **Never "no block" on GoldSrc 48**: the automatic check of a GoldSrc 48 server gives **GoldSrc: unverified** (orange, with "join the server with Join Game (gs) and leave; the app reads the engine log").
- **Diagnosis on GoldSrc 48 servers**: DNS → A2S_INFO → GoldSrc challenge (`getchallenge steam`) → one GoldSrc connect 48 probe (`connect 48 <challenge> "\prot\3\unique\-1\raw\steam\cdkey\<random 32 hex>" "\name\<player name>"` + 512-byte null ticket; no identity, no CID). Both legacy packets are sent only when you start the diagnosis (Diagnose button, menu bar, server browser) or with `playeridentityctl diagnose … --confirm`; without the confirmation no legacy packet at all; never from the automatic check, Shortcuts or a timer.
- Two GoldSrc verdicts: **`banned`** (a ban text from the probe's answer or from the engine log) and **`legacyVerificationUnavailable`** ("The GoldSrc ban status could not be verified." — silence, a ping, a refusal for another reason or an accepted null-ticket probe never mean "no ban"). The GoldSrc card shows "CID is not used on this server", the probe's own answer and its limit, the engine log evidence, the server message, a copyable request for the server administrator and the `gs` join path. The app never calls it an account, SteamID or IP ban and never claims to lift a ban.
- `playeridentityctl diagnose --json`: `protocol`, `cid` (`null` unless Source 49), `cidApplicable`, `goldSrc`, `goldSrcProbe`, `message`, `serverMessage`, `goldSrcEvidence` (`engineLog` / `probe`), `goldSrcEngineLog`, `uniqueness_verified: false`; on GoldSrc 48 `banned` is `true` or `null` (never `false`); `--fail-on-ban` exits `4` for `banned`. `ban --json` adds `protocol` and `cidApplicable` and prints `cid: null` unless the server proved Source 49 (a server saved as GoldSrc 48 never gets a CID computed); `ban --json` and `status --json` print `banned: null` for an unverified GoldSrc result.

### Release gate
- `scripts/verify-goldsrc-connection.sh --confirm` (AC-75.R1, opt-in, user-confirmed, never in CI) checks the **production path**: an APFS clone of the game data, then the app's own code (`scripts/goldsrc-gate/main.swift` built with PlayerIdentity/Core) — the A2S check decides the protocol, GameLauncher builds the Join Game plan and the allowlisted runner launches the installed engine through `open --env XASH3D_BASEDIR=<clone> … -dev 1 -log +connect <ip:port> gs`. Asserted: the argv, the running engine's arguments and environment (not the direct `-dev 2` test), `<clone>/engine.log` (and no `/engine.log`), "Trying to connect with GoldSrc 48 protocol", the server's answer read by GoldSrcEngineLog, the null-ticket probe alone never saying "not banned", the diagnosis with the engine log reaching the engine's answer, and the real engine, game data and identity files unchanged. On 2026-11-26 against 192.0.2.10:27015 it **passed**: engine "You have been banned from this server."; probe alone `legacyVerificationUnavailable` / `banned: null` / `cid: null` (the server refused the null ticket: "Sorry, no-steam p48 clients are not allowed on this server"); with the engine log `banned` / `banned: true`.

### Limits
- The probe uses a null ticket: a server that requires a Steam ticket refuses it, and a ban given after the connection is established is not visible to a probe that never opens a player session. Only the engine log of a real connection (or a ban text in the probe's answer) shows a ban.
- `engine.log` contains the console only when the engine was started with `-dev` and `-log` and `XASH3D_BASEDIR` (Join Game does this for GoldSrc 48 servers); a game started another way leaves the status unverified.
- A server whose protocol is unknown (no A2S reply, a damaged reply, or a protocol byte other than 48/49) no longer gets the CID test (connect 49); its ban status is decided by the IP check only.
- With Join Game on a GoldSrc 48 server the engine runs in developer mode 1 (extra console notices on screen).

### Notes
- New texts carry English placeholders in the 24 languages other than Turkish and English until they are translated.

## [2.25.0] - 2026-11-21

### Added
- **Install Compatible Engine** (spec §74): when the macOS hardware identity card says *Not supported* (engine without hardware-identity indicators, identity zero or missing, engine closed), the card offers **Install Compatible Engine** as its primary action; the official release page stays as a secondary link. The app reads only the release API first and shows a confirmation with the source (`FWGS/xash3d-fwgs`, `continuous` prerelease), the commit, the asset name and size, the engine path, the files that change (engine app + the 2 game libraries of the active game folder; identity files are only backed up), the backup location and the current masked CID.
- **CID change warning**: the confirmation says "This update may create a new identity (CID). A ban or account record on a server may not match the new identity." and must be accepted before anything is downloaded or written. After the install the card compares the identity before and after (masked CIDs only) and shows "The identity changed: before → after" when it changed.
- Install progress on the card (download bytes/total and percentage, SHA-256 check, extraction, signature check, pre-flight, backup, install, rollback), announced to VoiceOver. Cancel is offered only while downloading or extracting; once the backup starts the install completes or rolls back.
- The engine is never opened on its own: after the install the card asks you to open it once (an **Open Engine** button), quit it at the main menu and press Refresh. "Installed" is never "supported": the card says *Installed, verifying* until the core verification finds the global and game folder identities non-zero and equal (`identityRepaired` / `alreadyHealthy`).
- Failures, rollbacks (with the kept backup path), an incomplete rollback (critical), cancelled runs and leftovers are shown with their `EngineInstallFailure` code and written to the diagnostics error log (`engineInstall` area).
- Settings → Data → **Engine backups**: the backup inventory (newest 3 kept) and **Delete Older Backups…** with an explicit confirmation; a changed folder or a partial failure is shown, nothing is deleted automatically.
- `playeridentityctl engine status [--json]` (offline), `engine install-compatible [--yes] [--json]` (y/N with the CID warning on a terminal; without one `--yes` is required; JSON lines progress; exit `0` installed, `1` usage / no `--yes`, `2` failed or incomplete rollback, `3` cancelled / declined / rolled back, `4` not offered), `engine backups [--json]` and `engine backups delete --confirm <code>`.

### Limits
- **Gatekeeper**: the installed engine is ad-hoc signed. If macOS blocks its first launch, open System Settings → Privacy & Security → "Open Anyway" (for this app only) and open the engine again; the app never bypasses this warning. The behaviour on a clean macOS account was **not measured** for this release.
- **Intel Macs**: the install stays closed on x86_64 until the amd64 end-to-end gate passes; the official release page is offered instead.
- The `continuous` upstream build is a prerelease and can change; its digest is read from the release API on every install.

### Release gate
- `scripts/test-engine-installer-e2e.sh` (T-E-GE7, opt-in, arm64): the official asset end to end in a temporary HOME and target with writes to the real `/Applications`, game data and identity files denied; it must pass before a release. It also runs as the manual/scheduled `engine-e2e` workflow, never on every push.

### Notes
- The raw identity and the full CID are never shown, printed or logged; only masked CIDs.
- There is no random identity rotation and no uniqueness claim.
- New texts carry English placeholders in the 24 languages other than Turkish and English until they are translated.

## [2.24.0] - 2026-11-20

### Added
- **macOS hardware identity health** (spec §73): a new main-window card checks, read-only, whether the installed Xash3D engine shows static indicators of deriving the identity from the Mac's hardware (evidence K1–K4 in the engine binaries) and whether the raw identity is non-zero, zero, absent or unreadable. A zero identity is explained plainly: every Mac with a zero identity shares the same CID on each server. "Supported" means "non-zero identity and hardware-identity indicators found"; uniqueness itself is never claimed or verified.
- **Regenerate Identity**: when the engine supports the hardware identity but the identity is zero or missing, the card opens the engine (after a confirmation, only while it is closed) so the engine rebuilds the identity itself. The app never writes or deletes `.xash_id`, never quits the engine and does not refresh on its own.
- **Download Compatible Engine**: when the engine has no hardware identity support, the card opens only the official release page (`https://github.com/FWGS/xash3d-fwgs/releases/tag/continuous`); the app downloads and changes nothing.
- Settings → Data → **Engine app**: choose another Xash3D `.app` (validated: `.app` bundle, no symbolic links, an executable, not inside the data or identity folders — checked on both the written and the physical path, so a link or alias cannot escape it). A refused choice is shown on the card and logged.
- `playeridentityctl diagnose --macos-identity [--json]`: the same check from the command line with exit codes `0` supported, `1` unsupported, `2` unknown, `3` error; `PLAYERIDENTITYCTL_ENGINE_APP` checks another bundle. A rejected override never exits `0` (at least `2`, even when the default engine passes); the JSON separates `requested_engine_path`, `effective_engine_path`, `override_rejected` and `reject_reason`, and adds `process_state`, `package_readability` and `uniqueness_verified: false`.
- `scripts/calibrate-macos-identity.sh`: opt-in release-gate calibration against the real official upstream asset and the installed engine (isolated temporary bundle and identity fixtures outside the repo; upstream 4/4 `yes`, installed 0/4 `no`); `NOT CONFIGURED` (exit 4) keeps the gate closed instead of skipping.

### Safety (independent review, spec v2.25.0)
- The engine process state is a tri-state (`running` / `notRunning` / `unavailable`); a process list that cannot be read is never treated as "not running". While the engine runs (or its state is unknown) nothing is scanned, hashed or read and "Regenerate Identity" stays blocked; after a successful launch the engine is assumed to run until the user quits it and presses Refresh.
- Only a definite `ENOENT` counts as "missing": permission, I/O and other errors make the identity `unreadable` and the engine package `unknown` (unverifiable), never `unsupported` or a download suggestion.
- A non-zero identity without static evidence is now `unknown` (with the compatible engine suggestion), no longer `supported`.
- Structurally broken Mach-O files (load commands, sections, symbol or string tables out of bounds) are `unknown`, never `no`.
- The 3-second scan limit uses a monotonic clock and the scan stops on cancellation at every chunk; a refresh hides the previous result until the new one arrives, and a stale "Regenerate Identity" result never attaches to a newer check.
- A link refused by the allowlist is shown and logged, never silently ignored.
- The process state is taken before an engine override is validated: while the engine runs (or its state is unknown) no bundle, `Info.plist` or binary is read and the requested path is only reported lexically (`engine_path_validated: false`). The full refresh also keeps an unknown process state unknown.
- An identity file reached through a user link in a parent folder (`~`, `~/.config`, `~/.local`, the game folder) is `unreadable`, not followed; system aliases such as `/var` are not links.
- Mach-O checks also reject zero or inconsistent command totals, unaligned command sizes and non-empty file-backed sections or tables at offset 0; a `libxash.dylib` that is not a regular file, or an executable without an execute bit, makes the package unverifiable / not executable.
- A cancelled check (new Refresh or a cancelled CLI command) never reads the identity; a successful "Regenerate Identity" launch marks the engine as running even when its status line belongs to an older check.

### Notes
- The raw identity and the full CID are never shown, printed or logged by this feature; only a state label and a masked CID.
- There is no random identity rotation: the identity comes from the hardware, so the same Mac recreates the same identity.
- New and changed texts carry English placeholders in the 24 languages other than Turkish and English until they are translated.

## [2.23.0] - 2026-11-18

### Added
- **Read-only RCON console** (spec §72): read a server's player list, IP list and bans over RCON with fixed read-only commands (status, stats, listip, banlist, users). There is no free-text input and no write command.
- The RCON password lives only in the Keychain; it is never written to `profile.json`, the sync file, reports or logs, and a dedicated test proves it.
- The console is localized into all 26 languages.

### Notes
- RCON is plain UDP; the interface warns that the password travels unencrypted.

## [2.22.0] - 2026-11-18

### Added
- **Folder-based sync** (spec §71): keep profiles, servers, watched servers, notes and preferences in sync through `playeridentity-sync.json` in a folder you choose (iCloud Drive, a network disk or USB). Records merge by last write, deletions propagate, writes are atomic and a damaged remote file is kept aside instead of overwriting local data.
- **Privacy by design**: ban-list tokens, RCON passwords, CIDs, history and metrics are never written to the sync file, and the interface states that the file is unencrypted plain JSON.

### Notes
- No CloudKit or App Group is used; the file lives in a folder you control.

## [2.21.0] - 2026-11-18

### Added
- **Server browser** (spec §70): query the GoldSrc master server, enrich results with A2S_INFO (map, players, ping, password), then filter and sort them; add a server, diagnose it or refresh it from the list. Addresses are cached in memory for five minutes and on disk for 24 hours (addresses only).
- The browser is localized into all 26 languages.

## [2.20.0] - 2026-11-18

### Added
- **Ban-expiry reminders** (spec §69.1): a timed ban from the ban record schedules a notification ten minutes before it ends and once when it ends, with quiet-hours deferral, per-server opt-out and no duplicate alerts.
- **WidgetKit widget** (spec §69.2): small and medium widgets show the overall status, a shortened CID and your first servers with their ban state, fed by a local snapshot (no IP addresses, no network from the widget).
- Both features are localized into all 26 languages.

### Notes
- Expiry reminders are planned while the app runs; nothing is scheduled while it is closed (documented limit).

## [2.19.0] - 2026-11-17

### Added
- **Server details** (spec §68.1): player list (name, score, time) and searchable server rules via A2S_PLAYER/A2S_RULES, with a `passwordProtected` verdict when `sv_password` is set.
- **Ban record lookup** (spec §68.2): per-server JSON endpoint (`{cid}`/`{ip}` template, optional Keychain token) showing reason, admin, start and remaining time; the unban message is enriched and errors are surfaced.
- **VPN guidance** (spec §68.3): explains that changing the VPN cannot lift a CID ban but may help against an IP ban.

## [2.18.0] - 2026-11-17

### Added
- **CLI diagnosis tools** (spec §67): `diagnose`, `trend` and `report` commands with `--json` (`schemaVersion: 1`) and exit codes `0/4/1/2/3`, so the app can be automated from scripts.
- **Launch the game with logging**: one button opens Xash3D with `-condebug` and confirms when `qconsole.log` appears.
- **Launch summary**: if a server collected two or more ban verdicts in the last seven days, the main window opens with a summary card (dismissible for the day).
- **Spotlight indexing**: servers are searchable in Spotlight and open the matching detail view.

## [2.17.1] - 2026-11-17

### Fixed
- **Right-to-left layout now follows the app language** (not the system language): selecting Arabic or Persian mirrors the whole interface even on an English macOS.
- **Long labels are guarded by a test**: 26 languages are checked against a 190 pt label width, and four translations were shortened (pt/el/uk "copy raw ID", ru "connection diagnosis").

### Changed
- Release notes are generated from `CHANGELOG.md` by `scripts/release-notes.sh` (screenshots and SHA-256 included), so every release body stays consistent.

## [2.17.0] - 2026-11-14

### Added
- **26 languages** (spec §62.2): Azerbaijani and Vietnamese join the interface, so the app now matches cybokron.com exactly — every string (977 keys), every Siri phrase and every bundle name is localized.

## [2.16.0] - 2026-11-14

### Added
- **Siri and Shortcuts phrases in 24 languages** (spec §62.1): every App Intent phrase is now localized, with a `--check` gate that verifies keys, empty values and the `${applicationName}` placeholder.

### Fixed
- **History writes are serialized** (spec §63.1): concurrent `load`, `append` and `compact` no longer race, so rows written during a refresh are kept. Covered by two regression tests.

## [2.15.0] - 2026-11-14

### Added
- **Diagnosis trend in the ban matrix** (spec §66): a "Last 7 days" column shows the run count and the dominant verdict per server (`3 · CID ban`), included in CSV and copy output.
- **Range-ban alert**: a `rangeBanned` verdict explains that the ban covers the whole `/24`–`/16` range and that renewing the IP is not enough; the notification carries a "Copy Unban Message" action.
- **Diagnosis history in reports**: shared Markdown reports now include a "History (last 10 runs)" table and the selected window.
- **Shortcuts actions**: "Diagnose Server" and "Copy Diagnosis Report" App Intents with localized Siri phrases.
- All new strings are localized into 24 languages.

## [2.14.0] - 2026-11-13

### Added
- **Diagnosis trend** (spec §65): per-server summary of past diagnoses over 7 days / 30 days / all time — run count, verdict counts and a colour strip of the last 10 runs, derived from history with no extra storage.
- **Diagnose from the menu bar**: a per-server "Diagnose" action shows progress inline, then the verdict and duration (`CID ban · 1.2 s`); ban verdicts post a single notification that respects quiet hours and per-server settings.
- Diagnostics strings for both features are localized into all 24 languages.

## [2.13.0] - 2026-11-13

### Added
- **Connection diagnosis** (spec §64): a one-click, step-by-step probe (DNS → A2S_INFO → getchallenge → connect 49) that ends in a plain-language verdict — server offline, DNS failure, timeout, protocol mismatch, IP ban, CID ban, range ban, unverified CID, VPN conflict or checks disabled — with suggested actions.
- **Engine log evidence** (read-only): reads the tail of `qconsole.log`/`console.log`, matches known engine errors and lets a direct engine message override the probe verdict.
- **Shareable diagnosis report**: masked Markdown (CID and IP shortened) that can be copied or saved, for pasting into a forum or an admin message.
- Diagnostics strings are localized into all 24 languages.

### Changed
- The l10n toolchain covers all 24 languages (`tools/l10n/<lang>.json`), with `--check` and `--add` and a CI gate.

## [2.12.0] - 2026-11-13

### Added
- **24 languages** (spec §62): the full interface is localized into the same 24 languages as cybokron.com — `tr, en, de, fr, es, it, pt, nl, sv, pl, cs, ro, hu, el, bg, uk, ru, ar, fa, hi, zh-Hans, ja, ko, id` — with 857 keys per language, native language names in Settings, `en` fallback for missing keys and RTL support for Arabic and Persian. A parity gate (`tools/check-l10n-parity.sh`) verifies keys and format placeholders.
- **Multiple profiles** (spec §61): `profiles` + `activeProfileID` in `profile.json`, migration to `Default`, toolbar picker, Settings list (add/rename/delete/default), re-resolution on switch, profile tags on history and metrics rows.
- **Ban-list template library** (spec §59): SourceBans++, AMXBans, HLstatsX and generic CID/IP templates, placeholder validation, "apply to all servers".
- **Menu bar quick actions** (spec §60): status line, copy CID/raw identity, per-server submenu, inline confirmation, clipboard errors recorded.
- **Turkish feature reference** (`docs/FEATURES.tr.md`).

### Fixed
- Update verification now survives an unavailable `spctl` (falls back to `codesign`), tolerates line-ending and casing differences, and never accepts `rejected`.
- Data backups before a version change report skipped files as a `partial` backup and ask for confirmation instead of failing silently.
- The settings-import preview and the applied result now agree on `dataRoot` (`skippedFields`).

## [2.10.3] - 2026-11-13

### Added
- **English feature reference** (`docs/FEATURES.md`): a detailed walkthrough of every window, CLI command, URL scheme, notification rule, backup format, accessibility behaviour and privacy model.
- **Live screenshots** in `docs/screenshots/` (main window light/dark, history, metrics, ban matrix, settings, backup & restore, updates, per-server notifications) plus a 1024 pt app icon.

### Changed
- The app's visible name is now **Cybokron Player Identity** (Turkish: **Cybokron Oyuncu Kimlik Kartı**): Dock, menu bar, window title, Finder, the CLI messages and the Homebrew cask name. The bundle identifier (`tr.ercanatay.playeridentity`), the `PlayerIdentity.app` file name, the data folder and the repository stay the same, so updates, settings and the Homebrew cask keep working.
- README now leads with the app icon and a screenshot gallery, and links to the feature reference.

## [2.10.2] - 2026-11-12

### Changed
- Test suite grows to 730 tests.
- README describes the deploy-key tap sync (`TAP_DEPLOY_KEY`) instead of a token-free tap.

### Fixed
- `errors.json` is now created empty (`[]` list) at launch when missing, so diagnostics always include it; an existing file is never overwritten.

## [2.10.1] - 2026-11-12

### Added
- Persistent `errors.json` error log (last 50 entries), written atomically; diagnostics report its state as `errorLogStatus`.
- Tap flow that no longer requires a `TAP_TOKEN`.

### Changed
- Test suite grows to 727 tests.

## [2.10.0] - 2026-11-12

### Added
- CLI backup, restore, servers and diagnostics commands in `playeridentityctl`.
- `playeridentity://` URL scheme.
- `errors.json` in the diagnostic bundle.
- Keyboard and VoiceOver accessibility improvements.
- Per-server notification thresholds.
- CodeQL, Dependabot and secret scanning; release cask verification.

### Changed
- Test suite grows to 720 tests.

## [2.9.3] - 2026-11-12

### Added
- CLI `update --check` and `update --install` (with `--yes`, `--app`, `--json`); documented exit codes.

### Fixed
- Stricter dataRoot symlink and preview validation.
- Updates must pass Gatekeeper as `Notarized Developer ID`.

## [2.9.2] - 2026-11-12

### Fixed
- Automatic backup and restore run in the background; failures are reported.
- Update checks use timeouts; stuck updaters are killed (SIGKILL).
- Updates are verified with Gatekeeper before install.
- Backup manifest counters are verified; old manifests are pruned by modification time.
- `autoBackupEnabled` is respected in archives.
- Settings import is locked against concurrent runs and reports its result.
- Pre-downloaded update files are cleaned up.
- Installation blocking shows the reason.

## [2.9.1] - 2026-11-11

### Fixed
- Toolbar overflow: flexible title and compact toolbar layout when space is tight.
- Restore now rolls back on failure; missing backups are warned about.
- Erase is locked and partial deletes are guarded.
- Unsaved changes prompt before closing.
- Automatic backup errors, appeal reminders, relaunch errors and cancel/error messages are reported instead of failing silently.

## [2.9.0] - 2026-11-11

### Added
- Add servers from URLs (GameTracker, `steam://connect`) or pasted `host:port` lists, with preview and duplicate/invalid detection (up to 100 entries per import).


## [2.7.0] - 2026-11-10

### Changed
- Redesigned History, Ban Matrix and Metrics windows to match the main window's design language
  (new toolbar, filter chips, narrow-width behaviour, metrics chart card).

## [2.6.0] - 2026-11-10

### Added
- Reset Settings and Erase All Data in Settings.

### Changed
- Redesigned main window and Settings following the Claude Design handoff (light and dark, TR/EN).

## [2.5.0] - 2026-11-10

### Added
- Settings and server export/import (Settings only or Settings + servers; merge or replace).
- Design briefs for the UI redesign.

## [2.4.0] - 2026-11-10

### Added
- Homebrew cask distribution.
- Previews for downloaded models.
- Notification categories and quiet hours.

## [2.3.0] - 2026-11-09

### Added
- Watched servers with change notifications (ban changes, online/offline, map changes).
- Multi-source model catalogue.
- Userconfig override removal (remove `name`/`model` override lines, with backup).

## [2.2.2] - 2026-11-09

### Changed
- Formatted release notes in the update sheet.

## [2.2.1] - 2026-11-09

### Added
- Metrics sampling for Fix and CLI runs.
- Expanded Shortcuts phrases.
- UI smoke test.

## [2.2.0] - 2026-11-09

### Added
- Appeal tracking with reminders.
- Interfaces/VPN information.
- Ban matrix.
- Metrics charts.
- Ban-list URL.
- Diagnostics bundle.
- App Intents (Shortcuts and Siri).

## [2.1.0] - 2026-11-09

### Added
- Runtime language selector (Turkish / English).

## [2.0.0] - 2026-11-09

### Added
- Join game (`+connect`).
- Menu bar item and launch at login.
- Server groups and favourites.
- Notes and appeals.
- Share card (1200×630 PNG with CID and QR code).
- `playeridentityctl` command-line tool.

## [1.2.1] - 2026-11-09

### Fixed
- Clean termination of the app during an update.

### Changed
- Unified manual update check.

## [1.2.0] - 2026-11-09

### Added
- In-app updates and downgrade, with data backup before installing an older version.

## [1.1.0] - 2026-11-09

### Added
- Developer ID signing and notarization.
- First public release.

## [1.0.0] - 2026-11-08

### Added
- Initial release.

[2.23.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.23.0
[2.22.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.22.0
[2.21.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.21.0
[2.20.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.20.0
[2.19.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.19.0
[2.18.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.18.0
[2.17.1]: https://github.com/ercanatay/player-identity/releases/tag/v2.17.1
[2.17.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.17.0
[2.16.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.16.0
[2.15.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.15.0
[2.14.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.14.0
[2.13.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.13.0
[2.12.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.12.0
[2.7.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.7.0
[2.6.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.6.0
[2.5.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.5.0
[2.4.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.4.0
[2.3.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.3.0
[2.2.2]: https://github.com/ercanatay/player-identity/releases/tag/v2.2.2
[2.2.1]: https://github.com/ercanatay/player-identity/releases/tag/v2.2.1
[2.2.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.2.0
[2.1.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.1.0
[2.0.0]: https://github.com/ercanatay/player-identity/releases/tag/v2.0.0
[1.2.1]: https://github.com/ercanatay/player-identity/releases/tag/v1.2.1
[1.2.0]: https://github.com/ercanatay/player-identity/releases/tag/v1.2.0
[1.1.0]: https://github.com/ercanatay/player-identity/releases/tag/v1.1.0
[1.0.0]: https://github.com/ercanatay/player-identity/releases/tag/v1.0.0
