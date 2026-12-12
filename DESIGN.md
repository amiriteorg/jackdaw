---
name: Jackdaw
description: A glass instrument laid over the dark. Steel-glass content panes, real glass controls, colour only for state.
colors:
  ground: "#050608"
  surface: "#181C22"
  raised: "#20252D"
  pane-top: "#222831"
  pane-bottom: "#11151A"
  inset-top: "#272D36"
  inset-bottom: "#1A1F26"
  hairline: "rgba(255,255,255,0.09)"
  primary: "#EEF0F3"
  secondary: "#A3AAB4"
  tertiary: "#959DA8"
  tint: "#C3CCD8"
  eye: "#E6E9EE"
  pale-pill-top: "#E6EAEF"
  pale-pill-bottom: "#BCC4CF"
  on-pale: "#0B0D10"
  live: "#FF453A"
  intact: "#34C759"
  attention: "#FFB020"
typography:
  clock:
    fontFamily: "SF Pro, monospaced digits"
    fontSize: "20pt (HUD) / 56pt (dictaphone idle) / 64pt (recording)"
    fontWeight: "500 below 36pt, 300 at display sizes"
  headline:
    fontFamily: "SF Pro"
    fontSize: "17pt (.headline)"
    fontWeight: 600
  body:
    fontFamily: "SF Pro"
    fontSize: "15pt (.subheadline)"
    fontWeight: 400
  section-label:
    fontFamily: "SF Pro"
    fontSize: "13pt (.footnote)"
    fontWeight: 600
  data:
    fontFamily: "SF Mono"
    fontSize: "12pt (.caption) / 15pt (.subheadline)"
    fontWeight: 500
  hud-tag:
    fontFamily: "SF Mono"
    fontSize: "11pt"
    fontWeight: 600
rounded:
  thumb: "6pt"
  inset: "12pt"
  card: "18pt"
  pill: "9999px"
spacing:
  row-y: "10pt"
  row-x: "12pt"
  stack: "12pt"
  card: "16pt"
components:
  button-primary:
    backgroundColor: "{colors.pale-pill-top}"
    textColor: "{colors.on-pale}"
    typography: "{typography.headline}"
    rounded: "{rounded.pill}"
    height: "44pt"
  button-secondary:
    backgroundColor: "{colors.inset-top}"
    textColor: "{colors.primary}"
    rounded: "{rounded.pill}"
    height: "44pt"
  card:
    backgroundColor: "{colors.pane-top}"
    rounded: "{rounded.card}"
    padding: "16pt"
  fact-table:
    backgroundColor: "{colors.inset-top}"
    textColor: "{colors.primary}"
    rounded: "{rounded.inset}"
    padding: "10pt 12pt"
  list-row:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.primary}"
  hud-tag:
    textColor: "{colors.primary}"
    typography: "{typography.hud-tag}"
    rounded: "{rounded.pill}"
    padding: "0 9pt"
  hud-tag-active:
    backgroundColor: "{colors.eye}"
    textColor: "{colors.on-pale}"
    rounded: "{rounded.pill}"
  shutter:
    backgroundColor: "{colors.eye}"
    size: "80pt"
---

# Design System: Jackdaw

Source of truth: `App/Design/Theme.swift`. Values below are copied from it; when they disagree, Theme.swift wins and this file is stale. Native iOS SwiftUI, iOS 18+, dark appearance only (`App/JackdawApp.swift` sets `.tint(Theme.tint)` on a `Theme.ground` background).

## Overview

**Creative North Star: "The Glass Instrument"**

Jackdaw is a precise tool laid over the dark, drawn from its icon: a frosted-glass jackdaw on black (`assets/brand/icon-source.png`, prepared by `scripts/brand/prepare-icon.swift`). Two materials do all the work. Content sits on **steel-glass panes**: opaque, lit at the top edge, with a faint halftone dot screen inside. Controls that float over the viewfinder, a photo or a video are **real glass**: Liquid Glass on iOS 26, the system's ultra-thin material before. Everything else is native iOS: grouped lists, toggles, pickers, navigation bars and sheets.

The palette is cool and nearly colourless: frost-white values over steel keys, an ice-steel tint. Colour appears only to say something is live, intact or needs attention. Type is SF throughout, with SF Mono for data a person might compare or cite, and light SF with fixed-width digits for clocks and counters, so they read at a glance.

It replaced a flat graphite look (grey boxes, white pills) and also refuses any neon-on-black tech costume.

**Key Characteristics:**
- Night-black ground; steel panes lit from the top; real glass only for the control layer.
- Colour reserved for state: red live, green intact, amber attention.
- The main action is a pale glass pill; the shutter is the icon's pale ringed eye.
- Mono for compared data, light fixed-width SF digits for clocks, SF for everything else.
- Native controls and grouped lists, restyled only by their row background.

## Colors

A cool steel-and-frost neutral range on night black, with three fixed state colours and nothing else.

### Primary
- **Ice Steel** (`tint`): the app tint, via `AccentColor` in `App/Assets.xcassets` and `.tint(Theme.tint)`. Native toggles, pickers and links take it, so "on" reads pale, not blue.
- **Eye Pale** (`eye`): the pale of the icon's eye. The shutter, the zoom stop in use, an active HUD tag, the library's pending-count badge. It means "selected" or "the thing you press".
- **Pale Pill** (`pale-pill-top` to `pale-pill-bottom`): the main-action gradient, lit from above, with **On Pale** (`on-pale`) text.

### Neutral
- **Night Black** (`ground`): every screen background.
- **Solid Steel** (`surface`): native list row backgrounds (Settings, Verify, Edit copy, PIN). **Raised Steel** (`raised`): small solid backings such as badges and image chips in the forensic inspector.
- **Steel Pane** (`pane-top` to `pane-bottom`) and **Inset Pane** (`inset-top` to `inset-bottom`): the content glass and the pane set inside it (see Elevation).
- **Frost** (`primary`): values and titles. **Steel** (`secondary`): keys, section labels, supporting text. **Dim Steel** (`tertiary`): the quietest text that may still carry meaning (unselected mode names, timestamps in transcripts, chevrons).
- **Hairline** (`hairline`): dividers between FactTable rows.

### State
- **Live** (`live`): recording, the live dot, errors, the stop square, a level near clipping, a mismatch.
- **Intact** (`intact`): signature intact, a match, a healthy level.
- **Attention** (`attention`): needs a look: a warning tag, a stalled recorder, a starred item, a near match.

### Named Rules
**The State-Only Colour Rule.** Hue appears only to report state, and the three state colours are fixed by the product (`PRODUCT.md`, Brand Commitments). Red is live or wrong, green is intact, amber needs attention. Nothing decorative is ever coloured; selection is shown with Eye Pale, not a hue.

One named use of amber beyond warnings: **focus**. The focus box and focus peaking are amber, because both say "look here: this is where the lens is set", and a photographer reads them as one system. Clipping marks on the histogram are amber too (detail lost: needs attention).

**The 4.5 Floor Rule.** Text stays at 4.5:1 or better. Computed against the fills (WCAG relative luminance): Dim Steel is 5.41:1 on `pane-top`, 4.65:1 under the pane's sheen (#2D333B, the lightest point any text sits on) and 5.06:1 on `inset-top`; Steel 5.44:1 and Frost 11.2:1 under the sheen; On Pale on the pill's dark end is 11.1:1. Anything dimmer than Dim Steel is not text.

## Typography

**Interface Font:** SF Pro (system text styles, Dynamic Type)
**Data Font:** SF Mono (`Theme.mono(_:weight:)`, default `.caption` medium)
**Clock Font:** SF Pro with monospaced digits (no bundled font)

**Character:** SF does the talking; Mono marks the facts you would read aloud or compare; clocks are plain, light SF digits that hold still as they count. (A dot-matrix face, Doto, was dropped in December 2026: next to the Liquid Glass controls it read as a costume, and it was harder to read.)

### Hierarchy
- **Clock** (SF, monospaced digits; medium below 36pt, light at display sizes; 20pt on the recording HUD, 56pt on the idle dictaphone and 64pt while it records; relative to `.largeTitle` so it scales): times and counters only, drawn by `ClockText`.
- **Headline** (SF `.headline`, semibold): titles inside panes and overlays ("Camera stopped").
- **Body** (SF `.subheadline`): FactTable rows and pane copy; footnotes and captions in `.footnote` / `.caption`.
- **Section label** (SF `.footnote` semibold, Steel, sentence case): a card's heading ("Capture", "Notes", "Text in photo"), with an optional qualifier at the trailing edge in the same style ("signed", "on device"). Implemented as `Eyebrow` in Theme.swift; it is a card heading, not a kicker above a title.
- **Data** (SF Mono, medium): hashes, signed times, keys, sizes, sequence numbers, transcript times; FactTable values when `monoValues` is set.
- **HUD tag** (SF Mono 11pt semibold): format and state tags over the viewfinder (JPEG, NO GPS, storage, the hand-set values "1/20 · 5600K"), where the text is a value.

### Named Rules
**The Compared-Data Rule.** Mono is only for data people compare: hashes, times, values, sizes. Prose, labels and buttons are SF.

**The Sentence-Case Rule.** Section labels are sentence-case SF in Steel. No uppercase, tracked kickers above titles.

## Layout

Native iOS structure: `NavigationStack`, grouped `List`/`Form`, sheets and full-screen covers; layouts follow the platform's margins. Content stacks of Cards use 12pt between items inside a card and 16pt card padding. FactTable rows are 12pt horizontal by 10pt vertical with a 1pt hairline between. Every touch target is at least 44pt (`QuickTag` stretches a 26pt-tall tag to a 44pt row; zoom stops sit in 44pt frames; mode items are 72x44).

The capture screen is edge-to-edge viewfinder: a row of small glass HUD tags at the top, zoom stops, the mode picker and the shutter row at the bottom (library thumbnail left, shutter centre, the MANUAL tool right; Mark and Dark replace it while recording). Opening the manual controls puts one glass band above the zoom stops (the chip strip, or one dial in its place) and moves the mode picker aside, so the bottom never stacks more than the band, the stops and the shutter row.

## Elevation & Depth

Depth is light, not shadow. Two materials:

- **Steel pane** (`.pane(_:)`): the `pane` gradient, a halftone screen (1.5pt dots on a 4pt pitch, 5% opacity) masked to fade out by the vertical centre, a white sheen from 5% at the top to 0 at 40%, and a 1pt rim stroked from white 22% at the top to 3% at the bottom. A pane set inside another uses the `inset` gradient and drops the halftone and the sheen, so dim text on it keeps its contrast.
- **Glass** (`.glass(_:tint:interactive:)`): `glassEffect(.regular)` on iOS 26; before it, `.ultraThinMaterial` plus an optional 35% tint and the same rim. The lens-switch cover is a full-screen ultra-thin material with 15% black over it.

No drop shadows are used on panes or controls.

### Named Rules
**The Top-Light Rule.** Every pane is lit from the top: lighter fill, sheen and brightest rim at the top edge, fading down. Never invert it, and never light a pane from the side.

**The Glass-Is-Controls Rule.** Glass is for the control layer floating over the viewfinder, a photo or a video. Content (cards, tables, details) uses the steel pane, never glass.

## Shapes

Continuous-corner rounded rectangles and capsules. Cards 18pt (`Theme.cardRadius`), inset panes 12pt, thumbnails 6pt. Buttons, HUD tags, the mode picker and segmented-style controls are capsules; zoom stops, round tools and the shutter are circles. The rim is always a 1pt stroked border, inside the shape.

## Components

### Buttons (`PillButtonStyle`)
- **Shape:** capsule, full width, 44pt minimum height, `.subheadline` semibold.
- **Primary:** the Pale Pill gradient with On Pale text and a white 50% 1pt border. One per view: the main action.
- **Secondary** (`prominent: false`): Inset Pane fill, Frost text, rim border ("Verify again", "Inspect").
- **Pressed / Disabled:** pressed scales to 0.98 at 75% opacity over 0.15s ease-out; disabled is 45% opacity.

### Cards (`Card`)
Steel pane, 18pt corners, 16pt padding, 12pt vertical spacing, full width, leading aligned. Heading is a section label, optionally with a trailing qualifier.

### FactTable
Boarding-pass rows: Steel key left, Frost value right (mono when values are data), selectable text, hairline dividers, on a 12pt inset pane without halftone.

### Lists and forms
Native grouped `List`/`Form` with `.scrollContentBackground(.hidden)` on `Theme.ground`, and `listRowBackground(Theme.surface)` applied once at Group level. Native toggles, pickers and section headers stay native; they take Ice Steel from the tint.

### HUD tags (`HUDTag`, capture screen)
Mono 11pt capsules over the viewfinder. Tones: plain (Frost on glass), dim (Steel on glass), accent (On Pale on Eye Pale, an active setting), attention (black on amber), warning (black on red).

### Shutter (signature)
The icon's eye. An 80pt glass ring stroked 4pt in Eye Pale, a 64pt Eye Pale disc with a faint On Pale iris ring, then the pupil: a 14pt On Pale dot for photo, a 30pt red dot for video and audio, a 28pt red rounded square (6pt) while recording. Press scales to 0.94; the change animates with `.snappy(0.25)`.

### Capture controls
- **Zoom stops:** 40pt circles; the stop in use is Eye Pale, others interactive glass. Only the label turns with the phone, never the glass (an animated turn of Liquid Glass balloons it).
- **Zoom dial:** dragging along the stops replaces them with a dial as wide as the controls (at most 420pt). A 38pt glass track tinted 55% ground, marked every quarter doubling of zoom on a log scale (marks passed are Frost, the rest Steel), the stops as longer marks with their mono 10pt names; a 54pt glass bead frosted with 22% Eye Pale carries the zoom in mono 14pt and the focal length rides above it in a small capsule. Bead and track sit in one `GlassGroup` (`GlassEffectContainer` on iOS 26), so the bead swells out of the track as one piece. Dragging right zooms in and the mark under the finger stays under it; a light tick per mark.
- **Mode picker:** a glass capsule of 72x44 items (13pt semibold, tracked 1.4); the selected mode is Frost with a 4pt dot under it, others Dim Steel. The labels are uppercase (PHOTO, VIDEO, AUDIO), following the system Camera's mode switch.
- **Round tool:** 60pt interactive glass circle, 18pt symbol over a 9pt mono caption (MANUAL when idle; Mark and Dark while recording). When what it opens is on, a 2pt Eye Pale ring and an Eye Pale symbol, never a filled disc: the shutter stays the only pale disc in the row.
- **Manual strip** (`ManualPanel`): a capsule of dark-tinted glass (`glass(_, tint: Theme.ground)`, for legibility over bright scenes) holding five 44pt chips: Focus, Shutter, ISO, WB, EV. Caption in SF 10pt semibold Steel (sentence case), value in mono 13pt. A value set by hand is Frost; a value the camera chooses is Steel, and shutter and ISO carry a Dim Steel "A". The chip being edited is Eye Pale.
- **Dial** (`ScaleDial`): replaces the strip in the same capsule, led by the chosen chip (tap to go back) and ended by AUTO (Eye Pale while automatic). A native horizontal scroll of ticks every 12pt (major ticks labelled in mono 9pt Steel) under a fixed 2pt Eye Pale index, with the value above in mono 15pt. Momentum and snapping are the system's; a selection haptic fires only for stops a finger moves past. While automatic it follows the camera and sets nothing.
- **Histogram:** 96x36 on dark-tinted glass at the top left, Frost fill on a square-root scale, amber bars at either end when highlights or shadows clip.
- **Focus peaking:** amber cells over sharp edges while the focus dial is open; the viewfinder magnifies 2.5x around the last tapped point while the dial turns (no zoom with Reduce Motion).
- **Viewfinder aids** (`ViewfinderAidsViews.swift`): frame guides are a 1pt Eye Pale outline over a 3pt dark hairline, outline only. False colour uses the state colours by meaning (red: detail lost at black or white; amber: about to clip; green: mid grey) at 85%, with a legend on dark-tinted glass beside the histogram's place. The re-take overlay is the earlier photo at an adjustable opacity (or its white outlines), with its controls on a dark-tinted glass capsule under the HUD. The lens hint is an amber capsule with black text, like an attention tag.
- **Zoom stops** also carry the 35 mm-equivalent focal length below them (mono 11pt Steel); dragging along them zooms, with the zoom shown in mono 15pt on dark glass above.
- **Library button:** 52pt thumbnail, 6pt corners with a rim; pending count as an Eye Pale mono badge.
- **Recording clock:** glass capsule with an 8pt red dot and a 20pt clock (`ClockText`).
- **Dictaphone face** (`DictaphoneFace`): one focus at a time. Idle, the orb (`VoiceOrb`), the clock at zero in Dim Steel and one quiet footnote line; the options (stereo, live transcript, pre-roll) sit behind the `WAV 24/48` tag's menu as well as in Settings. While recording, the orb steps back and the face is the 64pt clock and the scrolling waveform with its amber marker lines; the HUD drops its own clock and marker tag. Under them, one Steel footnote line names the input (and stereo, or amber when stereo isn't available); once there are markers it counts them and opens them, to name, with a tap. The live transcript, when on, is one Steel line that opens to six with a tap. Nothing else: Mark, the shutter and Dark are the shutter row.
- **Orb** (`VoiceOrb`): a 200pt lens of untinted glass in the middle of three Frost waves that run the width of the screen behind it, crisp outside the lens and diffused through it. They swell with the input level while pre-roll listens (the only time the idle microphone is on), and an ice-steel light behind the lens brightens with it. Holds still under Reduce Motion.
- **Player** (`RecordingPlayerView`): the waveform to scrub (120pt, on the ground, no pane) and a 72pt pale play are the top; speed and ±15 s flank play, and More (ellipsis) holds voice boost, the summary (a sheet) and a disguised-voice copy. Voice boost, while on, shows as an Eye Pale outlined capsule that turns it off. Transcript and Markers are a two-part segmented control below.

### App icon
`App/Assets.xcassets/AppIcon` carries default, dark and tinted variants of the frosted-glass jackdaw; the default sits on a charcoal gradient, lighter at the top. The interface palette is drawn from the glass.

## Do's and Don'ts

### Do:
- **Do** take every colour from `Theme`; a new state uses `live`, `intact` or `attention`.
- **Do** put content on `.pane` / `Card` / `FactTable`, and controls over media on `.glass`.
- **Do** give each view at most one pale pill, for its main action.
- **Do** set SF Mono for hashes, times, keys and sizes, and `ClockText` for running clocks.
- **Do** keep native lists, toggles and pickers native, styled only by `listRowBackground(Theme.surface)` and the tint.
- **Do** check new text against the lightest pane (`inset-top`) for 4.5:1.

### Don't:
- **Don't** use a hue for decoration, selection or branding; selection is Eye Pale.
- **Don't** use system `.red`, `.green`, `.orange`, `.yellow` or `.blue`; they are not the fixed state colours.
- **Don't** put glass behind content, or a steel pane over the viewfinder.
- **Don't** light a pane from below or add drop shadows.
- **Don't** set prose, labels or buttons in mono.
- **Don't** write uppercase or tracked section labels above titles.
- **Don't** replace native controls with custom look-alikes.
