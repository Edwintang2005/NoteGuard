# NoteGuard — App Store submission pack

Everything App Store Connect asks for, ready to paste, plus what still has to be done by hand.
Field lengths are checked against Apple's limits.

## 1. Before you submit (checklist)

Done in the code (this repository):

- [x] Version 1.1 (`MARKETING_VERSION` in `project.yml`, used by `Info.plist`). Xcode
      Cloud stamps its own build numbers.
- [x] App icon: 1024 × 1024, no transparency.
- [x] Privacy manifest (`PrivacyInfo.xcprivacy`): no tracking, no data collected, UserDefaults
      declared with reason CA92.1. No other required-reason APIs are used.
- [x] Export compliance: `ITSAppUsesNonExemptEncryption = NO`, so no encryption questions per build.
- [x] iPad only, all four orientations (needed for Split View and Stage Manager), launch screen.
- [x] No account, no network calls of its own, no third-party SDKs.

To do in App Store Connect / outside the code:

- [ ] **Create the app record**: My Apps → + → New App. Platform iOS, bundle ID
      `com.NoteGuard.app`, SKU e.g. `noteguard-ios`, primary language English (Australia).
      Check the name "NoteGuard" is free; if not, use "NoteGuard: PDF Notes" or similar.
- [ ] **Turn on GitHub Pages** (once): repository Settings → Pages → Build and deployment →
      Source "Deploy from a branch", branch `main`, folder `/docs`, Save. The site is in `docs/`.
- [ ] **URLs** for App Store Connect (live once Pages is on):
      - Privacy Policy URL (App Privacy): `https://edwintang2005.github.io/NoteGuard/privacy.html`
      - Support URL (version page): `https://edwintang2005.github.io/NoteGuard/support.html`
      - Marketing URL (optional): `https://edwintang2005.github.io/NoteGuard/`
- [ ] **Screenshots**: upload the five in `appstore/screenshots/` to the iPad 12.9"/13" slot (§6).
- [ ] **App Privacy questionnaire**: answer "No, we do not collect data from this app" (§4).
- [ ] **Age rating**: answer "None" to every question → 4+ (§5).
- [ ] **Pricing and availability**: choose price and countries.
- [ ] **Build**: pick the Xcode Cloud build of the release commit (it appears under TestFlight
      first). Test that exact build on your iPad before submitting.
- [ ] **App Review information**: paste the review notes (§3); no sign-in needed.
- [ ] Submit for review.

Worth testing on a real iPad with the release build first (not reproducible in the simulator):
touches inside a mapped zone are ignored and the zone flashes; Settings → NoteGuard → Turn Off
Touch Shield works; deleting a notebook's file in Files while it's open shows the "Couldn't save"
alert on close.

## 2. Listing text

**Name** (30): `NoteGuard`

**Subtitle** (30), pick one:
- `Handwrite on PDFs, in place` (27)
- `PDF notes for cracked screens` (29)

**Category**: Productivity (primary), Education (secondary)

**Promotional text** (170, can change without review):

> Write, highlight and present on your PDFs right where they live in Files. Cracked screen? Mask off the damaged area and NoteGuard ignores touches there.

**Keywords** (100):

```
pdf,annotate,handwriting,notes,stylus,markup,lecture,slides,cracked screen,laser,notebook,planner
```

**Description** (4000):

> NoteGuard is a notebook for your PDFs. Open any PDF from the Files app, iCloud Drive or another storage provider and write on it with Apple's pen tools. Your notes are saved inside the PDF itself, in place, so the file you open in NoteGuard is the same file you share, print or open in any other app.
>
> WRITE AND MARK UP
> • Pen, fineliner, highlighter, pencil, crayon, watercolour and more, with colours, widths, an eraser and a ruler.
> • Draw and hold to snap a stroke into a clean line, rectangle, circle or other shape.
> • Lasso handwriting to move, resize, recolour, duplicate or delete it.
> • Add text boxes and images, then move, resize and recolour them.
> • A palm rest for passive styluses: rest your hand on the screen while you write.
> • Everything can be undone.
>
> MADE FOR LECTURE SLIDES AND REAL PDFS
> • NoteGuard adds your notes to the end of the original file instead of rewriting it, so slides, links and layers stay exactly as they were.
> • Pop-up layers in LaTeX Beamer slides open and close as intended, and text drawn as coloured links shows correctly.
> • Tap links to follow them, and long-press to select and copy text.
> • Search a PDF's text, jump straight to a page, and reopen each notebook where you left off.
>
> PAGES AND PRESENTING
> • Page thumbnails with your handwriting: reorder, duplicate, bookmark and delete pages.
> • Add pages from templates: blank, lined, grid, dotted, Cornell notes, music staves, weekly planner, or your own.
> • Laser pointer with fading trails or a simple dot, for presenting from your iPad.
>
> A SHIELD FOR CRACKED SCREENS
> If a crack or damaged area on your screen registers touches you didn't make, map it once with rectangles, ellipses or a freehand outline. NoteGuard then ignores touches that start there, while the rest of the screen works normally. You choose whether to use it; NoteGuard asks once and otherwise stays out of the way.
>
> PRIVATE BY DESIGN
> No account, no tracking and no data collection. Your files stay wherever you keep them.

**What's New** (version 1.0): `First release.`

**What's New** (version 1.0.1):

> The shield button in the file browser now opens the Touch Shield settings: turn the shield on or off, show or hide masked areas, and edit them.

**What's New** (version 1.1):

> • Scroll past the end of the last page to add a new page on the same paper (lined, grid, your own template…). At the end of an imported PDF you get a blank page.
> • Find: search a notebook's text with the magnifying glass or ⌘F.
> • Tap the page number to jump to any page.
> • Notebooks reopen where you left off.
> • Palm rest: long-press the pen to turn on a band where a resting hand is ignored.
> • Slides with layered pop-ups and coloured links display more faithfully, and saving keeps more of the original file's bookmarks and links.

**Copyright**: `2026 Edwin Tang`

## 3. App Review notes

> NoteGuard needs no account. To try it:
>
> 1. On first launch you're asked "Is part of your screen unreliable?". Tap "No, My Screen Is Fine" to skip, or "Mask Off Part of the Screen" to try the shield: drag out a rectangle, tap Done, then tap inside it. Those touches are ignored (the area flashes red) while the rest of the screen works. The shield button in the toolbar turns it off or edits the area. If an area ever covers the controls, Settings → NoteGuard → Turn Off Touch Shield switches it off.
> 2. Tap + in the file browser to create a notebook, or open any PDF.
> 3. In a notebook, the hand button scrolls and moves text boxes and images; the pen button opens the drawing tools; the laser button is a presentation pointer. Notes are saved into the PDF.
>
> The app uses only the system document browser and does not collect data or connect to any server of its own. Web links inside a PDF open in Safari.

## 4. App Privacy answers

- Do you or your third-party partners collect data from this app? **No.**
- Result shown on the store: **Data Not Collected**.
- Tracking: **No.**

(Matches `PrivacyInfo.xcprivacy`. Files are read and written only where the user keeps them;
the dead-zone map, settings and saved templates stay on the device in the app's own storage.)

## 5. Age rating

Answer "None" / "No" to every content question. There's no in-app web browser (links open in
Safari), no user-generated content shared between users, and no purchases. Result: **4+**.

## 6. Screenshots

Ready to upload: `appstore/screenshots/`, five 2064 × 2752 portrait PNGs (an accepted iPad
12.9"/13" size), captured from the iPad Pro 13-inch simulator with a clean 9:41 status bar. Upload
them in this order:

1. `01-write-on-pdfs.png`: lecture slides with highlights and handwritten notes, pen tools open.
   Caption: *Write on any PDF, right where it lives*.
2. `02-lasso-recolour.png`: a lasso selection with the Colour menu. Caption: *Move, resize and
   recolour your handwriting*.
3. `03-pages-and-notes.png`: the page sidebar and a page of handwritten notes. Caption: *Pages,
   templates and bookmarks*.
4. `04-mask-cracked-screen.png`: the zone editor masking off part of the screen. Caption:
   *Cracked screen? Mask it off*.
5. `05-files-browser.png`: the file browser with a few notebooks. Caption: *Works with Files,
   iCloud Drive and more*.

The sample notebooks come from `Tests/NoteGuardTests/ScreenshotFixtures.swift`, which is off by
default. To regenerate them on the iPad Pro 13-inch simulator, run the command in that file's
header, then capture with `xcrun simctl io booted screenshot <file>.png`.

The laser pointer isn't in this set: the simulator's synthetic touches don't draw its trail. A
sixth shot taken on your iPad with the stylus (laser trail over a slide) would round the set out.
