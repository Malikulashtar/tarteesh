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

Choose **Batch processing** on the home screen. Add PNG files or a folder, press **Process All**, look through the results, then export one SVG per file into a folder or a single ZIP. Names stay the same (`Calligraphy_01.png` becomes `Calligraphy_01.svg`) and nothing already in the folder is replaced. Click a file and switch the settings to **Selected** to give it settings of its own. **Clear Batch** empties the list so you can start on the next one. It asks first if anything has not been exported.

## Nodes on extrema

**Nodes on extrema** (in Anchors and handles, and in the batch settings) redraws each letter the way it would be drawn by hand in a drawing program. It is on by default and works with every preset.

- Anchors go on the leftmost, rightmost, highest and lowest point of every curve, tips and counters included, with exactly level or upright handles, and on the corners where strokes join. One curve runs from each to the next. A tip that is cut at an angle has one more anchor on a side, where the rounding begins.
- Every stroke is drawn in one sweep. Wobbles, flat spots and elbows that a hand leaves are ironed out, and bumps, nicks and ragged spots are smoothed over. Teeth, notches and joins are kept. **Stroke straightness** sets how far this goes.
- Stroke ends and dot corners are completed and rounded a little, the way a cut nib leaves them. Where strokes join, the inner corner stays sharp. **Corner rounding** sets how much: 25 is the usual light rounding, 0 leaves tips pointed.
- A long S-shaped stroke sometimes needs one more anchor to keep its shape. **Show in-between nodes** marks these in orange, **Show extrema nodes** marks the others in green. **Precision** uses the fewest, **Subtle** stays closest to the scan.
- **All contours** or **Selected paths** chooses where it applies. In a batch it applies to whole files.
- Switched off, the scan is followed more closely, bumps included.

To keep a spot exactly as written, paint over it with the Protect brush (P).

## Editing anchors

Press **A** for the curve tool. Double-click a line to add an anchor there, or double-click an anchor to switch it between smooth and corner. Delete removes it.

## How it works

1. **Ink field** separates ink from paper, evens out lighting, and keeps the scan's grey levels.
2. **Contours** follows the ink edge between pixels, and sorts outer edges, counters, dots and specks.
3. **Edge analysis** measures stroke width, gaps, roughness and turning along every edge. A corner counts only if it holds up at several scales.
4. **Structure** settles what the letter is made of: true corners, flaws to draw over, the smoothest line each stroke could have had within a narrow band around the ink, and the extrema of that line.
5. **Curves** are fitted all together, one between each pair of anchors, so the whole edge decides and no single bump does. A stretch that one curve cannot follow gets a corner if the pen turned there, or an in-between anchor as a last resort. Every anchor that is not needed is taken out again, and the tips are rounded last.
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
