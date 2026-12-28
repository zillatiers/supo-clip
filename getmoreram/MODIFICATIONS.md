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
  `AnisetteCustomClientInfo = "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"`.
  Registered defaults never overwrite values the user already stored; a malformed stored
  override is repaired on use in `fetchClientInfo`.
- **Identity migration.** `migrateClientIdentityIfNeeded()` (run once from
  `registerDefaultPreferences`) bumps the revision key `AnisetteClientIdentityRevision`
  to `2` and replaces any stored legacy 27.0 identity (`<Mac15,7> <Mac OS X;27.0;26A5378j> …`,
  also matched by `26A5378j` / `;27.0;`) with the new default, re-enabling the custom
  override. Apple answers `-22410` at GsService2 when the Xcode bundle headers travel with
  the old 27.0 Client-Info. (v4 drops this cached `adi.pb` too — see the identity purge below.)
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

### StosSign patch (`scripts/patch-stossign.py`)

CI runs the script against the resolved `StosSign` SPM checkout (pinned `01dd7bc`) after
`-resolvePackageDependencies` and before the archive. A missing anchor now fails the build
(no `continue-on-error`), so an upstream drift cannot ship an unpatched login.

- **GsService2 header fingerprint.** `sendAuthenticationRequest` sends the Xcode bundle
  header set (`X-Apple-Client-App-Name: Xcode`, `X-Apple-I-Client-Bundle-Id:
  com.apple.dt.Xcode`, `X-Xcode-Version: 27.0 (27A5218g)`, `X-Apple-App-Info:
  com.apple.gs.xcode.auth`, `X-Apple-I-SRL-NO: C02000000000`) plus
  `X-Mme-Client-Info: <MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>`
  and `User-Agent: akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0`. Apple's old AuthKit
  fingerprint (StosSign stock) is answered with HTTP 200 / `ec -20970` ("Your account
  information was entered incorrectly.") at `o: init`; this set returns `ec 0` with
  `s/B/i/c/sp` (verified live against GsService2). HTTP status is checked before parsing.
- **2FA headers.** `makeTwoFactorCodeRequest` reuses the same header set plus
  `X-Apple-Identity-Token` (base64 `dsid:idmsToken`), `X-Apple-I-MD`, `X-Apple-I-MD-M`,
  `X-Apple-I-MD-LU`, `X-Apple-I-MD-RINFO`, `X-Mme-Device-Id`, client time/locale/timezone.
  Trusted-device send now checks HTTP status; the `security-code` header is set via
  `setValue`; validate responses are parsed from `Status` or top level.
- **SMS 2FA flow.** The legacy XML `/auth/verify/phone/put?mode=sms` flow is replaced with
  the current JSON flow: `GET https://gsa.apple.com/auth` (read `trustedPhoneNumbers[0].id`)
  → `PUT /auth/verify/phone` `{"phoneNumber":{"id":…},"mode":"sms"}` (HTTP 412 challenge
  treated as an already-active code) → `POST /auth/verify/phone/securitycode`
  `{"securityCode":{"code":…},"phoneNumber":{"id":…},"mode":"sms"}`; `-21669` maps to
  `incorrectVerificationCode`.
- **User-Agent override no longer applies to StosSign.** The v2 `AnisetteCustomUserAgent`
  hook was removed — the GSA header set above is fixed and independent of Settings.

## v4 — `-29004` "possible environment mismatch"

Live probe (`probe_v4c.mjs`, 2026-12-28, fresh identities against `ani.iloader.app`
+ GsService2 `o:"init"`):

| provisioning headers | init Client-Info | init result |
|---|---|---|
| plain `buildAppleRequest` (no Xcode headers/serial) | 27.2.1;26B131 | `-29004` environment mismatch |
| plain `buildAppleRequest` (no Xcode headers/serial) | 26.2.2;25C56 | `-29004` environment mismatch |
| Xcode headers + `X-Apple-I-SRL-NO: C02000000000` | 27.2.1;26B131 | `ec 0` (`B` present) |
| Xcode headers + `X-Apple-I-SRL-NO: C02000000000` | 26.2.2;25C56 | `ec 0` (`B` present) |

Apple stamps the anisette identity with the environment it was provisioned in.
Identities minted from the plain lookup headers get refused at GsService2 `init`
with `-29004`; Client-Info 27 vs 26 is irrelevant once the provisioning headers
carry the Xcode set. (Matches isideload's `base_headers`.)

### `GetMoreRam/AnisetteDataHelper.swift`

- **`xcodeAppHeaders`** — the five Xcode bundle headers (`X-Apple-Client-App-Name:
  Xcode`, `X-Apple-I-Client-Bundle-Id: com.apple.dt.Xcode`, `X-Xcode-Version:
  27.0 (27A5218g)`, `X-Apple-App-Info: com.apple.gs.xcode.auth`,
  `X-Apple-I-SRL-NO: C02000000000`). `buildAppleRequest` now sets them on every
  provisioning request (lookup GET, start/finish provisioning POST) and
  `Accept: text/x-xml-plist`.
- **Identity purge** — `migrateAnisetteIdentityIfNeeded()` runs once from
  `registerDefaultPreferences()` on launch; key `AnisetteIdentityRevision` < 3
  clears cached `adi.pb` + `identifier` in the keychain and sets it to 3. Any old
  identity minted by earlier builds would keep failing with `-29004`; the next
  sign-in provisions a fresh one with the Xcode headers.
- **`rotateAnisetteIdentity()`** — clears `adi.pb`, `identifier`, the cached
  client identity (`resetClientInfo()`) and the one-shot reprovision guard, so
  the next `getAnisetteData()` runs a complete provisioning session.

### `GetMoreRam/LoginViewModel.swift`

- **`-29004` rotate-and-retry.** `authenticate()` loops up to
  `maxAnisetteIdentityAttempts` (12). On `AppleAPIError.customError` with
  `code == -29004` or a message containing `-29004` (or any error string that
  does), it logs `Apple refused this anisette identity (-29004 environment
  mismatch); provisioning a fresh one (n/12)`, calls `rotateAnisetteIdentity()`
  and re-provisions + retries. Cancellation and every other error propagate as
  before.
