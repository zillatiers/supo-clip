# Modified build — Get More Ram (fork of iamgasgass/getmoreram nightly 2026-12-07)

Source base: `iamgasgass/getmoreram` @ `96be87a2619186e32780dd898e3cc20db7de28e7`.

## What changed

### `GetMoreRam/AnisetteDataHelper.swift`

- **Auto-checking server list.** New `UserDefaults` keys:
  - `AnisetteAutoSelect` (Bool, default `true`) — when on, every sign-in probes the
    configured servers in priority order and locks the first healthy one.
  - `AnisetteServerList` (String, newline separated URLs) — registered default is
    the built-in list with `ani.jkcoxson.com` / `mac-ani.jkcoxson.com` first, then
    the official SideStore `servers.json` endpoints.
  - The single `AnisetteServer` URL still wins first when set (deduped against the list).
- **Probing.** `probeAll` runs `GET /v3/client_info` concurrently (8 s timeout each,
  ephemeral sessions) and treats HTTP 200 + non-empty `client_info` & `user_agent`
  as healthy. Every probe result is written to the sign-in log (`[OK]` / `[FAIL] <reason>`).
- **Failover.** If provisioning / `get_headers` fails on a healthy server, the helper
  moves to the next healthy one, clears the cached `adi.pb` (it is bound to the server
  that provisioned it), resets the cached client identity, and retries from scratch.
- **Client-Info repair.** `repairClientInfo` collapses whitespace/newlines, restores a
  missing leading `<` and a missing `>` on the first field. `sanitizeClientInfo` rewrites
  lowercase `<macOS;` to `<Mac OS X;` — Apple's GSA edge returns HTTP 503 for the
  lowercase token, which is what the jkcoxson servers advertise.
- **Defaults registered.** `registerDefaultPreferences()` (called from `GetMoreRamApp.init`)
  registers `AnisetteUseCustomClientInfo = true` and
  `AnisetteCustomClientInfo = "<Mac15,7> <Mac OS X;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"`.
  Registered defaults never overwrite values the user already stored; a malformed stored
  override is repaired on use in `fetchClientInfo`.
- **UTC date fix.** `extractAnisetteData` v3 previously formatted `date` with
  `TimeZone.current` plus a literal `Z`, skewing the timestamp by the UTC offset.
  It now uses UTC. `timeZone` has a `"GMT"` fallback.
- **Robust JSON parsing.** `get_headers` responses are parsed as `[String: Any]` and
  numbers are stringified (`X-Apple-I-MD-RINFO` may come back as a JSON number).
- **Retries.** `dataWithRetry` retries `URLError` transients (-1001, -1004, -1005, -1006,
  -1009, -1200, …) up to 3 times with 1 s / 2 s backoff on every Apple HTTP call
  (lookup, start/finish provisioning, `get_headers`, `client_info`). Provisioning WS
  sessions retry up to 3 times on transient errors. Task cancellation is propagated
  as `CancellationError`.
- **Timeouts.** WebSocket handshake timeout raised from 5 s to 30 s; HTTP requests use
  20 s (12 s for `client_info`).
- **GetHeadersError.** Any `GetHeadersError` now clears `adi.pb` and re-provisions once
  on the same server (guarded against loops) instead of only on `-45061`.
- **No force unwraps** on `url`, `clientInfo`, `mdLu`, `deviceId` in request building;
  `fetchClientInfo` re-runs before requests if the identity got cleared.

### `GetMoreRam/SettingsView.swift`

- New **Auto-Check Server List** toggle, **SERVER LIST** editor (one URL per line),
  **Check Servers** button with per-server `[OK]`/`[FAIL]` results, and **Reset List**.
- Customize Client Info default value flipped to `true` to match the registered default.

### `GetMoreRam/GetMoreRamApp.swift`

- Calls `AnisetteDataHelper.registerDefaultPreferences()` in `init()`.

### Optional patch

- CI runs `scripts/patch-stossign.py` (best effort) so the existing **Custom User-Agent**
  setting also applies to StosSign's GrandSlam and 2FA requests. When the override is
  off, StosSign's stock User-Agents are unchanged.
