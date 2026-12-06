# Gale Player

Native macOS video player for Apple Silicon (macOS 14+), powered by libmpv and FFmpeg 9.

Broad format support, keyframe markers, playlist management, and playback resume — full-featured with a clean, responsive experience.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue) ![arm64](https://img.shields.io/badge/arch-arm64-green) ![license](https://img.shields.io/badge/license-GPL--2.0--or--later-orange)

**English** | [简体中文](README.zh-CN.md)

## Download & Install

Download the latest DMG from [Releases](https://github.com/FrityKvin/GalePlayer/releases/latest):

1. Open the DMG and drag **Gale Player** into the `Applications` folder
2. **First launch**: Right-click the app → **Open** → click **Open** again in the dialog
   (standard one-time step for unnotarized builds; or run
   `xattr -dr com.apple.quarantine "/Applications/Gale Player.app"` in Terminal)
3. Requires Apple Silicon (M-series) and macOS 14 or later

## Features

### Playback

- **Broad format support**: RMVB / HEVC (H.265) / AV1 / VP9 / H.264 / MKV / FLV / WMV… (smooth 4K playback via VideoToolbox hardware decoding)
- Double-click video to toggle fullscreen; single-click to play/pause
- Scroll & mouse controls: vertical scroll for volume, horizontal scroll (or ⇧+vertical scroll) to seek, middle-button drag for volume
- Playback speed 0.5x–2.0x; screenshots saved automatically to `Pictures/Gale`; media key support (`F7`/`F8`/`F9`)
- Video transforms: 90° clockwise/counterclockwise rotation and horizontal mirror (applied live and stackable)
- **Instant, responsive volume control**: async non-blocking updates — dragging the wide volume slider, scrolling, or middle-dragging takes effect immediately without lag
- **Balanced bottom control bar**: wider volume slider (with percentage readout), one-click star button on the bottom-left for the current video, and a centered 5-button playback cluster

### Keyframes

Mark keyframes in any video and jump back anytime:

- `⌘A` Add · `⌘D` Delete · `⌘P` Previous · `⌘N` Next
- Keyframe markers displayed directly on the seek bar
- Keyframes travel with each video file: bundled on playlist export and restored on import
- **Multi-window sync & data protection**: edits to keyframes and favorites across multiple windows merge safely and sync automatically when returning to a window; importing a playlist merges existing stars and keyframes without overwriting them

### Playlist

- Drag and drop individual files or **entire folders** (recursively scanned into collapsible folder groups)
- **Flexible per-folder sorting**: sort items inside folders from the list header by natural name order (`A→Z` / `Z→A`), creation date, modification date, or drop order, while keeping manual drag-and-drop ordering for top-level folders
- Automatically highlights the currently playing item and expands its parent folder
- Star favorites (via the bottom control bar button, row star button, or context menu)
- Export / import playlists (preserving folder hierarchy, stars, and keyframes)
- In fullscreen, moving the cursor near the right screen edge reveals a tab to pop out the playlist overlay, auto-hiding when the cursor leaves
- Missing-file handling: files removed or moved on disk appear **dimmed with a red exclamation mark**, are skipped automatically with a toast (`File does not exist, skipped`) when reached during playback, and can be removed without stalling
- **One-click missing-item cleanup**: **Edit → Clean Up Missing Items** removes all missing entries at once and prunes folders that become empty
- Resync folders in place: **drag the same folder back into the playlist** to insert newly added files in sort order and remove deleted ones while keeping existing stars and selection
- **Optimized for 1,000+ item playlists**: smooth scrolling, expanding/collapsing, removal, and import/export at scale
- Spacious control-bar layout: comfortable gap between the seek bar and playback buttons prevents accidental clicks while scrubbing

### Session Memory

- **Playback resume**: automatically seeks back to your last position on reopen (skips the first 10s, clears upon finishing, and expires after 30 days)
- Remembers window position, volume, playback speed, and folder expansion states

### Updates

- Checks for updates automatically on launch (at most once per day, fails silently; can be disabled in Settings), or manually via **Check for Updates…** in the app menu
- Prompts with release notes and a one-click download button when a new version is available

## Default Shortcuts

| Action | Shortcut |
|---|---|
| Play / Pause | Space |
| Stop | ⌘S |
| Seek backward / forward N sec | ← / → |
| Seek backward / forward 60 sec | ⇧← / ⇧→ |
| Previous / Next video | ⌘↑ / ⌘↓ |
| Add / Delete keyframe | ⌘A / ⌘D |
| Previous / Next keyframe | ⌘P / ⌘N |
| Volume up / down | ↑ / ↓ |
| Mute | ⌘M |
| Screenshot | ⇧F5 |
| Fullscreen | ↩ |
| Always on top | ⌘T |
| Rotate clockwise / counterclockwise | ⌥⌘E / ⌘E |
| Mirror video | ⌘R |
| Open file / folder | ⌘O / ⌘F |
| Export / Import playlist | ⇧⌘E / ⇧⌘I |

All shortcuts can be rebound in **Settings → Shortcuts** (click a field and press a new key combination; press `Esc` to cancel).

## Build from Source

Requires macOS 14+, Xcode (with Command Line Tools), and Homebrew `mpv`:

```bash
brew install mpv
export PKG_CONFIG_PATH="/opt/homebrew/lib/pkgconfig:$PKG_CONFIG_PATH"

# Local development build (links Homebrew libmpv)
./Scripts/make_app.sh release

# Distributable build (bundles all dependencies into .app and outputs dist/*.dmg)
./Scripts/make_dist.sh release

# Unit tests
swift test
```

## Built-in Diagnostics

The app includes a suite of CLI self-tests for regression verification:

```bash
BIN="build/Gale Player.app/Contents/MacOS/GalePlayer"
"$BIN" --diagnose <media>       # e.g., decode pipeline check
```

| Flag | What it verifies |
|---|---|
| `--diagnose <media>` | Decoder, resolution, hardware acceleration, dropped frames, window count |
| `--window-report <media>` | Window count, fullscreen transitions, multi-size layout |
| `--hotkeys` | Active shortcut table (including custom bindings) |
| `--menu-test` | Menu items and `⌘Q` routing |
| `--input-test <media>` | Live shortcut dispatch (play state / seek changes) |
| `--mouse-test <media>` | Single-click pause, double-click fullscreen, control bar, right-edge tab |
| `--lifecycle-test <media>` | Repeated view teardown/rebuild without crashes |
| `--ui-rebuild-test <media>` | 4 rounds of windowed ↔ fullscreen layout rebuild |
| `--resume-test <media> [sec]` | Playback position record → persist → restore |
| `--highlight-test <media…>` | Active playlist item highlighting |
| `--folder-highlight-test <dir>` | Highlighting inside folders + "Next" tracking |
| `--playlist-export-test <dir> <media>` | Export → clear → import round-trip |
| `--missing-file-test <missing> <valid>` | Missing file: dimmed badge + skip + advance without stalling |
| `--folder-resync-test` | Re-dropping a folder: insert new / remove deleted / keep stars |
| `--scroll-conflict-test <media>` | Playlist scrolling does not trigger volume changes |
| `--update-check` | GitHub update check pipeline |
| `--list-folder <dir>` | Folder scan output |

## Project Structure

```
Sources/
  CMPV/               libmpv C interface (SPM systemLibrary via pkg-config)
  GaleCore/           Pure logic layer (Foundation-only, unit-tested)
    Playlist / ChapterBook / PlaybackQueue / HotKeyStore / UpdateCheck …
  GalePlayer/         GUI layer (SwiftUI + AppKit)
    MPVClient / MPVGLView / PlayerCore / ContentView / ControlBar / SidebarPanel …
Scripts/
  make_app.sh         Local build (links Homebrew libmpv)
  make_dist.sh        Distribution build (bundled deps + DMG)
  bundle_deps.py      Dependency closure bundling & @rpath rewriting
  make_licenses.py    Third-party license collection
  verify_dist.py      Self-containment check (release gate)
```

## License

Released under GPL-2.0-or-later. Distributable packages embed third-party libraries including mpv and FFmpeg; full license texts are included inside the app bundle under `Contents/Resources/licenses/` (`THIRD-PARTY-NOTICES.md` lists each component's version, license, and source URL).
