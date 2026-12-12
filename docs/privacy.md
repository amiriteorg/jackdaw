# Jackdaw privacy policy

Effective 12 December 2026.

Jackdaw has no accounts, no analytics, no advertising and no servers of its own. We do not
collect, receive or store any data about you or anything you capture.

## What stays on your iPhone

Photos, video, recordings, transcripts, notes (with their signatures), witnesses'
countersignatures and folders are kept only in Jackdaw's own storage on your iPhone, and so are the name, organization and country in your signing
certificate and the timestamp server you choose. All of these are excluded from iCloud and
computer backups. They leave the device only when you share or export them yourself. The
signing key is kept in the iPhone's Secure Enclave (below). Your other preferences, such as the
capture formats and the on/off switches in Settings, are kept in iOS's standard app
preferences, which are part of your iPhone's backups; they hold nothing you captured and no
name.

- **Signing key.** Created in the Secure Enclave and never exported.
- **Location.** Off by default. When you turn it on, the position at capture time (and, when
  you are moving, your speed and direction of travel) is written into that capture's signed
  Content Credentials and its record in Jackdaw's library (in the signing queue until it is
  signed), and nowhere else on the device. It
  leaves the device with that capture: in the file itself, and in the record and sensor file
  of an evidence bundle you export. Clean copies leave it out. If you choose **Open in
  Maps** on an item, Jackdaw asks first and then hands only its coordinates to Apple Maps,
  which loads the area from Apple's servers under Apple's own privacy policy.
- **Motion and environmental sensors.** The viewfinder level reads the phone's tilt while the
  camera is open and does not store it. The light on the interface's glass follows the tilt
  too, in memory only, while that glass is on screen (not with Reduce Motion or Low Power Mode). If you turn on **Environmental sensors** in
  Settings › Privacy (off by default), air pressure, compass heading and the phone's tilt at
  shutter release are signed into each capture's Content Credentials and stay on your device
  unless you export the capture. The sensors run only while the capture screen is open.
- **Viewfinder checks.** The lens-smudge check (iOS 26 and later) reads viewfinder frames on
  the device and keeps no image; its latest score is signed into each photo and video. A photo
  re-taken to match an earlier one carries that one's SHA-256, never the earlier photo itself.
- **Transcription.** Uses Apple's on-device speech recognition. Audio is not sent anywhere.
  The live transcript (Settings › Dictaphone, off by default) uses the same on-device
  recognition while recording, and does nothing where the language has no on-device model.
- **Summaries.** When you ask, a recording's transcript is summarised on the device, by Apple
  Intelligence's on-device model where it is available or by picking sentences from the
  transcript otherwise. Nothing is sent anywhere.

- **Proof reports and comparisons.** A PDF proof report is drawn on the device and holds, for
  each item, its thumbnail, times, recorded place, lens and fingerprint (not its notes); a
  comparison copy shows two pictures with their times, states and fingerprints. They leave the
  device only when you share or export them, and making them sends nothing anywhere.
- **Text in photos, names and numbers.** When you ask, Apple's on-device text recognition reads
  a photo's text. Names, phone numbers, addresses and links are found in your notes,
  transcripts and that text on the device, to show which captures are connected. Nothing is
  looked up online, and links are never opened.
- **Sound level meter.** Uses the microphone only while the meter is open or a noise log runs
  (also with the screen locked). It keeps levels, not sound: one reading a second, saved as a
  signed noise log when the log ends. Only when you turn on clips does it keep sound, a few
  seconds at a time in memory, and save a signed recording when it stays loud. The calibration
  offset and clip settings are app preferences.
- **Walkthroughs.** The checklists, step names and notes are kept in Jackdaw's own storage,
  excluded from backups, and are never signed into the captures.
- **Clearing.** Deleting an item removes it from the device. "Hold to clear everything", the
  second PIN and (when you turn it on) ten wrong PINs remove all items, captures waiting to be
  signed, timestamps waiting to be added, exports, walkthroughs, a noise log still running
  (unsaved) and the signing key, and reset the certificate's name, organization and country and
  the timestamp server to the defaults. The PIN stays.

## The one network request

If **Trusted timestamp** is on (the default), Jackdaw sends a cryptographic hash of each new
signature, never the media, to a public RFC 3161 timestamp server (Sectigo by default, or a
server you choose) over HTTPS; plain-HTTP servers are refused. The server returns a signed
time. Its operator sees the hash and your IP address, as with any web request, and the same
hash is inside the timestamp in the file, so the operator could match a published file to
that request. A capture signed while the server can't be reached is timestamped later in
the same way, over the signed file's hash, once the phone is online and Jackdaw is open (or
when iOS gives it a moment in the background); with the timestamp on, each note you save is
timestamped too, over the hash of its signed entry. Jackdaw learns that the phone is online
from iOS itself, which sends nothing. Turn the timestamp off in Settings › Signing to make no
network requests at all.

## Witness: a direct link between two phones

**Ask a witness** and **Be a witness** connect two phones running Jackdaw directly, over
Wi-Fi or Bluetooth (Apple's MultipeerConnectivity, encrypted), never over the internet or
through any server. The phones look for each other only while one of those sheets is open, and
stop when it closes. Each shows the other a random name ("Jackdaw 3F9A"), not the phone's own
name. The asking phone sends only the capture's SHA-256, when it was taken and the fingerprint
of the key that signed it. The witness phone sends back its signature with its signing
certificate, which carries the name set in its Settings › Identity, and its location only if
its person turns that on. iOS asks for Local Network permission the first time.

## Permissions

Camera, microphone, speech recognition, location, local network (for the witness link only)
and photo-library access are each used only for the feature that asks for them, and only on
the device.

## Children

Jackdaw is not directed at children and collects nothing from anyone.

## Changes and contact

Changes to this policy are published at this address, with a new effective date. Questions:
open an issue at https://github.com/amiriteorg/jackdaw/issues.
