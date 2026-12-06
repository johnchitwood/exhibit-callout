# Exhibit Callout

A small Mac app for presenting PDF exhibits at trial. Draw a box over part of a page and that area zooms forward. The page shrinks and dims behind it. Click anywhere or press Esc and it flies back into place.

## Controls
| Action | How |
|---|---|
| Open exhibits | ⌘O, drag PDFs onto the window, or Finder ▸ Open With. Each exhibit gets its own tab. Password-protected PDFs ask for the password. |
| Callout | **C**, then drag a box. Drag again (on the dimmed page or inside a callout) for a **second callout**, shown side by side or stacked. A third replaces the second. |
| Highlight | **H**, then drag a box, on the page or right on a callout |
| Draw | **D**, then draw freehand in red, on the page or on a callout |
| Redact | **R**, then drag a black box over text |
| Pan/scroll/zoom | **P** (⌘= / ⌘- / ⌘0 to zoom in, zoom out, or fit) |
| Close callouts | Click without dragging, or press Esc |
| Change page | ← → ↑ ↓, Space, Page Up/Down, Home/End |
| Undo last mark / clear all | ⌘Z / ⇧⌘K |
| Page thumbnails | ⌃⌘S |
| Full screen (presenter screen) | ⌃⌘F |

## Jury display
**⇧⌘J** (or the TV button) opens the jury display on your second screen (TV or projector). It fills that screen and shows only the exhibit, callouts and marks: no toolbar, tools or thumbnails. It follows whichever exhibit tab you have in front. **B** blanks and unblanks the jury screen. The toolbar shows the jury status (LIVE or BLANK).
With only one screen connected, it opens as a preview window you can move around, useful for practicing.
Zooming in Pan mode is not mirrored: the jury always sees the full page plus your callouts.

## Saving
Marks stay in memory and the original file is never changed.
- **Save Marked Copy (⌘S)** saves a copy with your marks as normal PDF annotations. **Redaction boxes in this copy can be removed, and the text under them is still there.**
- **Save Flattened Copy (⇧⌘S)** saves every page as a 200-dpi image with the marks burned in. Text under redactions is permanently gone (and the copy is no longer text-searchable).

## Rebuild
    ./build.sh      # outputs build/Exhibit Callout.app
    .build/release/ExhibitCallout --selftest some.pdf outdir   # headless rendering check

## Tests
    scripts/run-uitest.sh   # builds, makes a synthetic sample exhibit, drives a live window, prints PASS/FAIL counts
Test only with the synthetic sample (scripts/make-sample-pdf.swift). Never commit real case PDFs; `*.pdf` is gitignored.
