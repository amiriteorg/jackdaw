---
version: 1
slug: "app-design-theme-swift"
primary_target: "App/Design/Theme.swift"
related_targets: ["App/Capture/CaptureScreen.swift"]
---

---
version: 1
slug: "app-design-theme-swift"
primary_target: "App/Design/Theme.swift"
related_targets: ["App/Capture/CaptureScreen.swift"]
---

# Jackdaw visual system (app-wide)

Scope: every screen of the iPhone app, through App/Design/Theme.swift and the shared components, plus the capture screen's controls. Visitor mode: Operate. Audience: anyone documenting something (PRODUCT.md). Fixed by the user: red/green/amber stay the state colours. Everything else in the old graphite look may change; layouts, navigation and native controls stay.

## Direction contract

THESIS: Jackdaw is a glass instrument laid over the dark: controls are panes of cool frosted glass floating over what is being recorded, and content sits on steel-glass panes lit at the top edge, as in the icon. It refuses the generic graphite-card dark app (flat grey boxes, white pills) and any neon-on-black tech costume.

OWN-WORLD: ground night black #050608. Content panes: steel glass, a top-to-bottom fill from #222831 to #11151A, a soft sheen across the top 40%, the icon's halftone dot screen (1.5 pt on 4 pt, 5%) fading downward, and a specular rim (white 0.22 at the top fading to 0.03). Settings-shaped lists keep native grouped rows on solid steel #181C22. Controls over the viewfinder and media: Liquid Glass (iOS 26+), the system's ultra-thin material before. Text: frost white #EEF0F3, steel #A3AAB4, dim steel #959DA8. Tint: ice steel #C3CCD8. Main action: a pale steel glass pill (#E6EAEF to #BCC4CF) with near-black text. Type: SF for the interface, Doto dot-matrix for clocks and counters (the halftone dots inside the icon's glass). States: red #FF453A, green #34C759, amber #FFB020, unchanged.

STORY: the person sees a calm, precise tool whose controls never hide the picture; they trust what it shows because every surface reads as clear glass, and states are the only colour.

FIRST VIEWPORT: the capture screen: live viewfinder edge to edge; a row of small glass tags at the top (format, location, storage); zoom stops, mode picker and the shutter row at the bottom, all glass; the shutter is the icon's pale ringed eye, the library thumbnail left; the right slot holds the MANUAL tool when idle (the owner asked for Halide- and Leica-level manual control, December 2026) and Mark and Dark while recording; open, the manual controls are one band above the zoom stops and the mode picker steps aside, so nothing competes with the shot.

FORM: seed: none (pinned) "New app icon and visual style" with the attached icon, a frosted-glass jackdaw on black; the user chose "Everywhere".

FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
