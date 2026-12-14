# SupoClip Self-Host — iOS client

A thin SwiftUI + `WKWebView` client for a SupoClip instance you run yourself.
There is no billing in this build: self-hosted SupoClip reports
`monetization_enabled: false` (see `backend/src/services/billing_service.py`),
so plans, minute allowances and upgrade prompts never render.

This is **not** a patched copy of the App Store app and it does not talk to
`supoclip.com` unless you point it there. The paywall on the hosted service is
server-side; no client can remove it. The self-hosted server has none.

## Build locally (macOS)

```bash
brew install xcodegen
cd ios
xcodegen generate
open SupoClipSelfHost.xcodeproj
```

Set your signing team in the target's Signing & Capabilities tab, then run on
a device.

## Build the IPA in GitHub Actions

`.github/workflows/ios-ipa.yml` runs on `macos-14` and produces an **unsigned**
`SupoClipSelfHost-unsigned.ipa` artifact:

- manually: Actions → *iOS unsigned IPA* → Run workflow
- automatically: on a push that touches `ios/**`, or when a release is published

Sideload the artifact with AltStore, SideStore or Sideloadly using your own
Apple ID (7-day free provisioning), or sign it with your developer certificate.

### Signing

The workflow always ships an unsigned IPA on purpose — no certificate belongs in
CI for a personal build. To produce a signed IPA, run the archive/export steps
on a Mac with your certificate installed:

```bash
xcodebuild -project SupoClipSelfHost.xcodeproj \
  -scheme SupoClipSelfHost -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/SupoClipSelfHost.xcarchive archive
xcodebuild -exportArchive -archivePath build/SupoClipSelfHost.xcarchive \
  -exportPath build/export -exportOptionsPlist ExportOptions.plist
```

`ExportOptions.plist` needs `method` (`development` or `ad-hoc`),
`teamID`, and `signingStyle` set to `manual`.

## What the client does

- stores the server URL in `@AppStorage`
- persistent cookies, so the server session survives restarts
- camera/microphone/photo-library access for uploads
- inline video playback, pull to refresh, back/forward gestures
- `target="_blank"` links load in place; non-http schemes open in the system
- downloads (mp4 exports) land in **Files › On My iPhone › SupoClip Self-Host › Downloads**
- JavaScript alert/confirm/prompt are bridged to native dialogs

`NSAllowsArbitraryLoads` is on so a LAN server on plain HTTP works. Remove it if
you only ever use HTTPS.

## Attribution

Based on SupoClip. [Original repository](https://github.com/FujiwaraChoki/supoclip) · [Official website](https://www.supoclip.com/)
