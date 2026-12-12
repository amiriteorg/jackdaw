# Roadmap

Planned releases translating the Jackdaw investigative blueprint into iOS-native, zero-telemetry releases.

## Release 1.6

**Trust (provenance):**
- **Timestamp later:** a capture signed while the timestamp server can't be reached is queued (the queue persists) and gets an RFC 3161 timestamp over its SHA-256 once the phone is online and Jackdaw is open (NWPathMonitor, which sends nothing), or in a background refresh when iOS allows. Same server, Settings switch and HTTPS-only rule; nothing queues while timestamping is off. The token is kept beside the untouched file as `timestamp.tsr`, logged as "timestampedLater", exported, and checkable with `openssl ts -verify` (in the export's README). Item details say waiting for a connection, added later at a time, or couldn't be added and why. Own DER TimeStampReq encoder and TimeStampResp parser (status, imprint and nonce checked), tested against OpenSSL. Wipes clear the queue and tokens.
- **Signed notes:** notes are an append-only history in `notes.json`; each entry is RFC 8785 canonical JSON of the capture hash, the text, the time and the previous entry's hash, signed with the phone's key, and timestamped later when timestamping is on. Editing adds an entry. Details show each entry's signature state; exports carry `notes.json` with the certificates; Verify checks it. Notes from before are kept as a first entry marked "added before notes were signed". C2PA update manifests (c2pa-swift 0.1.0 has the Update intent) aren't used: they would rewrite the signed file.
- **Witness:** "Ask a witness" on an item and "Be a witness" in Library › Case tools connect two phones directly (MultipeerConnectivity, encryption required, only while the sheet is open). The witness sees exactly what it is asked to sign and accepts; it signs the capture's hash, the requester's key and its own time (and its place only if its person adds it) with its own key. Details show "Witnessed by …"; exports carry `witness-*.json`; Verify checks it.

## Release 1.2 — Environmental Provenance, Solar Geometry & Forensic Media Inspector
- **Multi-sensor provenance sidecar (RFC 8785 JCS):** Optional barometric pressure (`CMAltimeter`), 6-axis optical attitude (pitch, roll, yaw), true/magnetic compass heading, and monotonic uptime signed into C2PA (`org.amirite.jackdaw.sensors`) and exported as `sensor-sidecar.json`.
- **SunCalc solar geometry & shadow verifier:** Pure-Swift astronomical solar azimuth/altitude calculator, viewfinder solar compass HUD, and an interactive digital shadow protractor for verifying claimed time and coordinates (`±1.5°` tolerance).
- **Forensic Media Inspector:** Deep EXIF/TIFF/IPTC/GPS metadata extraction with timestamp discrepancy checks, on-device Error Level Analysis (ELA), 2D high-frequency noise residual map, and InVID-style video keyframe extraction with per-frame SHA-256 digests.
- **Acoustic chunk integrity:** 5-second raw PCM SHA-256 chunk hashes signed into WAV manifests and verifiable in the inspector.

## Release 1.3 — Offline case tools and a smarter camera
- **Pocket tools (offline):** Link cleaner that unwraps redirect wrappers and drops tracking parameters without opening the link; E.164 phone number reader from the ITU calling-code table; names, numbers, links, IPs and checksummed crypto wallets found in pasted text.
- **On-device entity extraction:** Apple data detectors, `NaturalLanguage` name tagging and Vision text recognition in photos, across titles, notes, transcripts and photo text.
- **Connections:** captures that share a name, number or link, as a list and a force-directed graph.
- **Camera:** pinch to zoom across the lenses (always the longest lens that reaches the zoom, digital crop only beyond it, signed as such), 2× stop from the main lens, photos and video turned to how the phone is held, icons that stay upright.
- **Not planned:** network lookups (DNS, Certificate Transparency, redirect unrolling, IP/ASN, API connectors). The trusted timestamp stays the app's only network request.

## Release 1.4 — Camera, covering and a security pass
Done on `feat/camera-1.4`:
- **Level:** right when the phone is on its side (it used to read vertical), smoothed, sticky at level so the haptic doesn't stutter, and a flat two-crosshair level when pointing at a table or the floor.
- **Location tag** shows what will be recorded: off, not allowed (with a way to Settings), searching, or on with its accuracy.
- **CAN'T CHECK** instead of ALTERED when a file can't be read; ALTERED only for a hash mismatch or failing or missing credentials.
- **Cover areas:** black, blur or pixelate (built from coarse noisy block averages, so the detail can't be recovered), a preview drawn by the same renderer as the copy, and whole-person detection beside faces and text.
- **Verify is offline:** remote manifests and OCSP off and every SDK request refused. Before, a file that pointed to its manifest on a server made the app fetch it.
- **"A capture from this phone"** only when signed with this phone's own certificate. Before, any key could claim it by adding the capture label.
- **Timestamp over HTTPS:** Sectigo by default (DigiCert has no HTTPS endpoint), plain-HTTP servers refused, and installs still on the old DigiCert address moved over.
- **Smooth zoom across lenses:** JPEG photos and video use the multi-lens camera, so the zoom moves from lens to lens without a jump; lenses change only for zoom (never on their own for focus or light), the lens used is recorded, and one lens is held for a whole recording. RAW photos (Bayer RAW exists only on physical lenses) switch lens mid-pinch as the zoom crosses it, under a brief blur.

Fixed after the December audit (code review of capture, library and security, then fixes with tests):
- **Blur and pixelate** left a line of text readable (six rows of blocks across a number plate); now at most two rows, and the preview matches the saved copy.
- **"A capture from this phone"** compared only the certificate's serial number, which anyone can copy; it now compares the key that made the signature (and survives a reissued certificate).
- **A lock-screen capture that changed before signing** showed INTACT; now CHANGED BEFORE SIGNING, and captures signed later say when.
- **Exports** carried the phone's current certificate (a later real name on anonymous captures) and copies' original folder names; now each file's own signing chain, no folder trail, plus `proof.csv`, key fingerprints and plain steps.
- **Sequence counter** restarted at 1 when its record couldn't be read, and a crash during signing could sign a capture twice or delete it; fixed.
- **Library and security:** wipe races (copies or exports written back after a wipe), identifying settings in backups and not reset, a library that stayed unlocked, non-ASCII PIN digits, PIN timing that revealed a second PIN, VoiceOver clearing everything in one tap, the link cleaner missing some highlighted-text fragments, search missing photo text.
- **Capture:** failed queueing reported as saved, lock-screen photos labelled RAW but JPEG, stale settings after a ProRes fallback, "AAC" signed for silent video, partial recordings losing their settings, pre-roll files signed as recordings, failed resumes after interruptions, late video markers, wrong messages with the camera denied.
- **New:** capture into a chosen folder, optional screen flash, a confirmation and VoiceOver announcement for every capture, a first-run screen, sharing advice, large content viewer on the viewfinder.

## Release 1.5 — Pro camera
- **Manual controls:** one glass band of Focus, Shutter, ISO, White balance and EV; each opens a dial that snaps to stops, with shutter and ISO priority (the other follows the metered exposure, EV shifts it) and AUTO to hand a value back. Values set by hand are signed into the file.
- **Focus and exposure aids:** focus peaking and a loupe while focusing by hand, a live histogram, zebras over highlights about to clip while an exposure dial is open, and a sun beside the focus box for the exposure drag. The focus box now sits on the point tapped (it was drawn beside it).
- **Zoom:** focal lengths in mm, and dragging along the stops opens a Liquid Glass dial (right zooms in). Camera Control on iPhone 16 and later: zoom across the lenses (sliding the way the Camera app zooms), an exposure slider, and the press takes the shot.
- **Video:** 24, 25 or 30 fps. **Speed:** the photo just taken shows beside the shutter at once.
- **Look:** clocks in plain SF digits, the dictaphone a glass lens with the voice running through it, and glass buttons that no longer balloon when the phone turns.
- **Security, from the 1.4 review:** a keychain that can't be read no longer turns the PIN off (and can't lose it); after a duress wipe the second PIN is the only PIN, so Settings no longer gives it away; copies stay on the phone and expire; discreet mode hides the Live Activity; files other apps hand over are removed once copied and wiped with Documents and Caches; ELA refuses a huge photo before decoding it.

Still to do:
- **Lock-screen camera:** it shoots JPEG through the multi-lens camera; decide whether it should take RAW on a single lens again.
- **Pro controls:** focus peaking in video, 60 fps, and the RAW / JPEG / HEIC choice in one tap.
- **Bystander protection:** an optional mode that saves a face-blurred, separately signed copy with each photo, and masks faces in the viewfinder; faces in video blurred into a signed copy.

## Security findings from the 1.4 review (not yet fixed)
- The wipe misses unimported lock-screen sessions, the pasteboard and the in-memory case index.
- The app-switcher cover can sit under open sheets; use a separate window on resign-active.
- The wrong-PIN wait follows the wall clock; count the attempt before checking it, and time waits from boot.
- The PIN only gates the screen and its hash can be brute-forced offline; tie it to a Secure Enclave key that wraps a library key, or say so plainly.
- Unsigned captures, the inbox, exports and temporary copies use weaker or default file protection; add the default `NSFileProtectionComplete` entitlement.
- Clean and covered copies are signed with the phone's key, so anonymous publications can be linked to each other and to the phone; offer a one-time key or an unsigned copy.
- Trimmed video uses passthrough export and may keep the cut part hidden behind an edit list; re-encode or check the sample tables.
- Some c2pa results marked invalid are read as valid when the old status list is empty.
- With location off, true-north attitude and heading can narrow down where a capture was made; record magnetic data only.
- Smaller: the app's transitive packages aren't pinned. (A blocked timestamp is shown, and added later, since 1.6.)

## Release 1.5 — Consumer Mode, PDF Proof Dossiers, Voice Redaction & Encrypted Backup
- **Dual-mode workspace:** Everyday Protection mode alongside Pro Investigator mode, with Condition Walkthrough presets (Move-In, Rental Car, Insurance Claim, Marketplace Sale).
- **Multi-page PDF proof dossiers & offline HTML proof cards:** Court- and insurer-ready multi-page PDF reports plus standalone zero-cloud `proof-card.html` receipts in exported bundles.
- **Voice obfuscation & offline dictaphone takeaways:** On-device pitch/formant redaction saved as a signed copy, plus offline extractive summaries and action items.
- **Decoy workspace, alternate icons & Darkh/encrypted export:** Second-PIN decoy vault mode, additional neutral alternate icons, `darkh-case/v1` export manifest, and passphrase-encrypted archive export (`.jackdawenc`).

## Later
- **Proof bundles (ProofMode-style, offline):** `proof.csv` is in exports since 1.4; still to do: `proof.json` with every sensor reading beside each file, a detached signature by the same key, whole-case export and a "verify this bundle" screen. No network notarisation beyond the RFC 3161 timestamp.
- **Investigation tools, all offline:** a timeline of captures across the library, side-by-side comparison of two photos, measuring with LiDAR on phones that have it, and object removal (content-aware fill) once it can be done on device.
- **Trusted signer certificate:** Enrol the Secure Enclave key with a CA on the C2PA trust list (`CertificateManager.createCSR`), so validators show the signer as trusted.
- **External microphones & safety track:** Input selection with a `-12 dB` safety track.
- **Guided 360° panorama bundler & Apple Watch remote.**
- **Verify station on iPad and Mac** (Mac Catalyst) and companion desktop workbench (PostGIS / MLX / MVT).
- **Localization:** Ukrainian, Arabic, Farsi, Russian, Spanish, French.
