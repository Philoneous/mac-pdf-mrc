# Changelog

The release notes on GitHub and in the update window come from this file. Add one line per user-visible change
under "Unreleased", in English (CI rejects German text). The release workflow publishes these lines and moves them
under the new version number. Earlier versions: see the
[GitHub releases](https://github.com/Philoneous/mac-pdf-mrc/releases).

## Unreleased

## 1.5.0 – 2026-12-12

- Progress window: while jobs from the context menu are running, a small window at the top right of the screen lists every document, waiting, in progress with a progress bar, or finished with its result. Finished documents disappear after 10 seconds (adjustable under Settings), errors stay until you remove them, and the time stops while the pointer is over the window. The window replaces the notifications; switch it off under Settings to get notifications again.
- On macOS 26, Settings has a button that opens the Menu Bar settings, where the menu bar icon of PDF MRC can be allowed.

## 1.4.2 – 2026-12-01

- Smaller updates: coming from one of the three previous versions, the app downloads only the changes (usually well under 1 MB instead of about 110 MB). Otherwise, or if that fails, it downloads the complete update as before.

## 1.4.1 – 2026-12-01

- New or renamed context menu entries now appear in the Finder's Quick Actions right away. macOS listed them as switched off; the app now switches each new Quick Action on (one you switched off in System Settings stays off).
- Spaces at the start or end of an entry's name no longer end up in the menu title.
- Automatic updates now arrive: the app no longer quits while an update is downloading (at most ten minutes). Before, the download was lost when the app quit after a context menu job or when its window was closed.
- When an update is ready, the app offers to restart and install it now; after a context menu job it shows a notification. Otherwise the update is installed when the app quits, as before.

## 1.4.0 – 2026-11-30

- Context menu: create your own entries, each with its own name, action (compress, or compress and send to Paperless) and settings, and copy settings from "Convert manually" or another entry. The previous fixed entries become editable entries with their settings.
- Progress bar with the finished pages when converting manually and for each job in the menu bar.

## 1.3.1 – 2026-11-30

- PDFs with XMP metadata, written by many office copiers and scanners, are compressed again instead of failing with "While trying to update XMP metadata" (broken since 1.2.0).

## 1.3.0 – 2026-11-30

- New option "Render every page as a scan (force)": also compresses digital pages and scans the detection does not recognize, such as copier PDFs split into layers or images cut into strips.

## 1.2.0 – 2026-11-01

- Conversions that show no progress for 30 minutes are stopped; the file stays unchanged and further jobs continue.
- Pale photos and faded receipts are no longer removed as blank pages (new setting: ink contrast for blank pages).
- Oversized pages can be fitted to A4, US Letter or US Legal.
- Every setting's tooltip now shows its range, what both ends mean and the default; out-of-range values are corrected.
- Encrypted PDFs are left unchanged.
- "Replace original": if anything fails, the original is restored from the Trash.
- Quick actions work when the app is installed in a folder with special characters in its path.
- Jobs started while the app is quitting are no longer lost.
- A damaged history file no longer clears the whole history.
- Smaller download (107 MB instead of 131 MB); the result check now uses macOS's own PDF engine instead of Poppler.
- Complete license notices for all bundled components; source code of the copyleft components is published in the release "third-party-sources".
