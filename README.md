<p align="center">
  <img src=".github/icon.png" width="96" height="96" alt="Syncope icon">
</p>

<h1 align="center">Syncope</h1>

<p align="center">
  Apple Music controls in the macOS menu bar.
</p>

<p align="center">
  <img src=".github/screenshot.png" width="760" alt="Syncope in the macOS menu bar">
</p>

## What it does

- Shows the current track in the menu bar with a smooth scrolling marquee for long titles (pauses when paused or when the display sleeps)
- Inline favorite, previous, play/pause, and next controls
- Left-click the track title to open or focus Apple Music
- Right-click (or Control-click) for track info, Copy Track Info, Dislike & Skip, Shuffle, Repeat, Music volume slider, display presets (title format, bar width, visible buttons), and Launch at Login
- Collapses down to a single menu bar icon when nothing is playing

Native AppKit, App Sandbox compliant, no third-party dependencies, no background polling.

## Requirements

- macOS 14.0 or later
- Apple Silicon Mac
- Apple Music

On first use, macOS will ask for Automation permission so Syncope can read playback state and control Apple Music.

## Building

Open `Syncope.xcodeproj` in Xcode, pick your signing team under **Signing & Capabilities**, and build the `Syncope` scheme.

## Privacy

Syncope collects no data and makes no network requests. See [PRIVACY.md](PRIVACY.md).
