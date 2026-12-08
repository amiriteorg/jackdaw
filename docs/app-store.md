# App Store listing

Source of truth for the App Store Connect metadata of **Jackdaw Tools** (`org.amirite.jackdaw`,
Apple ID 6843836160). `scripts/asc-metadata.py` pushes these fields; edit here, then run it.

## Name and subtitle

- Name: Jackdaw Tools
- Subtitle: Signed camera and recorder

## Promotional text

Photos, video and audio that show where they came from. Every capture is signed on your
iPhone with Content Credentials the moment it is taken.

## Description

Jackdaw is a camera and audio recorder that signs what it captures, at the moment of
capture, with Content Credentials (C2PA): the open standard for showing where a photo, video
or recording came from and whether it has changed since.

CAPTURE
• RAW photos (DNG) straight from the sensor, or JPEG
• Video in HEVC, or ProRes on iPhones that support it
• 24-bit, 48 kHz uncompressed audio, with markers
• Stabilization and image processing kept out of the way, so you get what the sensor saw
• Pinch to zoom across the lenses: the longest lens that reaches the zoom is always used, and any digital zoom is recorded
• Hold the phone sideways and photos and video come out landscape
• Shoot from the Lock Screen or Control Center, or with the volume buttons
• Dictaphone pre-roll: a recording can start 10 seconds before you press Record

SIGNED ON THE DEVICE
• A key created in the Secure Enclave signs each file and never leaves the phone
• Optional trusted timestamp (RFC 3161): only a hash is sent
• Each capture is chained to the one before it, so a removed file shows as a gap
• Optional air pressure, attitude and heading readings, signed with the capture

REVIEW AND SHARE
• Full-screen viewer with zoom, waveform scrubbing, frame stepping and markers
• On-device transcription of recordings, with tap-to-play lines
• Cover faces, number plates or text in a photo and save a separately signed copy that carries none of the original's location or camera details
• Trim or mute part of a recording, or share a copy of anything without its metadata
• Folders, notes and search
• Share the original file, or export it with a checksum list and the signing certificate
• Check any photo, video or recording for Content Credentials

LOOK CLOSER
• Media inspector: photo metadata with date and place checks, error level and noise maps, video keyframes with their hashes
• Sun and shadow: compare a shadow's direction with where the sun was at the signed time and place
• Text in photos is read on the device, along with names, numbers, links and addresses in notes and transcripts
• Connections: the captures that share a name, number or link, as a list or a graph
• Pocket tools: clean a tracking link, read a phone number, find names and numbers in pasted text
• All of it works offline: nothing is looked up online

PRIVATE BY DESIGN
• No account, no analytics, no ads, no servers of ours
• Location off unless you turn it on
• Optional PIN, a second PIN that clears the library as it opens, and hold to clear everything
• Optional plain home-screen icon

Open source (MIT): github.com/amiriteorg/jackdaw

## What's New

Version 1.3
• Pinch to zoom across the lenses, and photos and video come out landscape when you hold the phone sideways
• Text in photos is read on the device; Connections shows the captures that share a name, number or link
• Pocket tools: clean a tracking link, read a phone number, find names and numbers in text, all offline
• Media inspector: photo metadata checks, error level and noise maps, video keyframes, and a sun and shadow check
• Optional air pressure, attitude and heading readings, signed with each capture
• Dictaphone pre-roll, trimming and muting, and a dictaphone control for Control Center, the Lock Screen and the Action button
• Share a copy of anything without its metadata
• Fixes for VoiceOver, recording recovery and the PIN

## Keywords

c2pa,content credentials,raw,dng,prores,recorder,dictaphone,provenance,signed,timestamp,camera

## URLs

- Support: https://github.com/amiriteorg/jackdaw
- Privacy policy: https://github.com/amiriteorg/jackdaw/blob/main/docs/privacy.md

## Categories and rating

- Primary: Photo & Video. Secondary: Productivity.
- Age rating: 4+ (no objectionable content, no web access, no user-generated content shared
  with others, no gambling).
- Price: free. Export compliance: exempt (`ITSAppUsesNonExemptEncryption` false: signing,
  hashing and HTTPS only).
- App Privacy: Data Not Collected.

## Review notes

No account or sign-in. Everything works offline except the optional trusted timestamp.

- The camera needs a physical iPhone. Photo, video and audio modes are along the bottom of the
  first screen; the library is bottom-left.
- After a capture, open the library and the item: its signature is checked on open (INTACT).
  "Verify a file" in the library checks any file from Photos or Files.
- In a photo, Share › Cover areas… paints over chosen areas and saves a separately signed copy.
- In an item, "Inspect" (under its hash) opens the media inspector. The library's connections menu, top right, has Connections and
  Pocket tools; Pocket tools works without any captures.
- Settings › Protection sets an optional PIN (off by default). An optional second PIN clears the
  library and signing key as it opens the app, for people who may be made to unlock it. Other
  clearing happens only by holding "Hold to clear everything" or after turning on "Clear after
  10 wrong PINs" (off by default).
- ProRes video needs Pro Video Storage, set up from Settings › Capture; without it, video is
  recorded in HEVC and the file says why.
- Background audio is used only to keep a recording running while the screen is locked.
