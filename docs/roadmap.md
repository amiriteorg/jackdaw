# Roadmap

Not built yet, roughly in priority order.

- **Trusted signer certificate.** Enrol the Secure Enclave key with a CA on the C2PA
  trust list (the c2pa-swift `CertificateManager.createCSR` path), so validators show the
  signer as trusted.
- **Lock-screen capture.** A `LockedCameraCapture` extension and Control Center control so
  the camera opens from the lock screen without unlocking.
- **CAWG identity assertion.** Optionally bind a verified identity (newsroom, not
  personal) to captures.
- **Audio in the evidence bundle viewer.** Waveform with transcript segments aligned to time.
- **Secure delete and duress.** Panic wipe of the store and key; optional decoy PIN.
- **Upload to newsroom.** End-to-end-encrypted transfer of bundles to an editor's key.
- **Android.** c2pa-rs has Kotlin bindings; the evidence bundle format is platform-neutral.
