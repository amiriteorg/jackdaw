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
    fontSize: "20pt (the recording chip, in every mode) / 96pt (the self-timer count)"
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
  hud-caption:
    fontFamily: "SF Pro"
    fontSize: "11pt"
    fontWeight: 600
  hud-value:
    fontFamily: "SF Mono"
    fontSize: "15pt"
    fontWeight: 500
  support:
    fontFamily: "SF Pro"
    fontSize: "13pt (.footnote)"
    fontWeight: 400
rounded:
  thumb: "6pt"
  inset: "12pt"
  card: "18pt"
  pill: "9999px"
spacing:
  xxs: "2pt"
  xs: "4pt"
  s: "8pt"
  m: "12pt"
  l: "16pt"
  xl: "24pt"
  xxl: "32pt"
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
  chip:
    textColor: "{colors.primary}"
    typography: "{typography.hud-tag}"
    rounded: "{rounded.pill}"
    height: "28pt"
    padding: "0 10pt"
  chip-selected:
    backgroundColor: "{colors.eye}"
    textColor: "{colors.on-pale}"
    rounded: "{rounded.pill}"
  icon-button:
    size: "44pt (28pt on the capture HUD, in a 44pt target)"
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
- **Solid Steel** (`surface`): native list row backgrounds (Settings, Verify, Edit copy, setting a PIN). Entering the PIN is on Night Black with the pale pill, like any other screen. **Raised Steel** (`raised`): small solid backings such as badges and image chips in the forensic inspector.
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
- **Clock** (SF, monospaced digits; medium below 36pt, light at display sizes; 20pt in the recording chip on the HUD, the same in video and audio, and 96pt for the self-timer count; relative to `.largeTitle` so it scales): times and counters only, drawn by `ClockText`.
- **Headline** (SF `.headline`, semibold): titles inside panes and overlays ("Camera stopped").
- **Body** (SF `.subheadline`): FactTable rows and pane copy; footnotes and captions in `.footnote` / `.caption`.
- **Section label** (SF `.footnote` semibold, Steel, sentence case): a card's heading ("Capture", "Notes", "Text in photo"), with an optional qualifier at the trailing edge in the same style ("signed", "on device"). Implemented as `Eyebrow` in Theme.swift; it is a card heading, not a kicker above a title.
- **Data** (SF Mono, medium): hashes, signed times, keys, sizes, sequence numbers, transcript times; FactTable values when `monoValues` is set.
- **HUD tag** (`TypeScale.hudTag`, SF Mono 11pt semibold): chip text over the viewfinder (JPEG, NO GPS, the hand-set values "1/20 · 5600K"), where the text is a value. A word that isn't a value ("Locked", "Swipe up to lock") is `hudCaption`, SF 11pt semibold. Dial values and the zoom readout are `hudValue`, SF Mono 15pt medium.
- **Support** (`TypeScale.support`, `.footnote`): one supporting line under a control or card, at most two lines; also the line the shutter shows while held. Never mono.

The names are `Theme.TypeScale` in `App/Design/Tokens.swift`: `title`, `headline`, `body`, `support`, `label`, `data`, `hudTag`, `hudCaption`, `hudValue`; clocks stay `ClockText`. Only the HUD sizes are fixed, and they keep the large-content viewer.

### Named Rules
**The Compared-Data Rule.** Mono is only for data people compare: hashes, times, values, sizes. Prose, labels and buttons are SF.

**The Sentence-Case Rule.** Section labels are sentence-case SF in Steel. No uppercase, tracked kickers above titles.

## Layout

Native iOS structure: `NavigationStack`, grouped `List`/`Form`, sheets and full-screen covers; layouts follow the platform's margins. Content stacks of Cards use 12pt between items inside a card and 16pt card padding. FactTable rows are 12pt horizontal by 10pt vertical with a 1pt hairline between. Every touch target is at least 44pt (a `Chip` stretches its 28pt capsule to a 44pt row; zoom stops sit in 44pt frames; mode items are 72x44).

Spacing follows a 4 pt grid, `Theme.Space`: `xxs 2, xs 4, s 8, m 12, l 16, xl 24, xxl 32`. A 1 pt hairline is a stroke, not spacing.

The capture screen has three zones. At the top, one 44 pt row of chips (the HUD). At the bottom, three tiers of fixed height, 6 pt apart: (a) the zoom stops, or the manual band in their place (52 pt); (b) the mode picker (44 pt); (c) the shutter row (80 pt: library thumbnail left, shutter centre, the MANUAL tool right; Mark and Dark replace them while recording). No tier is text. The mode picker never moves or disappears: it dims to 35% while the manual band is open (a mode tapped then closes the band) or a timer runs, and the lock hint takes its place while recording. Between them, the picture: a photo's 4:3 frame sits in the room between the HUD and the controls, so the controls are in a band of ground below it, as in Camera; on a phone too short for that it sits under the HUD and the controls overlap its foot (`CaptureLayout` in JackdawCore). Video's 16:9 frame is shown whole, centred, with the HUD and controls over it and a scrim behind the controls. The dictaphone's face fills the room between the HUD and the controls.

## Elevation & Depth

Depth is light, not shadow. Two materials:

- **Steel pane** (`.pane(_:)`): the `pane` gradient, a halftone screen (1.5pt dots on a 4pt pitch, 5% opacity) masked to fade out by the vertical centre, a white sheen from 5% at the top to 0 at 40%, and a 1pt rim stroked from white 22% at the top to 3% at the bottom. A pane set inside another uses the `inset` gradient and drops the halftone and the sheen, so dim text on it keeps its contrast.
- **Glass** (`.glass(_:tint:interactive:)`): `glassEffect(.regular)` on iOS 26; before it, `.ultraThinMaterial` plus an optional 35% tint and the same rim. Over the viewfinder, a mode change or lens change holds the last frame under a blur (`CameraPreview.Cover`): fully blurred for a mode change, carried to the new frame's shape, then faded to the live picture; about a third of the blur for a lens change, in over 0.12 s and out over 0.3 s.

No drop shadows are used on panes or controls.

### Named Rules
**The Top-Light Rule.** Every pane is lit from the top: lighter fill, sheen and brightest rim at the top edge, fading down. Never invert it, and never light a pane from the side.

**The Glass-Is-Controls Rule.** Glass is for the control layer floating over the viewfinder, a photo or a video. Content (cards, tables, details) uses the steel pane, never glass.

## Shapes

Continuous-corner rounded rectangles and capsules. `Theme.Radius`: cards 18pt (`card`, also `Theme.cardRadius`), inset panes 12pt (`inset`), thumbnails 6pt (`thumb`), and the shutter's stop square 6pt (`stop`). Nothing else: a hand-built circle is `Circle()`. Buttons, HUD tags, the mode picker and segmented-style controls are capsules; zoom stops, round tools and the shutter are circles. The rim is always a 1pt stroked border, inside the shape.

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

### Chip (`Chip`)
The one chip: a 28pt capsule, 10pt side padding, 4pt between an optional leading symbol, the text and an optional trailing glyph (the chevron on a chip that opens a menu). Mono `hudTag` for values, SF `hudCaption` for words. Its touch area is always at least 44pt tall. Surface `media` (over the viewfinder) is glass; surface `content` is an inset pane. Tones: neutral (Frost on glass), quiet (Steel on glass, a setting that is off: NO GPS), selected (On Pale on Eye Pale, an active setting: a timer, AE/AF LOCK, hand-set values), and the state colours. Over media a state is the colour with black text (NOT SIGNING, NO SOUND, low storage, a stale fix); over content it is the colour at 14% with the colour as text. `chip.face` is the capsule alone, for a chip set inside another control.

On the capture screen the HUD is one row of chips: idle, the format, the timer, location, what is set by hand and warnings, then settings; recording, the clock, the timecode (video) and the marker count. Storage shows only when it runs low (under 100 photos, 10 minutes of video or an hour of audio), in attention tone, red when nearly full.

### Icon button (`IconButton`)
A round icon control of interactive glass over media: 44pt, or chip height (28pt) in a 44pt target on the capture HUD (settings). Its symbol turns with the phone; the glass doesn't. Close and info in the gallery and viewer, zoom in the timeline.

### Shutter (signature)
The icon's eye. An 80pt glass ring stroked 4pt in Eye Pale, a 64pt Eye Pale disc with a faint On Pale iris ring, then the pupil: a 14pt On Pale dot for photo, a 30pt red dot for video and audio, a 28pt red rounded square (`Radius.stop`) while recording. Press scales to 0.94 (`Motion.feedback`); the pupil changes with `Motion.control`.

What the next capture signs ("RAW · 24 mm · location off · timestamp") is the shutter's VoiceOver value, and touching and holding the shutter shows it above the shutter in a dark-tinted glass box, SF `support`, for a moment after release; a hold takes no shot. Nothing else is written over the viewfinder: the tips for the controls are in the walkthrough's capture step and in each manual control's VoiceOver hint.

While recording the shutter stops the recording. A swipe up from it locks the recording: the shutter is then its one stop control (VoiceOver: "Stop recording", value "Locked"), and the volume buttons and the Camera Control can't end it.

### Capture controls
- **Zoom stops:** one 48pt track of dark-tinted glass (`glass(Capsule(), tint: ground 60%)`) holding the stops in 44pt cells; their numbers are mono 12pt Frost on the track, never on glass of their own, so they read over any scene. The stop in use is a 36pt Eye Pale disc with the exact zoom in On Pale ("1×", "4.1×"); it slides to the next stop with `Motion.control` (at once with Reduce Motion). A selection haptic at each stop reached. Only the label turns with the phone, never the glass (an animated turn of Liquid Glass balloons it). No label under them: the focal length shows on the zoom dial while dragging, and in the selected stop's VoiceOver value.
- **Zoom dial:** dragging along the stops replaces them with a dial as wide as the controls (at most 420pt), springing in with `Motion.panel`. A 38pt glass track tinted 55% ground, marked every quarter doubling of zoom on a log scale (marks passed are Frost, the rest Steel), the stops as longer marks with their mono 10pt names; a 54pt glass bead frosted with 22% Eye Pale carries the zoom in mono 15pt (`hudValue`) and the focal length rides above it in a small dark capsule, only while dragging. Bead and track sit in one `GlassGroup` (`GlassEffectContainer` on iOS 26), so the bead swells out of the track as one piece. Dragging right zooms in and the mark under the finger stays under it; within 0.06 of a doubling of a stop the drag rests on it (`ZoomDial.detent`), a detent you feel by its selection haptic. No haptic between stops.
- **Mode picker:** a glass capsule of 72x44 items (13pt semibold, tracked 1.4); the selected mode is Frost with a 4pt dot under it, others Dim Steel. The labels are uppercase (PHOTO, VIDEO, AUDIO), following the system Camera's mode switch. It stays in its tier: 35% while the manual band is open or a timer runs; while recording, the lock hint in its place, a quiet chip ("Swipe up to lock", rising with the thumb) that becomes "Locked".
- **Round tool:** 60pt interactive glass circle, 18pt symbol over a 9pt mono caption (MANUAL when idle; Mark and Dark while recording). When what it opens is on, a 2pt Eye Pale ring and an Eye Pale symbol, never a filled disc: the shutter stays the only pale disc in the row. MANUAL never disappears in photo or video: while the camera isn't ready it is 40% and disabled.
- **Manual strip** (`ManualPanel`): a capsule of dark-tinted glass (`glass(_, tint: Theme.ground)`, for legibility over bright scenes) holding five 44pt chips, Focus, Shutter, ISO, WB, EV, in the zoom stops' tier, rising in as a panel. Caption `hudCaption` (SF 11pt semibold, Steel, sentence case), value mono 15pt semibold. Every chip shows the value in use, live, with one meaning: set by hand it is Frost; chosen by the camera it is Steel after a Dim Steel "A" (A 1/120, A 64, A 0.62, A 5200K). EV has no automatic value, so it shows ±0 or the compensation. The chip being edited is Eye Pale. False colour is not here: it is a switch in the photo format menu, beside the frame guide.
- **Dial** (`ScaleDial`): replaces the strip in the same capsule. The chip it came from leads it (tap to go back), showing the value at 17pt; AUTO ends it (Eye Pale while automatic; ±0 for EV); the two ends are the same width (76pt), so the index sits in the middle of the band. A native horizontal scroll of crisp 1pt ticks every 12pt (major 16pt Frost, labelled in mono 10pt Steel; minor 9pt Dim Steel) under a fixed 2pt Eye Pale index. Momentum and snapping are the system's; a selection haptic fires only for stops a finger moves past. While automatic it follows the camera and sets nothing. Strip and dial never show together: the face going fades out in 0.07s, then the one coming fades in.
- **Histogram:** 96x36 on dark-tinted glass at the top left, Frost fill on a square-root scale, amber bars at either end when highlights or shadows clip.
- **Focus peaking:** amber cells over sharp edges while the focus dial is open; the viewfinder magnifies 2.5x around the last tapped point while the dial turns (no zoom with Reduce Motion).
- **Viewfinder aids** (`ViewfinderAidsViews.swift`): frame guides are a 1pt Eye Pale outline over a 3pt dark hairline, outline only. False colour uses the state colours by meaning (red: detail lost at black or white; amber: about to clip; green: mid grey) at 85%, with a legend on dark-tinted glass beside the histogram's place; it is switched on from the photo format menu and gives way to peaking while the focus dial is open. The re-take overlay is the earlier photo at an adjustable opacity (or its white outlines), with its controls on a dark-tinted glass capsule under the HUD. The lens hint is an amber capsule with black text, like an attention tag.
- **Library button:** 52pt thumbnail, 6pt corners with a rim; pending count as an Eye Pale mono badge.
- **Recording clock:** a chip-height glass capsule with an 8pt red dot and a 20pt clock (`ClockText`). In video the sound level is a 2pt line under the time (intact, amber near clipping, red at it), not drawn when silent.
- **Red edge:** a thin red line round the screen while recording, only when chosen in Settings (Red edge while recording, off by default); never in discreet mode. The red clock and the red stop square already say it is recording.
- **Dictaphone face** (`DictaphoneFace`): the same screen as photo and video: the same HUD row (`WAV 24/48`, location, settings; recording, the red clock chip and the marker count in the same place as video's) and the same three tiers (the first stays empty, as there is no zoom). The face fills the room between them and is the input: a 120pt waveform a quarter of the way down, at rest one row of quiet Dim Steel dots where the bars will be (the middle lifting with the level while pre-roll listens), filling from the right with Frost bars (amber near clipping, red at it) and amber marker lines as it records. Under it, one Steel footnote line: "Keeps recording when the phone locks" idle; the input (and stereo, or amber when stereo isn't available) while recording, which once there are markers counts them and opens them, to name, with a tap. The options (stereo, live transcript, pre-roll) sit behind the `WAV 24/48` chip's menu as well as in Settings. The live transcript, when on, is one Steel line that opens to six with a tap. Nothing else: Mark, the shutter and Dark are the shutter row.
- **Player** (`RecordingPlayerView`): the waveform to scrub (120pt, on the ground, no pane) and a 72pt pale play are the top; speed and ±15 s flank play, and More (ellipsis) holds voice boost, the summary (a sheet) and a disguised-voice copy. Voice boost, while on, shows as an Eye Pale outlined capsule that turns it off. Transcript and Markers are a two-part segmented control below.

### Motion (`Theme.Motion`)
Six curves, nothing else: `control` (snappy 0.22: chips, toggles, zoom stop, the shutter's pupil, the mode dot), `panel` (spring 0.38, bounce 0.12: the manual band and zoom stops, strip and dial, the lock hint, the coach card), `media` (spring 0.45, no bounce: the viewfinder's shape, the mode crossfade, the dictaphone face, icons turning with the phone), `feedback` (snappy 0.14: presses, a toast in, the hold line), `exit` (ease-out 0.25: a toast, the focus box, a cover going) and `seal` (spring 0.5, bounce 0.25: the seal settling on the thumbnail). Animate through `.motion(_:value:)`, `withMotion(_:_:)` and the `panel`, `pop` and `fadeUp` transitions: each becomes a 0.18s crossfade with Reduce Motion, and a transition that moves becomes a fade. Icons turning with the phone simply turn with Reduce Motion. A progress timer (HoldToConfirm) stays linear: it is a timer, not motion.

### Haptics (`Theme.Haptic`)
Five meanings: `selection` (a mode, a zoom stop, a dial detent, a tag released, a focus tap), `shutter` (rigid at 0.7: the shutter and a marker), `recordStart` (heavy) and `recordStop` (medium), `success` (a lock, of the recording or of focus, and the seal) and `error` (a wrong PIN). Each has a `sensoryFeedback` form.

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
- **Do** take spacing, radii, type, motion and haptics from the tokens (`App/Design/Tokens.swift`), and use `Chip` and `IconButton` rather than a new tag or round button.

### Don't:
- **Don't** use a hue for decoration, selection or branding; selection is Eye Pale.
- **Don't** use system `.red`, `.green`, `.orange`, `.yellow` or `.blue`; they are not the fixed state colours.
- **Don't** put glass behind content, or a steel pane over the viewfinder.
- **Don't** light a pane from below or add drop shadows.
- **Don't** set prose, labels or buttons in mono.
- **Don't** write uppercase or tracked section labels above titles.
- **Don't** replace native controls with custom look-alikes.
- **Don't** write over the viewfinder: no readout or teaching line; one row of chips at the top, three tiers at the bottom.
- **Don't** call `withAnimation` or `.animation` with a hand-picked curve; use a motion token.
