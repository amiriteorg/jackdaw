# Jackdaw privacy policy

Effective 7 December 2026.

Jackdaw has no accounts, no analytics, no advertising and no servers of its own. We do not
collect, receive or store any data about you or anything you capture.

## What stays on your iPhone

Photos, video, recordings, transcripts, notes, folders, the signing key and the settings are
kept only in Jackdaw's own storage on your iPhone. They are excluded from iCloud backup. They
leave the device only when you share or export them yourself.

- **Signing key.** Created in the Secure Enclave and never exported.
- **Location.** Off by default. When you turn it on, the position at capture time is written
  into that capture's signed Content Credentials and nowhere else.
- **Transcription.** Uses Apple's on-device speech recognition. Audio is not sent anywhere.
- **Clearing.** Deleting an item removes it from the device. "Hold to clear everything" removes
  all items and the signing key.

## The one network request

If **Trusted timestamp** is on (the default), Jackdaw sends a cryptographic hash of each new
signature, never the media, to a public RFC 3161 timestamp server (DigiCert by default, or a
server you choose). The server returns a signed time. Its operator sees the hash and your IP
address, as with any web request. Turn the timestamp off in Settings › Signing to make no
network requests at all.

## Permissions

Camera, microphone, speech recognition, location and photo-library access are each used only
for the feature that asks for them, and only on the device.

## Children

Jackdaw is not directed at children and collects nothing from anyone.

## Changes and contact

Changes to this policy are published at this address, with a new effective date. Questions:
open an issue at https://github.com/amiriteorg/jackdaw/issues.
