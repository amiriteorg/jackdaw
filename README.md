<img src="assets/icon.png" width="64" height="64" alt="">

# Jackdaw

An iPhone camera and recorder that keeps photos, video and audio as close to the sensor
and microphone as the hardware allows, and signs every capture with
[C2PA Content Credentials](https://c2pa.org) the moment it is made, so it can later be
shown not to have changed.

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
| **Verify & Inspect** | Check Content Credentials of any file (Files, Photos as original bytes, or *Open in…*), inspect deep EXIF/TIFF/IPTC/GPS metadata with anomaly checks, view Error Level Analysis (ELA) and 2D high-frequency noise maps, verify solar shadow azimuths with SunCalc, extract video keyframes, and check 5-second WAV PCM chunk hashes. Exports a JSON report; stores nothing. | |
| **Export** | Signed export (zip): the signed originals byte for byte, `SHA256SUMS`, the signer's certificate chain, each file's Content Credentials as JSON, metadata and history, transcripts, and a README telling the recipient how to verify. | |

**Professional tools, out of the way.** Tap to focus, hold for AE/AF lock, drag for
exposure compensation; pinch to zoom across the lenses (each frame from one physical lens,
recorded with the capture); the volume buttons as a shutter; a framing
grid with a horizon level; storage left shown as recording time. The tags along the top are
controls: format, location and a focus lock change there, without opening Settings. While recording: markers (signed into the
manifest, and seekable later), a discreet mode that blacks out the screen, and a level
meter. The Dynamic Island and Lock Screen show the recording with Mark and Stop.

**Sequence.** Every capture signed on a device carries a sequence number and the hash of
the capture signed before it, inside its signed manifest. The library shows whether the
sequence is unbroken, where captures were removed, and any link that doesn't match.

**Viewer.** A full-screen gallery across the library: swipe between items, a filmstrip to
jump, pinch or double-tap to zoom where you touch (full resolution once zoomed), video with
frame stepping and audio with a waveform scrubber; markers jump to their moment. Each item's
hash and signature are re-checked as it opens.

**Covered copies.** Paint over faces, number plates or text in a photo (Vision finds faces
and text to start from; drag to add more) and save the result as a new signed JPEG. The
cover is opaque black, not blur. The copy carries none of the source's metadata, and its
manifest names the source by SHA-256 only, not as an ingredient: an ingredient would embed
the source's whole manifest (location, device, thumbnail). The original stays untouched, and
the copy takes no place in the sequence.

**Folders and stars.** File items under a folder and star the key ones; filter by either,
select (in the list or the grid), export. Folders and stars are listed in exports and are not
part of any signed file.

**Nothing lost.** A recording cut off by a crash or a dead battery is repaired at the next
launch (WAV header sizes rewritten; samples untouched) and signed, marked as recovered.

**Built for speed.** The app opens on the viewfinder. One shutter, three modes
(swipe or tap). Pressing the shutter hands the file to a durable on-disk inbox and
returns immediately; signing happens behind it, so you can keep shooting.
Siri and Shortcuts can open the app straight into the dictaphone and start recording,
which also works from the Action button.

**From the lock screen.** The *Jackdaw Capture* control (Control Center, lock screen or
Action button) opens Jackdaw's camera over the lock screen without unlocking. That camera
can't reach the signing key, so it saves each capture with its SHA-256; at the next unlock
the app checks the hash, then signs, and records both in the manifest and the history.

**Protection.** An optional PIN guards the library, export and settings; capture never
waits for it. A **second PIN** opens the app with the library and signing key cleared,
and *Hold to clear everything* does the same on demand. The interface avoids wording that
draws attention, and the on-disk store is plainly named.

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
  `org.amirite.jackdaw.capture` assertion: capture time, device model, OS, capture
  pipeline settings (RAW or not, codec, ISO and exposure, audio mode), and location
  *only if you turned it on*.
- **Timestamp.** Optional RFC 3161 countersignature over HTTPS (default
  `https://timestamp.sectigo.com`; plain-HTTP servers are refused; it receives a hash,
  never media). Offline, the capture is signed without one and the custody log records it.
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
make uitest     # UI flows in the Simulator: record, sign, verify, recover, PINs, clear
make project    # generate Jackdaw.xcodeproj
make open       # open in Xcode; set your team to run on a device
scripts/testflight.sh   # archive, sign for distribution, upload to TestFlight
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

## License

MIT. See [LICENSE](LICENSE).
