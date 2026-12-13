<p align="right"><a href="README.zh-CN.md">简体中文</a></p>

<h1 align="center">Swoop</h1>

<p align="center"><strong>A free, open-source alternative to Yoink for macOS.</strong><br>
Swoop is a shelf that slides in from the edge of the screen while you drag files, so moving something between full-screen apps, Spaces, and windows is drop, switch, drag out — instead of holding the mouse button and hunting for the target.</p>

<p align="center">
  <img src="docs/media/swoop-loop-en.gif" width="880" alt="Dragging a file to the screen edge: the Swoop shelf slides in and holds it, then the file is dragged out into another app">
</p>

## Install

**1. Download the DMG** from the [latest release](https://github.com/buildbyryan/swoop/releases/latest), open it, and drag Swoop to Applications. Then read [First launch](#first-launch) below — macOS asks you to confirm once the first time.

**2. Build from source** — see [Building](#building).

Requires macOS 14 Sonoma or later. Universal binary (Apple Silicon and Intel).

The interface is in English only.

## First launch

The first time you open Swoop, macOS says the app could not be verified and does not open it.

- **Why the warning.** Swoop is not in Apple's paid Developer Program, so the app is not notarized, and macOS stops it once on first launch.
- **The code is all here.** You can read it, or build the app yourself from source (see [Building](#building)).
- **No network.** Swoop's sandbox has no network entitlement, so macOS does not let it connect anywhere. To check: `codesign -d --entitlements - /Applications/Swoop.app`.
- **Check your download.** Each release page lists the SHA-256 of its DMG. Compare it with the output of `shasum -a 256 ~/Downloads/Swoop-1.0.0.dmg`.

To open it anyway:

1. Open Swoop from Applications. When macOS says it could not verify the app, click **Done**.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to the message about Swoop, click **Open Anyway** (on some macOS versions you click **Open** there first). The button only shows up for about an hour after you tried to open the app; if it is gone, open Swoop again and come back.
4. When asked, enter your login password and click **OK**. If macOS shows the warning once more, click **Open**.

You only need to do this once. Swoop lives in the menu bar, not the Dock: after it opens, look for its icon in the menu bar. The first time, the shelf also slides out with a welcome card.

Alternatively, run this once in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Swoop.app
```

What it does: when you download a file, macOS attaches a "quarantine" flag to it so Gatekeeper knows to check it before the first launch. The command removes that flag from Swoop and the files inside it. It does not change any system setting and only affects this one app. If you would rather not trust a binary you downloaded, build it yourself from source — the release DMG is built from this same tree with `scripts/release.sh`, ad-hoc signed, with no extra steps.

## What it does

- **Slides in by itself.** Start dragging a file and move toward the right edge of the screen; the shelf comes out to meet you. (Prefer the bottom edge? Settings → Shelf position.) Three sensitivity levels decide how far you have to travel. Turn it off and use **⌥⌘S** if you prefer to summon it yourself.
- **Leaves your keyboard alone.** The app you were typing in keeps focus when the shelf slides out. If you pause over the shelf before dropping, Swoop becomes the active app for a moment and hands focus back the moment you drop. Want Space to preview right away when you summon the shelf with ⌥⌘S? Turn on **Take the keyboard when I summon the shelf** in Settings.
- **Takes what you can drag.** Files and folders, multiple at once, images and text selections, URLs, and file promises — images from Safari or Chrome, photos from Photos, attachments from Mail. The shelf slides out by itself for files; for text and URLs, drop on the menu bar icon or press ⌥⌘S first.
- **Drop, then drag out.** A card leaves the shelf when you drag it into its destination. Click a card first to drag just that one, or ⌘-click (or ⇧-click) several and drag the batch. "Recall Last Removed" brings back what you last removed if you changed your mind.
- **Take the whole shelf.** With several cards on the shelf, drag one without selecting it first and the whole shelf comes along.
- **Lock what you want to keep.** Lock a card and it stays put after drag-out; lock all with one click in the footer.
- **Space to preview.** Click a card, press Space for Quick Look, arrow keys move between cards.
- **Remembers across restarts.** The shelf is restored on launch. Existing files are kept as references, not copies — dragging one to Swoop never duplicates it. Anything that isn't a file yet — images and links from a browser, photos, Mail attachments, text — is saved as a file in Swoop's own folder.
- **The menu bar icon is a drop target too.** Drop on it from anywhere, no edge needed.
- **Finder integration.** Select files in Finder → Services → "Add selected files to Swoop".
- **Looks like it belongs.** Liquid Glass on macOS 26 (the system's frosted material on 14 and 15), follows light and dark mode, scales its size with the screen. Cards show a file-type badge on the thumbnail, land with a short spring, and the list feathers out at the ends when it is longer than the shelf — scroll to reach the rest.
- **Tells you when it caught the drop.** An optional trackpad tap when a drag reaches the shelf (on by default, off in Settings).
- **Stays out of your way.** Sandboxed. Needs no Accessibility or Input Monitoring permission, no account, no onboarding wizard. **Swoop never touches the network** — the sandbox does not even have the network entitlement.

## Swoop vs. Yoink

Facts only, as of December 2026. Yoink is the app that defined this category and is excellent; Swoop exists because I wanted a free and open one.

| | Swoop | [Yoink](https://eternalstorms.at/yoink/mac/) |
|---|---|---|
| Price | Free | $8.99 one-time |
| Source | GPL-3.0, on GitHub | Closed |
| Minimum macOS | 14 Sonoma | 12 Monterey |
| Where to get it | GitHub Releases | Mac App Store, direct, Setapp |
| Shelf appears | Automatically as you drag toward the edge, three distance-based sensitivity levels, or ⌥⌘S | When a drag starts, when approaching an edge, or at the cursor; shortcut |
| Files, folders, text, images, URLs | Yes | Yes |
| File promises (browser images, Photos, Mail) | Yes | Yes |
| Auto-remove after drag-out | Yes, per-card lock to keep | Yes, per-item lock to keep |
| Quick Look | Yes | Yes |
| Displays | Primary display only (by design, see below) | Multiple |
| iPad / iPhone version | No | Yes |
| Clipboard history, Handoff, Share extension | No | Yes |
| Signed and notarized by Apple | No | Yes |

## Design decisions you might wonder about

- **The shelf lives on the primary display only.** With two displays and a shelf that could appear on either, it is easy to lose track of where to let go. Swoop uses one edge of the primary display — the right edge by default, or the bottom edge if you switch it in Settings — and does nothing on the others. This is deliberate, not a bug.
- **It grows with the screen, never shrinks.** All sizes are tuned on a laptop display and scale up on larger screens. Shrinking a drop target below its tuned size loses real drops — the target is invisible while you are dragging — so there is no downscaling.
- **No AI features, no cloud, no sync.** A shelf should be instant and predictable.

## Building

Requirements: Xcode 26 or later (the shelf uses `NSGlassEffectView`, which needs the macOS 26 SDK), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
git clone https://github.com/buildbyryan/swoop.git
cd swoop/Swoop
xcodegen generate
xcodebuild -project Swoop.xcodeproj -scheme Swoop -configuration Release -derivedDataPath .build build
open .build/Build/Products/Release/
```

The Debug configuration builds a separate app called "Swoop Dev" with its own bundle identifier and container, so you can hack on it while keeping the release build running.

### Tests

From the repository root:

```bash
Swoop/e2e/headless/run-headless.sh
```

Runs the headless probes (store, persistence, panel state machine, lock semantics, drop priority) in a throwaway temporary folder and ends with `== ALL PROBES PASS ==`. The scripts under `Swoop/e2e/` that render screenshots for visual review expect sample files in `Swoop/e2e/payload/`, which includes synthetic examples. Some scripts skip a section whose fixtures are missing and others stop with a FAIL, so check that the images you get actually contain what you expected.

## Contributing

Issues and pull requests are welcome. Two things worth knowing before you change the shelf's geometry: the panel is both the thing you look at and the thing you drop on, and the two conflict — a change that looks fine in screenshots can silently lose drops near the edges. Rationale for the current numbers is in the code comments next to them; please keep those comments alive when you change a number.

## About

I built Swoop because I work with lots of windows open on my Mac and needed a place to park files while moving them around. The code was written with AI tools.

Built by Ryan (https://x.com/Ryan_AINote).

## License

Copyright (C) 2026 buildbyryan

Swoop is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, version 3 only (GPL-3.0-only). It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See [LICENSE](LICENSE) for the full text. Third-party notices are in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
