# Roadmap

Not built yet, roughly in priority order.

- **Trusted signer certificate.** Enrol the Secure Enclave key with a CA on the C2PA
  trust list (the c2pa-swift `CertificateManager.createCSR` path), so validators show the
  signer as trusted.
- **CAWG identity assertion.** Optionally bind a verified identity (newsroom, not
  personal) to captures.
- **Audio in the evidence bundle viewer.** Waveform with transcript segments aligned to time.
- **Darkh case export.** Write captures as a `darkh-case/v1` bundle: device time as
  `claimed`, the RFC 3161 time as an existence bound, GPS as a `claimed` place.
- **Lock-screen dictaphone and RAW setting.** The lock-screen camera always prefers RAW and
  has no audio-only mode; an app group would let it follow the app's settings.
- **Upload to newsroom.** End-to-end-encrypted transfer of bundles to an editor's key.
- **Android.** c2pa-rs has Kotlin bindings; the evidence bundle format is platform-neutral.
