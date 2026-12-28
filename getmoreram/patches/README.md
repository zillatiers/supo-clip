# StosSign integration patch

`StosSign` is consumed as a Swift Package Manager dependency, not stored in this repository. The script `scripts/patch-stossign.py` patches the resolved package checkout (`01dd7bc`) before compilation:

- `sendAuthenticationRequest` sends the current Xcode-style GsService2 header set (Xcode bundle headers + `<MacBookPro17,1> <Mac OS X;27.2.1;26B131>` Client-Info + `akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0` User-Agent). Apple rejects the stock AuthKit fingerprint at `o: init` with `ec -20970`; this set returns `ec 0`. HTTP status is checked before plist parsing.
- `makeTwoFactorCodeRequest` reuses that header set plus anisette headers and `X-Apple-Identity-Token`. The trusted-device send checks HTTP status, the `security-code` header is applied with `setValue`, and validate responses are parsed from `Status` or top level.
- `requestSMSTwoFactorCode` is rewritten to Apple's current JSON flow: `GET /auth` → `PUT /auth/verify/phone` → `POST /auth/verify/phone/securitycode` (HTTP 412 challenge = already-active code, `-21669` = incorrect code).

The script is idempotent (marker `getMoreRamGSAHeaders`) and exits non-zero if any anchor or output marker is missing, so CI fails instead of shipping an unpatched login. After changing the StosSign dependency revision, inspect `Sources/StosSign_Auth/Authentication.swift` and refresh the anchors in the script. Run after resolving packages and before compiling:

```sh
xcodebuild -resolvePackageDependencies -project GetMoreRam.xcodeproj -scheme GetMoreRam
./scripts/patch-stossign.sh
```

This is a source patch for the external package, not a vendored fork. The CI workflow runs it automatically. It does not implement SideStore's on-device Anisette/ODA provisioning backend; this project still provisions through a compatible remote Anisette v3 service.
