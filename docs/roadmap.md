# Roadmap

Planned releases translating the Jackdaw investigative blueprint into iOS-native, zero-telemetry releases.

## Release 1.2 — Environmental Provenance, Solar Geometry & Forensic Media Inspector
- **Multi-sensor provenance sidecar (RFC 8785 JCS):** Optional barometric pressure (`CMAltimeter`), 6-axis optical attitude (pitch, roll, yaw), true/magnetic compass heading, and monotonic uptime signed into C2PA (`org.amirite.jackdaw.sensors`) and exported as `sensor-sidecar.json`.
- **SunCalc solar geometry & shadow verifier:** Pure-Swift astronomical solar azimuth/altitude calculator, viewfinder solar compass HUD, and an interactive digital shadow protractor for verifying claimed time and coordinates (`±1.5°` tolerance).
- **Forensic Media Inspector:** Deep EXIF/TIFF/IPTC/GPS metadata extraction with timestamp discrepancy checks, on-device Error Level Analysis (ELA), 2D high-frequency noise residual map, and InVID-style video keyframe extraction with per-frame SHA-256 digests.
- **Acoustic chunk integrity:** 5-second raw PCM SHA-256 chunk hashes signed into WAV manifests and verifiable in the inspector.

## Release 1.3 — Pocket OSINT Toolkit, Entity Extraction & Case Graph
- **Pocket OSINT triage:** Offline ITU E.164 phone parser, user-initiated DNS-over-HTTPS (Cloudflare / Quad9), Certificate Transparency (`crt.sh`), HTTP redirect unroller & tracker stripper, IP/ASN routing lookups, curated passive Google dorking playbooks, Keychain BYOK connectors with optional proxy routing, and in-app web page snapshot evidence capture.
- **On-device entity extraction:** Regex + Apple `NaturalLanguage` NER + Vision OCR extraction linking people, organizations, places, IPs, domains, phones, and wallet addresses across captures.
- **Unified timeline & interactive case graph:** Chronological timeline across all captures, markers, and snapshots, plus an interactive force-directed node-link entity graph.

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
