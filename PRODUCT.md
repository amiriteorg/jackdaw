# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users
Anyone who needs a photo, video or recording to count as proof later: renters at move-in and
move-out, people making an insurance claim or selling something, and journalists and researchers
documenting what they witness. They are often standing in the place itself, one-handed, in
uncertain light, sometimes in a hurry or in a situation where they would rather not be noticed.

## Product Purpose
Jackdaw (App Store name: Jackdaw Tools) is a camera and audio recorder that signs every capture on
the iPhone, at the moment it is taken, with Content Credentials (C2PA), so anyone can later check
where it came from and that it has not changed. Success: a capture the person can hand over and
have verified, without trusting the app, a server or the person.

## Positioning
Signing happens on the device at capture, with a key in the Secure Enclave, and nothing goes
through a server of ours: no account, no analytics, no ads. The only network request is an optional
RFC 3161 timestamp that receives a hash. Every check (Verify, the media inspector, connections
between captures, pocket tools) works offline.

## Operating Context
Capture screen first: photo, video (HEVC or ProRes) and 24-bit audio with markers, from the app,
the Lock Screen, Control Center or the Action button. Then a library with folders, search, a
full-screen viewer, item details with the signature state (intact, altered, can't check), a media
inspector, covered/blurred/pixelated copies, trimmed recordings, signed export bundles, and Verify
for any file. Protection: optional PIN, a second PIN that opens an emptied app, hold to clear
everything, a plain home-screen icon.

## Capabilities and Constraints
- iPhone only, iOS 18 and later; SwiftUI. Dark appearance throughout.
- Offline by principle: no network lookups; the RFC 3161 timestamp (Sectigo over HTTPS by default)
  stays the only network request.
- The camera keeps to single-exposure photos, Bayer RAW, no stabilisation and no distortion
  correction; each frame comes from one physical lens, recorded with the capture.
- Wording stays plain and neutral; evidence and journalistic vocabulary is kept to a minimum in the
  interface.

## Brand Commitments
- Name: Jackdaw. App icon: a frosted-glass jackdaw on black (assets/brand/icon-source.png), the
  visual source of the interface.
- State colour is semantic and fixed: red means recording or live, green means intact, amber needs
  attention.
- A plain alternate home-screen icon that says nothing about the app.
- Open source (MIT).

## Evidence on Hand
App Store screenshots from seeded sample captures (assets/app-store). No testimonials, users,
press or benchmarks exist; none may be invented.

## Product Principles
1. Show only what is true: a state the app can't establish is said plainly, never dressed as
   success or failure.
2. The capture comes first: nothing on screen competes with what is being recorded.
3. Private by default: nothing leaves the phone unless the person sends it.
4. Calm under pressure: one-handed, fast, legible in bad light, discreet when needed.

## Accessibility & Inclusion
VoiceOver labels and values on every control, Dynamic Type for text, 44 pt touch targets, text
contrast of at least 4.5:1, Reduce Motion respected.
