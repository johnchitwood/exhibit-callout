# Exhibit Callout

A small Mac app for presenting PDF exhibits at trial. Draw a box over part of a page and that area zooms forward. The page shrinks and dims behind it. Click anywhere or press Esc and it flies back into place.

## Controls
| Action | How |
|---|---|
| Open exhibits | ⌘O, drag PDFs or photos (JPG, PNG, HEIC, TIFF) onto the window, or Finder ▸ Open With. Each exhibit gets its own tab. Password-protected PDFs ask for the password. A photo opens upright as a one-page exhibit at full resolution. |
| Callout | **C**, then drag a box. Drag again (on the dimmed page or inside a callout) for a **second callout**, shown side by side or stacked. A third replaces the second. |
| Highlight | **H**, then drag a box, on the page or right on a callout |
| Draw | **D**, then draw freehand in red, on the page or on a callout |
| Redact | **R**, then drag a black box over text |
| Pan/scroll/zoom | **P** (⌘= / ⌘- / ⌘0 to zoom in, zoom out, or fit) |
| Laser pointer | **L**, then move the mouse: a red dot shows on your screen and the jury's, on the page or on a callout |
| Spotlight | **S**, then drag a band: everything else dims, on both screens. Click to clear. |
| Find | ⌘F (or the search box), type, Return. ⌘G / ⇧⌘G for next and previous. Then press **Return** for a callout around the found line. The orange find highlight is never shown to the jury. |
| Redact every occurrence | ⇧⌘R, type a name or number: a black box goes over each match on every page (text PDFs only; scanned pages need OCR first) |
| Close callouts | Click without dragging, or press Esc |
| Change page | ← → ↑ ↓, Space, Page Up/Down, Home/End |
| Undo last mark / clear all | ⌘Z / ⇧⌘K |
| Saved callouts | Make one or two callouts, then ⌥⌘S saves them as a step. **]** and **[** step forward and back through the saved steps, turning pages as needed. Exhibit ▸ Delete Saved Callouts clears them. |
| Exhibit label | ⇧⌘L, e.g. "State's Ex. 12". Shown as a stamp, bottom right, on both screens with the page number. |
| Admission | ⇧⌘A marks the exhibit admitted. Exhibit ▸ Not Admitted / Demonstrative for the others. |
| Exhibit list | ⇧⌘E: every open exhibit with its label (editable) and status. Double-click to bring one to the front. |
| Page thumbnails | ⌃⌘S |
| Full screen (presenter screen) | ⌃⌘F |

## Jury display
**⇧⌘J** (or the TV button) opens the jury display on your second screen (TV or projector). It fills that screen and shows only the exhibit, callouts and marks: no toolbar, tools or thumbnails. It follows whichever exhibit tab you have in front. **B** blanks and unblanks the jury screen. The toolbar shows the jury status (LIVE or BLANK).
With only one screen connected, it opens as a preview window you can move around, useful for practicing.
Zooming in Pan mode is not mirrored: the jury always sees the full page plus your callouts.

**Admission safeguard (on by default):** an exhibit that isn't marked Admitted or Demonstrative is held back: the jury sees black and your status line says "Jury: HELD (not admitted)". Turn this off under Jury ▸ Keep Exhibits That Aren't Admitted Off the Jury Screen, or in the Exhibit List.

**Side by side (⌥⇧⌘J):** pins the page you're on to the left half of the jury screen. The right half keeps following whatever you show next, another page or another exhibit, with callouts. Press it again to go back to one exhibit.

**Courtroom safety while the jury display is open:**
- The Mac and both screens stay awake.
- If you make two Shortcuts named **Exhibit Callout Presenting On** and **Exhibit Callout Presenting Off** (Shortcuts app ▸ new shortcut ▸ "Set Focus" ▸ Do Not Disturb ▸ On / Off), the app runs them when the jury display opens and closes, so notifications are held. macOS doesn't let apps switch Focus any other way.
- A small background helper keeps a black screen behind the jury display. If the app ever crashes, the TV goes black instead of showing your desktop. It stays black until you open the jury display again or click the TV screen.

Labels, statuses and saved callouts are remembered per exhibit (by the file's contents, not its name) in `~/Library/Application Support/Exhibit Callout/Exhibits/`. The exhibit file itself is never changed.

## Saving
Marks stay in memory and the original file is never changed.
- **Save Marked Copy (⌘S)** saves a copy with your marks as normal PDF annotations. **Redaction boxes in this copy can be removed, and the text under them is still there.** If the exhibit has redaction boxes, the app warns you and offers a flattened copy instead.
- **Save Flattened Copy (⇧⌘S)** saves every page as a 200-dpi image with the marks and the exhibit stamp burned in. Text under redactions is permanently gone (and the copy is no longer text-searchable).

## Updates
The app updates itself from this repository's GitHub releases, and is built so an update can never interrupt a presentation:
- It checks quietly at most every 12 hours (first check a minute after launch), and never while the jury display is open or a window is full screen.
- A new version is downloaded and verified (SHA-256 checksum, bundle id, version and code signature) in the background. Nothing pops up.
- The presenter's status line then says "Update x.y.z installs when you quit". It installs after you quit, or right away from **Exhibit Callout ▸ Install Update…** (refused while presenting).
- The version it replaced is kept in `~/Library/Application Support/Exhibit Callout/Previous Version/`. To roll back, quit and drag that app back into Applications.

Because this repository is private, the app needs a GitHub token to see releases. Create a fine-grained token limited to this one repository with read-only **Contents** permission, then paste it into **Exhibit Callout ▸ Update Settings…** (stored in the Keychain). If the repository is made public, no token is needed. The same window turns automatic checks and install-on-quit on or off.

The app must live somewhere it can replace itself, such as /Applications.

### Developer ID signing (recommended)
Until the app is signed with an Apple Developer ID, the updater can check that a download is intact but not who built it. Once you sign it, the updater only accepts updates signed by the same team (or the team in `ECUpdateTeamID` in Info.plist).
- On your Mac: `SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=exhibit-callout ./build.sh` (create the notary profile once with `xcrun notarytool store-credentials exhibit-callout --apple-id you@example.com --team-id TEAMID`).
- For releases: add the repository secrets `MACOS_CERT_P12_BASE64`, `MACOS_CERT_PASSWORD`, `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_PASSWORD` (see `.github/workflows/release.yml`). Without them, releases stay ad-hoc signed.

### Publishing a release
    git tag v1.1.0 && git push origin v1.1.0
The Release workflow builds a universal app stamped with that version, runs the headless self-test on the synthetic sample, and publishes `ExhibitCallout-1.1.0.zip` plus its `.sha256`.

## Rebuild
    ./build.sh      # outputs build/Exhibit Callout.app (VERSION=1.2.0 and UNIVERSAL=1 are optional)
    .build/release/ExhibitCallout --selftest some.pdf outdir   # headless rendering check

## Tests
    scripts/run-uitest.sh   # builds, makes a synthetic sample exhibit, drives a live window, prints PASS/FAIL counts
Test only with the synthetic sample (scripts/make-sample-pdf.swift). Never commit real case PDFs; `*.pdf` is gitignored.
