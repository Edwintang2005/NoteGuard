# NoteGuard

A Goodnotes-style iPad notes app that works directly on PDFs in the Files app, built for a
cracked screen and a passive (non-Bluetooth) stylus.

## What works today

- **Files-app native.** The home screen is the system file browser (PDFs only). Notebooks open and
  save *in place* wherever they live: iCloud Drive, On My iPad, Dropbox and so on. The app also shows
  up under "Open in…" for PDFs.
- **New notebooks** in Blank, Lined, Grid or Dotted (A4), saved as normal PDFs.
- **Three modes in the toolbar.**
  - **Hand** (notebooks open in it): one finger scrolls and nothing gets drawn by accident. Text
    boxes and images can be tapped, dragged, resized from the corners and (double-tap) edited.
  - **Pen**: opens the system tool palette (pen, fineliner, highlighter, pencil, crayon and more,
    colours with opacity, widths, pixel/object eraser, lasso for handwriting, ruler, undo/redo). One
    finger or the stylus draws; two fingers scroll and zoom. Tap the pen again, or the hand, to close
    it, which also saves straight away. The palette can be dragged to any edge or float; its position
    and tool are remembered, and it steps aside while a sheet, picker or prompt is open.
  - **Laser**: glowing red lines with a dot at the tip, for presenting. They fade away once the
    screen has been left alone for 3 seconds and are never saved. While pointing, holding still
    doesn't select text and passing over a link doesn't follow it.
- **Fits any window.** Every toolbar button is a 44-point target. In narrow windows (Split View,
  Slide Over, Stage Manager) the title shortens and less-used buttons move into a More menu; Close
  and the shield are always on the bar.
- **Draw and hold for shapes.** Pause at the end of a stroke to snap it to a line, angle, triangle,
  rectangle, polygon, circle or ellipse (preview while holding, applied on lift). Undo once to get
  the freehand stroke back.
- **Rename, share and print** from the title menu. Move, duplicate, tag and delete are in the file
  browser's long-press menu, same as Files.
- **Text boxes and images.** Insert a text box, a photo or an image from Files. In hand mode, drag one
  to move it, drag a corner to resize it (images keep their shape), double-tap to edit text, and
  tap for an edit menu with text size, duplicate and delete. Text boxes are standard PDF FreeText
  annotations in Helvetica, so every PDF reader shows them the same.
- **Pages.** A sidebar of thumbnails on the left that include your handwriting: tap to jump, drag to reorder,
  long-press to duplicate, bookmark, save as template or delete. Templates: Blank, Lined, Grid,
  Dotted, Cornell Notes, Music Staves, Weekly Planner, plus any page you save as your own template.
  Scroll on past the end of the last page and let go to add another page of the same paper (its
  template is recognised from the page itself); after an imported PDF's last page you get a blank page.
- **Lecture slides and other layered PDFs.** Apple's PDF renderer (used by Preview and PDFKit) ignores
  PDF layers and can flood a page with colour when link text is drawn as a clipping mask, as LaTeX
  Beamer slides do. NoteGuard rewrites such pages for display only: hidden and print-only layers stay
  hidden (including embedded graphics in a layer and layers chosen by visibility expressions), link
  text gets its colour back, and click-to-reveal pop-ups open and close when their link is tapped,
  including "one at a time" pop-up groups and links that change several layers in a row.
- **Links and text.** In hand mode, tap a link to follow it: internal links jump to their page, web
  links open in the browser. Long-press text in the PDF to select and copy it.
- **Find and go to page.** The magnifying glass (or ⌘F) opens the system find bar: matches are
  highlighted and you step through them. The page counter in the bar ("12 / 36") jumps to a page.
- **Picks up where you left off.** Each notebook reopens on the page (and spot) you were reading,
  remembered on this iPad for the last few hundred notebooks, and kept through renames and app updates.
- **Palm rest.** For passive styluses, which can't tell a resting hand from a pen: long-press the
  pen button (or use the hand in the pen palette) to turn on a band along the bottom where touches
  are ignored while the pen is out. Drag its handle to make it taller or shorter; a wide touch such
  as a palm can't move it.
- **Bookmarks** are the PDF's outline, so other readers list them too (and outlines that came with a
  PDF, such as a textbook's chapters, show up in the Bookmarks tab).
- **Everything is undoable:** strokes, shapes, page add/delete/move/duplicate, bookmarks, text and
  image edits. Ink undo works even after its page has scrolled off screen, and a new text box is
  one undo step however much was typed into it.
- **Recolour.** Select ink with the lasso, or tap a text box, and pick a colour (the palette's
  swatches or any colour from the picker). Highlighter ink keeps its transparency.
- **Saving never rewrites your PDF.** NoteGuard appends its changes (ink, text boxes, images, and
  page or bookmark changes) to the end of the original file as an incremental update, the way
  Acrobat does, so the original bytes, layers and links stay exactly as they were. Each save
  replaces the previous update from the same session rather than piling up, and only pages you
  changed are written: other pages' ink, text boxes and images (including other apps' text boxes
  and ink NoteGuard can't read) are kept byte for byte. Bookmarks that came with the file keep their
  colour, style and zoom when you add or remove others, and a duplicated page keeps its links.
  (PDFKit's own save rewrites every page on iOS, which strips layers and can bake broken rendering
  into slides.)
- **Saving never fails silently.** If a notebook can't be written (moved, deleted, offline, iPad
  full), NoteGuard says so and offers Try Again or Save a Copy; closing waits until the work is
  saved or you choose to close without saving. If the file changes elsewhere while it's open (iCloud
  sync, another app), the notebook reloads with the new version. A file is only ever open in one
  window at a time.
- **Ink lives inside the PDF, as vectors.** Each page's handwriting is saved as a standard PDF
  annotation drawn with vector paths (textured pencil/crayon/watercolour strokes as 288 dpi images),
  so Files, Preview and Acrobat show it crisply at any zoom. The same annotation carries the raw
  PencilKit strokes, so reopening in NoteGuard gives back fully editable ink. No sidecar files.
  
- **Dead-zone shield (optional).** On first launch NoteGuard asks once whether part of the screen is
  unreliable; only a yes opens the zone editor, and otherwise the shield is just a quiet icon whose
  menu offers to mask off part of the screen later. Map the area by painting over the crack with
  a brush, tracing an outline, or dragging out a rectangle or ellipse. The editor has Undo and
  Cancel, asks before Clear All, and changes take effect only on Done. Ghost touches from the crack
  can't take it over: a zone moves only once selected, and a touch that hasn't moved gives way to
  a new one. Exactly the masked area is ignored, with no margin around it. Zones are saved on the device (not synced, since a crack belongs to one iPad). Any touch that *starts* inside a zone is swallowed before the app sees it. Strokes
  that start outside and drift in keep drawing.

## How the shield works

Small transparent windows float above the app, covering the zones. Touches that land in a zone go
to one of those windows and are discarded. Everything else reaches the app normally. The windows
have to stay zone-sized: a pass-through window stops the system Files browser (which runs in
another process) from receiving touches anywhere it covers. So each zone gets its own windows: a
rectangle gets one, and round or freehand zones are cut into strips along their outline.

On the Files browser screen a strip of up to about 24 points around a round or freehand zone may
also ignore touches; inside notebooks only the outline itself does. The shield windows never take
keyboard focus.

If a zone ever covers the buttons needed to turn the shield off, open the Settings app → NoteGuard
and switch on **Turn Off Touch Shield**, then go back to NoteGuard.

Zones are stored against the physical glass (the screen's fixed, home-button-down coordinate
space), so they stay on the crack through rotation, Split View and Stage Manager.

## Project layout

| Path | What it is |
|---|---|
| `NoteGuard/App/` | App and scene delegates (window setup, "Open in", shield refit on resize) |
| `NoteGuard/Browser/` | Files browser home screen, new-notebook flow |
| `NoteGuard/Document/` | `NoteDocument` (load/save, undoable page/bookmark/object edits), `InkRenderer` (vector ink), ink and image annotations, templates |
| `NoteGuard/Notebook/` | Notebook editor: PDF view, per-page PencilKit canvases, toolbar, page sidebar, Select tool, shape snapping |
| `Tests/NoteGuardTests/` | Unit tests (Swift Testing): shapes, zones, save/reopen, undo, templates, vector-ink accuracy, save speed |
| `tools/make_icon.swift` | Draws the app icon (`make icon`) |
| `docs/` | Public website on GitHub Pages: home, support and privacy policy |
| `appstore/` | App Store listing text, review notes, screenshots |
| `NoteGuard/Shield/` | Dead-zone model, shield window, shield menu |
| `NoteGuard/ZoneEditor/` | Full-screen zone editor (freehand / rectangle / ellipse) |
| `NoteGuard/Assets.xcassets` | App icon (1024px, no alpha) |
| `NoteGuard/PrivacyInfo.xcprivacy` | Privacy manifest (UserDefaults reason CA92.1; no tracking or data collection) |
| `project.yml` | XcodeGen spec, the source of truth for the Xcode project |
| `Makefile` | `make project` (regenerate), `make build` / `make release` (compile checks), `make test` (unit tests on an iPad simulator) |
| `scripts/pick-ipad-sim.py` | Picks an iPad simulator on the newest installed iOS (shared by `make test` and CI) |
| `.github/workflows/ci.yml` | GitHub Actions on pushes and PRs: project drift check, unit tests, Debug and Release builds. Third-party actions are pinned to commits |

## Working on the project

`NoteGuard.xcodeproj` is **generated** from `project.yml` with `make project`, but **committed**,
because Xcode Cloud builds from a plain clone and fails without it. After adding or renaming files,
run `make project` and commit the regenerated project with the change. Never change settings in
Xcode's UI (signing, versions, Info.plist): they're overwritten on the next regeneration. XcodeGen
is pinned in `.xcodegen-version`, and `make project` refuses any other version.

Signing (team `3L8Q3U3WY3`, bundle `com.NoteGuard.app`) lives in `project.yml`.

## Release pathway (same as Pair and Red String)

1. **Push to `main`** on GitHub.
2. **GitHub Actions** (`ci.yml`) checks the committed project matches `project.yml`, then builds
   Debug and Release unsigned with warnings as errors.
3. **Xcode Cloud** (workflow configured in App Store Connect, start condition: branch changes on
   `main`) archives the `NoteGuard` scheme in Release and uploads to TestFlight. Xcode Cloud stamps
   its own build numbers on these. The workflow's `manifest.json` lives in
   `NoteGuard.xcodeproj/xcshareddata/xcodecloud/` and is written by Xcode when the workflow is created.
4. The build lands in **TestFlight → Internal Testing** and installs via the TestFlight app.
5. **App Store**: in App Store Connect, add the tested TestFlight build to the app version and
   submit it for review. The listing text, review notes, privacy answers and screenshot list are
   in [`appstore/AppStore.md`](appstore/AppStore.md) and the screenshots in `appstore/screenshots/`.
   The public site (home, support, privacy policy) is in `docs/` and served by GitHub Pages at
   https://edwintang2005.github.io/NoteGuard/.

The version users see is `MARKETING_VERSION` in `project.yml` (1.1); raise it for each App Store
release. For a manual upload instead: Product → Archive (destination "Any iOS Device"), then
Organizer → Distribute App → TestFlight & App Store. Bump `CURRENT_PROJECT_VERSION` first.

## Install on your iPad directly

Open `NoteGuard.xcodeproj`, connect the iPad, select it as the run destination, and press Run.
Enable Developer Mode on the iPad if prompted (Settings → Privacy & Security → Developer Mode).

On first launch, answer "Mask Off Part of the Screen" to open the zone editor: trace around the
crack, tap Done, then press around the crack. Each blocked touch flashes red and bumps the counter
in the shield menu.

## Known gaps

- Textured inks (pencil, crayon, watercolour) are saved as high-resolution images rather than vectors.
- Encrypted PDFs, and the rare file NoteGuard can't parse, are still saved by PDFKit's full rewrite,
  which drops layers (optional content) on iOS.
- Saving runs on the main thread. Each save redraws only the pages whose ink changed since the
  last save (others come from a cache), but a page of very heavy handwriting can still cause a
  brief pause.
- A file that changes elsewhere while it's open is reloaded; if iCloud reports a conflict between
  versions, they're left for the Files app to resolve.
- Inside the Files browser itself the zone tint may not be visible, though blocking still applies.
