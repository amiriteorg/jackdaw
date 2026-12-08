# Roadmap

Planned releases translating the Jackdaw investigative blueprint into iOS-native, zero-telemetry releases.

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

## Release 1.4 — Consumer Mode, PDF Proof Dossiers, Voice Redaction & Encrypted Backup
- **Dual-mode workspace:** Everyday Protection mode alongside Pro Investigator mode, with Condition Walkthrough presets (Move-In, Rental Car, Insurance Claim, Marketplace Sale).
- **Multi-page PDF proof dossiers & offline HTML proof cards:** Court- and insurer-ready multi-page PDF reports plus standalone zero-cloud `proof-card.html` receipts in exported bundles.
- **Voice obfuscation & offline dictaphone takeaways:** On-device pitch/formant redaction saved as a signed copy, plus offline extractive summaries and action items.
- **Decoy workspace, alternate icons & Darkh/encrypted export:** Second-PIN decoy vault mode, additional neutral alternate icons, `darkh-case/v1` export manifest, and passphrase-encrypted archive export (`.jackdawenc`).

## Later
- **Trusted signer certificate:** Enrol the Secure Enclave key with a CA on the C2PA trust list (`CertificateManager.createCSR`), so validators show the signer as trusted.
- **External microphones & safety track:** Input selection with a `-12 dB` safety track.
- **Guided 360° panorama bundler & Apple Watch remote.**
- **Verify station on iPad and Mac** (Mac Catalyst) and companion desktop workbench (PostGIS / MLX / MVT).
- **Localization:** Ukrainian, Arabic, Farsi, Russian, Spanish, French.
