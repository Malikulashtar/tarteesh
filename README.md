# Tarteesh (ترتيش)

Refines handwritten Arabic calligraphy into clean, editable vector paths. It works on the shapes you wrote. It never reads the text and never uses a font. Everything runs on your Mac.

## Try it in a browser

Double-click **Tarteesh in browser.html**. It runs the same engine inside the page, needs no internet, and your files stay on your Mac. It has everything except saving Tarteesh projects.

## Get a DMG

Double-click **Make DMG.command**. Your Mac builds the app, saves `Tarteesh.dmg` in this folder and shows it in Finder. Open it and drag Tarteesh to Applications. It runs on Apple silicon and Intel Macs, and holds a note on opening it for anyone you give it to.

## Install the Mac app directly

Double-click **Install Tarteesh.command**, or run this in Terminal from this folder:

    bash "Install Tarteesh.command"

It builds the app with Apple's Command Line Tools, puts it in the Applications folder inside your home folder, makes `Tarteesh.dmg` in this folder, and opens the app. If the build stops, the reason is in `build-log.txt`.

Needs macOS 14 or later.

## Batch processing

Choose **Batch processing** on the home screen. Add PNG files or a folder, press **Process All**, look through the results, then export one SVG per file into a folder or a single ZIP. Names stay the same (`Calligraphy_01.png` becomes `Calligraphy_01.svg`) and nothing already in the folder is replaced. Click a file and switch the settings to **Selected** to give it settings of its own.

## Extremum nodes

**Add extremum nodes** (in Anchors and handles, and in the batch settings) puts an anchor at the leftmost, rightmost, highest and lowest point of every curve, counters included, with exactly level or upright handles. It is on by default and works with every preset.

- **All contours** or **Selected paths** chooses where it applies. In a batch it applies to whole files.
- **Show extrema nodes** marks anchors at an extremum in green. **Highlight new nodes** marks the ones that were added in orange.
- Corners, cusps and stroke ends never count as extrema and are not moved.
- A curve must turn back by at least 0.3 px on both sides to count, so tiny ripples in a straight stem do not collect nodes.

## How it works

1. **Ink field** separates ink from paper, evens out lighting, and keeps the scan's grey levels.
2. **Contours** follows the ink edge between pixels, and sorts outer edges, counters, dots and specks.
3. **Edge analysis** measures stroke width, gaps, roughness and turning along every edge. A corner counts only if it holds up at several scales.
4. **Refinement** finds the fairest curve that stays within a fixed distance of the scanned edge. Corners are pinned. Hairlines and near-touching strokes get tighter limits.
5. **Curve fitting** fixes an anchor at every extremum, chooses the fewest other anchors that follow the refined edge, then balances the handles. Any extremum still without an anchor is found from the curve's derivative and divided in with De Casteljau, and spare anchors beside it are removed.
6. **Export** writes those curves to SVG, PDF or PNG.

## Folders

| Folder | Contents |
|---|---|
| `Sources/TarteeshCore` | The engine. Plain Swift, no outside libraries |
| `Sources/Tarteesh` | The Mac app |
| `Sources/TarteeshCLI` | Command-line version for testing and batch work |
| `Web` | Source of the browser version |
| `Tests` | Engine tests |
| `Packaging` | Icon and app information |

To rebuild the browser version after changing the engine, see the notes at the top of `Web/build.sh`. The Mac app needs none of that.
