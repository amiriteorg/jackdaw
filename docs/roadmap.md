# Roadmap

Not built yet. Ordered by how much each would matter in the field, highest first.

## Next

- **Sequence chain.** Each capture's manifest carries the previous capture's hash, so a
  session proves its own order and that nothing was removed from the middle of it.
- **Redacted copies.** Blur faces, plates or a voice in a derived copy that is signed with
  a `c2pa.edited` action and the original as its ingredient. The original stays on the
  device; the copy can be shared without exposing anyone in it.
- **Trusted signer certificate.** Enrol the Secure Enclave key with a CA on the C2PA trust
  list (`CertificateManager.createCSR`), so validators show the signer as trusted.
- **Darkh case export.** Write captures as a `darkh-case/v1` bundle: device time as
  `claimed`, the RFC 3161 time as an existence bound, GPS as a `claimed` place.
- **Encrypted send.** Encrypt a signed export to a recipient's public key (age / X25519),
  so it can travel over any channel, and the phone keeps no plaintext copy of what left it.

## Capture

- **External microphones.** Choose the input (USB-C, Lightning, wireless lavalier), with a
  safety track recorded 12 dB lower in case the main one clips.
- **Video controls.** Manual ISO and shutter, focus peaking, zebras, frame-rate choice and
  Apple Log on devices that have it.
- **Photo bursts and intervals.** Fast sequential RAW, and timed captures for long scenes.
- **Lock-screen dictaphone and settings.** The lock-screen camera always prefers RAW and has
  no audio-only mode; an app group would let it follow the app's settings.
- **Apple Watch.** Remote shutter, start/stop and markers from the wrist.

## Trust and safety

- **Second timestamp.** Anchor each capture with a second, independent authority (or
  OpenTimestamps), so a single authority's compromise doesn't remove the time bound.
- **Plain alternate icons.** Let the user pick an unremarkable icon and name for the home
  screen.
- **Auto-clear.** Clear the library after N wrong PINs, or after a chosen time without use.

## Elsewhere

- **Verify station on iPad and Mac** (Mac Catalyst) for desks receiving material.
- **Localization**: Ukrainian, Arabic, Farsi, Russian, Spanish, French first.
- **Android.** c2pa-rs has Kotlin bindings; the export format is platform-neutral.
