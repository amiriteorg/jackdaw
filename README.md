<img src="assets/icon.svg" width="64" height="64" alt="">

# Jackdaw

Field capture for journalists. An iPhone app that records photos, video and audio
with as little processing as the hardware allows, and signs every capture with
[C2PA Content Credentials](https://c2pa.org) the moment it is made. The aim is to
capture reality, and to be able to prove later that it was not changed.

Jackdaw is the field companion to [Darkh](https://github.com/amiriteorg/darkh), the OSINT
workbench that traces a claim back to the earliest material it can find. Darkh works
backwards from what was posted; Jackdaw makes first-hand originals that carry their own
proof from the moment of capture.

## What it does

| | Capture | Signed as |
|---|---|---|
| **Photo** | Bayer RAW sensor data (not ProRAW, which is computational). Single-exposure JPEG where RAW is unavailable. Flash and distortion correction off. | DNG / JPEG |
| **Video** | Physical wide camera, stabilization off (it crops and warps frames), ProRes 422 HQ where the device has it, otherwise HEVC, 4K. | QuickTime |
| **Dictaphone** | Uncompressed 24-bit / 48 kHz PCM in `.measurement` mode: no automatic gain, noise suppression or voice processing. Keeps recording with the screen locked. | WAV |
| **Transcription** | On-device speech recognition only; it refuses rather than send audio to a server. Bound to the recording by its SHA-256. | (sidecar) |
| **Verify** | Check the Content Credentials of any file (from Files, from Photos as the original bytes, or sent with *Open in…*): intact or altered, who signed it, what it declares, including AI generation. Exports a JSON report; stores nothing. | |
| **Export** | Evidence bundle (zip): the signed originals byte for byte, `SHA256SUMS`, the signer's certificate chain, each file's Content Credentials as JSON, metadata and custody log, transcripts, and a README telling the recipient how to verify. | |

**Built for speed.** The app opens on the viewfinder. One shutter, three modes
(swipe or tap). Pressing the shutter hands the file to a durable on-disk inbox and
returns immediately; signing happens behind it, so you can keep shooting.
Siri and Shortcuts can open the app straight into the dictaphone and start recording,
which also works from the Action button.

**From the lock screen.** The *Jackdaw Capture* control (Control Center, lock screen or
Action button) opens Jackdaw's camera over the lock screen without unlocking. That camera
can't reach the signing key, so it saves each capture with its SHA-256; at the next unlock
the app checks the hash, then signs, and records both in the manifest and custody log.

**Protection.** An optional PIN guards the evidence list, export and settings; capture
never waits for it. A **duress PIN** unlocks normally after silently erasing every
capture and the signing key, and *Erase everything now* does the same on demand.

## How signing works

- **Key.** A P-256 key created in the **Secure Enclave** on first launch. It never
  leaves the device, is not backed up or synced, and is usable only while the device is
  unlocked. Where there is no Secure Enclave (the Simulator) a software key is used, and
  the app shows this.
- **Certificate.** A self-issued chain for that key. Validators will report the signer as
  *untrusted* because it is not on the C2PA trust list. That is about who vouches for
  the signer, not about tampering: any change to the content still breaks the signature.
  Replacing it with a certificate from a trust-list CA is the upgrade path.
- **Manifest.** `c2pa.created` with IPTC `digitalCapture`, plus a
  `com.amiriteorg.jackdaw.capture` assertion: capture time, device model, OS, capture
  pipeline settings (RAW or not, codec, ISO and exposure, audio mode), and location
  *only if you turned it on*.
- **Timestamp.** Optional RFC 3161 countersignature (default
  `http://timestamp.digicert.com`; it receives a hash, never media). Offline, the
  capture is signed without one and the custody log records it.
- **Locked device.** A recording stopped from the lock screen waits in the inbox (on disk,
  surviving an app kill) and is signed at the next unlock. The unsigned file is deleted
  once its signed copy is stored.

**Privacy defaults.** Location is off. The certificate names no one ("Jackdaw Field
Device") unless you change it, because it travels inside every file you sign. Evidence
is excluded from iCloud backup and stored with iOS data protection
(`completeUnlessOpen`).

## Layout

```
App/                      SwiftUI app (iOS 18+)
  Verify/                 verify any file
  Security/               app PIN, duress PIN
  Capture/                camera pipeline, capture screen
  Dictaphone/             PCM recorder, on-device transcriber
  Library/                evidence list, detail, verification, export
  Settings/
  Shared/                 app model, settings, location, App Intents
Extensions/
  LockedCapture/          camera over the lock screen (LockedCameraCapture)
  Controls/               Control Center / lock screen / Action button control
  Shared/                 the capture intent all three targets share
Packages/JackdawKit/      JackdawKit: signing, verification, store, inbox, export, wipe
                          JackdawCore: models and hashing, no C2PA (used by the extension)
project.yml               XcodeGen spec (the .xcodeproj is generated, not committed)
```

## Build

Requires Xcode 26.4+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
make test       # JackdawKit tests: real C2PA signing of JPEG, DNG, WAV, MOV; tamper detection
make project    # generate Jackdaw.xcodeproj
make open       # open in Xcode; set your team to run on a device
```

The camera and Secure Enclave need a physical iPhone. The Simulator runs the dictaphone,
library and signing (with a software key).

## Verify a file without the app

```sh
shasum -a 256 -c SHA256SUMS          # inside an exported bundle
c2patool photo-20261206-221500Z.dng  # https://github.com/contentauth/c2pa-rs/tree/main/cli
```

or drop the file on <https://contentcredentials.org/verify>.

## Status

Early. See [docs/roadmap.md](docs/roadmap.md).
