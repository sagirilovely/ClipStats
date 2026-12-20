<div align="center">

<p align="right">
  <a href="README.md">简体中文文档</a> &nbsp;｜&nbsp; <b>English Document</b>
</p>

<img src="logo.svg" width="104" alt="ClipStats" />

# 🚀 ClipStats

**The Ultra-Lightweight, Native macOS Menu Bar System Monitor, Privacy-First Clipboard Manager, Local Music Player & Offline Mini Translator**<br />
*Apple Liquid Glass Design · Zero Accessibility Permissions · No-Xcode Build · Apple Silicon Native*

[![macOS](https://img.shields.io/badge/macOS-13.0%2B-black?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Architecture](https://img.shields.io/badge/Arch-Apple%20Silicon%20(M1%2FM2%2FM3%2FM4)%20%7C%20Intel-007AFF?style=flat-square)](https://github.com/sagirilovely/ClipStats/releases)
[![Swift](https://img.shields.io/badge/Swift-Native%20(No%20Xcode)-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Design](https://img.shields.io/badge/UI-Apple%20Liquid%20Glass-5856D6?style=flat-square)](https://developer.apple.com/design/)
[![License](https://img.shields.io/badge/License-MIT-34C759?style=flat-square)](LICENSE)

<br />

<img src="docs/screenshots/statusbar.png" alt="ClipStats Status Bar Default State" width="270" />
<br />
<sub>✨ Apple Liquid Glass Translucency & Gestalt Compact Layout in Status Bar</sub>

<br />

[✨ Highlights](#features) &nbsp;•&nbsp; 
[📊 Comparison Table](#comparison) &nbsp;•&nbsp; 
[🖼 Visual Showcase](#showcase) &nbsp;•&nbsp; 
[📦 Download & Install](#download) &nbsp;•&nbsp; 
[🛠 Architecture](#architecture) &nbsp;•&nbsp; 
[❓ FAQ](#faq)

</div>

---

## <a id="why"></a>💡 Why ClipStats?

Mac power users and developers often struggle with two notorious menu bar issues:
1. **Menu Bar Crowding & Notch Clutter**: Running separate system monitors (like Stats or iStat Menus) and clipboard history tools (like Maccy or Paste) quickly eats up horizontal screen space. On modern MacBooks with camera notches, icons are frequently hidden or pushed offscreen.
2. **Resource Overhead & Privacy Risks**: Many popular utility apps consume 100MB–300MB of RAM and insist on requesting intrusive **macOS Accessibility (AX)** permissions, introducing keystroke logging risks.

**ClipStats was created to deliver the ultimate native 4-in-1 desktop companion:**
- **Compact 4-in-1 Integration**: Merges comprehensive real-time system monitoring, a robust clipboard history manager, a folder-based local music player, and an on-device EN ↔ ZH mini translator into a unified menu bar item compressed down to just **269pt**.
- **Apple Liquid Glass Aesthetic**: On macOS 26+ the clipboard / process / translation popovers call the real system `.glassEffect` (lensing, rim highlights, focus response) and the settings window uses a system glass backdrop with a light scrim; the menu bar capsule is fully self-drawn (the menu bar is already a glass layer, so nesting system glass there only samples itself) using the platform geometry — 20pt capsule, half-height radius and an inner hairline rim. Older systems fall back to an `NSVisualEffectView` composition, and "Reduce Transparency" always degrades to an opaque surface.
- **Interactive Segments & Running Apps Inspector**: Hovering over any metric lights up an isolated subtle glow; clicking on CPU, GPU, Memory, or Network pops up an instant top-process inspector with one-click termination.
- **Built-in Offline EN ↔ ZH Translator**: A tiny `A文` button in both panel footers opens a 344pt popover where typing on one side instantly fills the other — no browser tab, no translation app, and inference never leaves your Mac.
- **Zero Accessibility Permissions Required**: Leverages low-level Carbon Global HotKey APIs (`⌥⌘V`) and system pasteboard changeCount tracking. Zero invasive permissions needed.
- **Privacy-First Local Storage**: Powered by embedded SQLite3 with Write-Ahead Logging (WAL) and SHA-256 deduplication. Nothing you copy ever leaves the machine, and there is no telemetry.
- **Xcode-Free Ultra-Fast Build**: Crafted in pure native Swift with no bulky SPM/CocoaPods dependencies. Compiles in seconds using standard macOS Command Line Tools. Typical resident memory is **< 25MB** with **< 0.5% CPU overhead**.

---

## <a id="comparison"></a>📊 Feature Comparison Matrix

| Feature / Metric | **ClipStats (This Project)** | **Stats** | **Maccy** | **iStat Menus** | **Paste** |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Product Purpose** | **4-in-1 (Monitor + Clipboard + Music + Translator)** | System Monitor Only | Clipboard Only | System Monitor Only | Clipboard Only |
| **Design Language** | **Apple Liquid Glass** | Minimal Flat | Native Menu Items | Classic Skeuomorphic | Floating Card Drawer |
| **Notch-Friendly Compactness** | **Ultra-Compact (0–20pt Spacing & Padding)** | Moderate Width | N/A | Wide Footprint | N/A |
| **Accessibility Permission (AX)** | **❌ Zero Permissions Needed** | ❌ None | ⚠️ Required | ⚠️ Required | ⚠️ Required |
| **Resident Memory (RAM)** | **~18–25 MB** | ~60–120 MB | ~30–50 MB | ~100–250 MB | ~80–180 MB |
| **Apple Silicon SMC Thermals** | **✅ Dynamic Runtime Key Probing** | ✅ Supported | — | ✅ Supported | — |
| **Process Inspector & Killing** | **✅ Live CPU/GPU/RAM/Net ranking + release** | ✅ Supported | — | ✅ Supported | — |
| **Vertical Dual-Row Net Speed** | **✅ Supported (50% Space Saved)** | ✅ Supported | — | ✅ Supported | — |
| **Local Music Playback (by folder)** | **✅ Native decoding + folder browsing + up-next queue + LRC lyrics** | — | — | — | — |
| **Built-in EN ↔ ZH Translator** | **✅ On-device system translation (macOS 15+)** | — | — | — | — |
| **Finder Archive Compress & Extract** | **✅ Encrypted / split-volume compress & extract (ZIP/7z/RAR)** | — | — | — | — |
| **High-Performance Image Viewer (40MB+)** | **✅ Two-stage tiled rendering + GIF/SVG/RAW + vector annotations** | — | — | — | — |
| **Region Screenshot & Floating Pin** | **✅ ScreenCaptureKit multi-display capture + magnifier + step badges + Pin** | — | — | — | — |
| **Xcode-Free CLI Build** | **✅ Instant (Makefile + swiftc)** | ⚠️ Requires Xcode | ⚠️ Requires Xcode | ❌ Proprietary | ❌ Proprietary |
| **Open Source & Free** | **✅ MIT source (bundled 7-Zip is LGPL), zero telemetry** | ✅ MIT License | ✅ MIT License | ❌ Paid Subscription | ❌ Paid Subscription |

---

## <a id="features"></a>✨ Key Features

### 1. 🎛 Precision Menu Bar System Monitor
- **Six Real-Time Metric Telemetry Modules**:
  - **CPU Utilization**: Multi-core user/system tick differentials computed directly via Mach kernel hooks.
  - **GPU Utilization**: Real-time `Device Utilization %` sampled through IORegistry `IOAccelerator`.
  - **Physical Memory Pressure**: Matches Apple Activity Monitor standards (Used, Wired, Compressed), subtracting file cache; includes swap space tracking.
  - **Hardware Core Temperatures**: Dynamic SMC probe scanner dynamically discovers temperature keys across Apple Silicon M1, M2, M3, and M4 generations without hardcoded failures.
  - **Network Throughput**: 64-bit byte counters prevent integer overflow; features **vertical stacked layout** (Upload on top, Download on bottom) to save 50% horizontal menu bar space.
  - **Clipboard Complication Capsule**: Apple Watch-inspired capsule complication badge indicating stored clipboard history count.
- **Gestalt Proximity Spacing**:
  - Tight 2.5pt anchor between metric labels and numeric values.
  - Layout behaves like CSS **`flex + gap`**: every module takes exactly its text width and the gap between modules equals the slider value (**5–20pt**, 5pt minimum so neighbours never touch) — no more leftover slot padding on any module's right side.
  - Side padding 0–20pt. Negative *padding* is deliberately disallowed — it narrows the status-item window below its content and clips the bar; with a capsule background a 3pt corner margin is always kept.
- **Anti-Jitter**: each module reserves a hidden slot sized for its widest value and right-aligns the number inside it, so the bar's total width never budges while speeds jump between `0B` and `1.02M` or CPU moves `9%` → `26%`. The slot's spare space hides between the label and the value instead of becoming blank space on the module's right.
- **Aesthetic Background Modes**: Choose between System Native, Custom Solid Tint (hex + opacity), or macOS **Liquid Glass** vibrancy.

### 2. ⚡ Interactive Segments & Multi-Mode Process Inspector
- **Independent Segment Hover & Active State**: Moving your cursor across metrics triggers an isolated soft liquid glow on that specific metric segment.
- **Categorized Running Apps Panel**:
  - Clicking CPU, GPU, Memory, or Network opens the dedicated Running Apps inspector.
  - Lists **every regular (Dock) application**, ranked by the active metric (CPU / GPU / Network / Memory); system daemons stay out of the list.
  - Displays high-resolution app icons, process names, uptime, and instantaneous load; Electron and browser helper processes are merged back into their owning app.
  - **CPU card** includes a per-core bar chart with a 100% / 50% / 0 axis; **GPU card** splits unified memory into "GPU VRAM used / other memory used / free" as a two-tone stacked bar, so it never reads as "VRAM is nearly empty".
  - Network mode attributes per-process up/down traffic (from the system `nettop`; proxied traffic is credited to the proxy process).
  - **Release (graceful quit)** button per app, with a confirmation-gated force quit as fallback, so nothing is SIGKILLed by accident.

### 3. 📋 Privacy-First Native Clipboard History
- **Multi-Type Native Capture**: Instantly records plain text, rich formatted text (RTF/HTML), raster images (PNG/JPEG/TIFF), and file path references.
- **Sub-Millisecond Search & Filter**: Real-time keyword filtering with dedicated tabs for `All`, `Text`, `Images`, and `Files`. Full keyboard navigation (`↑`/`↓` and `Enter`).
- **Hover Preview**: Rest for 0.35 s and a non-focusing overlay pops out beside the panel — full-size image, text excerpt, or a file list with the first lines of text files — so you never have to click (and overwrite the clipboard) just to see what an entry is.
- **One-Click Pinning & Smart Deduplication**: Pin frequently used snippets to stay at the top. Duplicate copies refresh existing item timestamps without bloating history.
- **Automatic Password Concealment**: Automatically ignores transient pasteboard items carrying `org.nspasteboard.ConcealedType` and markers from 1Password, Bitwarden, KeepassXC, and system Keychain.
- **Zero Accessibility Permissions**: Registered through macOS Carbon `RegisterEventHotKey` (default `⌥⌘V`), ensuring zero keylogging security exposure.

### 4. 🎨 Liquid Glass Preferences System
- **7 Focused Preference Tabs**: Status Bar Modules, Appearance, Update Intervals, Clipboard Capacity, Global Hotkeys, Finder Integration, and About.
- **Adaptive Appearance**: Instant switching between `Follow System`, `Light`, and `Night (Dark Glass)`.
- **Automatic Update Check**: Once at launch and every 24 hours the app compares its version with GitHub Releases; a newer build opens a small glass popover with the release notes, and "Download & Install" fetches the dmg and mounts it for a simple drag into Applications.
- **Pixel-Level Micro Tuning**: Fine-tune font sizes (9–16pt), icon dimensions, horizontal padding (**0–20pt**) and module spacing (**5–20pt**, the 5pt floor still keeps neighbouring segments from touching), plus numeric alignment (Left / Center / Right).

### 5. 🖱 Finder Context Menu
- **Right where you work**: right-click any folder or file in Finder and a `ClipStats` group appears with **Open in Terminal**, **Open with X**, **New Markdown File**, and **New File…**.
- **40+ editors auto-detected**: Cursor, Trae (incl. CN build), CodeBuddy (incl. CN build), Windsurf, Antigravity, Qoder, ZCode, WebStorm, CLion, IntelliJ IDEA, PyCharm, GoLand, PhpStorm, Rider, DataGrip, Xcode, Android Studio, VS Code / VSCodium, Zed, Sublime Text, Nova, Emacs, MacVim and more. Whatever is installed is listed — no more digging through the slow native "Open With" list.
- **New File panel**: pick the destination folder, choose from six types (Markdown / Text / JSON / Python / Shell / custom extension) and see the final filename live. JSON is seeded with `{}`; Python and Shell get a shebang plus the `755` bit; duplicate names auto-increment (`未命名 2.md`) instead of overwriting.
- **Sandbox-safe by design**: the Finder extension is sandboxed and can only read paths — every write is performed by the resident ClipStats app. Nothing pops a Finder window or steals focus; a small HUD in the top-right corner reports the result.
- **Guided first-run**: a new **Settings › Integration** tab detects the extension state, opens System Settings, and reloads Finder; macOS 15 dropped the graphical toggle, so the app ships a one-click `pluginkit` fallback.

### 6. 🔤 Pocket EN ↔ ZH Mini Translator
- **One click away, no context switch**: An `A文` button sits in the footer of both the clipboard panel and the process inspector; clicking it opens a 344pt popover without ever leaving the menu bar.
- **Bidirectional instant translation**: Two fields — **whichever side you type into, the other side fills itself** after a 0.35 s pause. Text containing CJK ideographs goes 中 → 英, everything else 英 → 中, and the header pill shows the active direction.
- **Made for naming variables**: `userName` → 用户名, 主要按钮 → `Main button`; results are plain selectable text, so ⌘C is enough.
- **On-device only**: Uses Apple's `Translation` framework (macOS 15+) via `TranslationSession` and SwiftUI `.translationTask`. Models run locally — **no API key, no third-party service, no network request**.
- **Fails loudly, never spins forever**: A missing language pack surfaces "去设置 / 重试" actions, and a 6-second watchdog turns a silent stall into an actionable timeout. The popover never takes Dock space or steals focus; `ESC` or `✕` closes it.

### 7. 🎵 Local Music Player
- **Multiple folders, classified by folder**: Add one or more music roots in the player panel; ClipStats scans them recursively and browses by **root → directory**. No artist / album / ID3 tag dependency — however you organise your folders is how you browse.
- **Native decoding, zero third-party libraries**: Uses `AVFoundation` + Core Audio for MP3 / M4A / AAC / ALAC / WAV / AIFF / CAF / FLAC. OGG, Opus, WMA, and APE are skipped with a visible count instead of pulling in FFmpeg.
- **Small but complete**: Play / pause / previous / next / seek / volume, auto-advance at track end, and visible errors for missing files or failed decoding. Closing the panel keeps playback running; quitting the app stops it.
- **Up-next queue**: The `+` on any track inserts it right after the current song, even across folders. The "待播放" (Up Next) tab shows the real playback order, supports per-item removal and one-click clear, and clicking a row resumes from that track.
- **Lyrics**: A dedicated "歌词" (Lyrics) tab reads the same-name `.lrc` next to the audio. Synced lyrics highlight the current line and auto-scroll, and any line can be clicked to seek; plain-text LRCs without timestamps are still fully readable. UTF-8 / GB18030 / UTF-16 are supported, with a clear "reload" path when no lyrics are found.
- **No scan at first paint**: Scanning is stat-only (5,000 tracks in ~0.2 s); durations load lazily as rows appear and are cached to JSON, so the next open is instant.
- **Optional menu bar entry**: A new `music.note` segment opens the player; "show only while playing" keeps it out of the menu bar when idle. While playing, the note gently bobs up and down; pausing or hiding the segment stops it immediately.
- **Fully local**: Reads only the folders you choose plus same-name `.lrc` files — no uploads, no network, no online lyric lookup. The only network request is still the update check.

### 8. 🗜 Finder Archive Compression & Extraction
- **Right-click and go**: Right-click any archive in Finder for **Browse & Extract…** and **Extract to…**; select one or more files/folders and click **Compress…** to configure and pack them.
- **Broad format coverage**: Extracts 30+ formats (ZIP/ZIPX, 7z, RAR/RAR5, TAR, GZ/BZ2/XZ/ZSTD, CAB, ISO, DMG, WIM, etc.) and compresses into **ZIP, 7z, or tar.gz** across 4 levels (Store / Fast / Normal / Maximum) using the bundled official 7-Zip 26.06 engine.
- **Encryption & split volumes both ways**: Supports AES-256 encryption (with optional 7z filename encryption `-mhe=on`) and split-volume creation (`10 MB`–`1 GB` or custom `MB`/`GB`), seamlessly compatible with multi-volume extraction. Passwords travel over stdin only — never in argv, disk, or logs.
- **Legacy filename fallback**: Automatically detects GBK-encoded names in older ZIP/RAR archives and falls back to system `bsdtar` (`hdrcharset=GB18030`).
- **Safe, tidy & backgroundable**: Runs inside a same-volume hidden temp directory before atomically moving outputs into place; the floating Liquid Glass progress window is draggable and can be closed to continue in the background. Skips `__MACOSX`/`.DS_Store`/`._*`, blocks path traversal/symlink escapes, and propagates `com.apple.quarantine`.
- **Always ask, never silent**: Destination and name-conflict policies (overwrite / auto-rename / skip / cancel) are always explicit.

### 9. 🖼 High-Performance Image Viewer
- **Built for 40MB+ ultra-high-res images**: Uses **two-stage decoding + `CATiledLayer` (512×512 tiles)** to bypass macOS Metal's `16,384 px` single-texture limit. Opens screen-sized previews in ~100ms and streams 8-bit Display P3 tiles on zoom without stalling or crashing like macOS Preview.
- **Broad format coverage, zero external deps**: Powered by ImageIO / CoreImage / WebKit — supports JPEG, PNG, HEIC, WebP, AVIF, 16-bit & multi-page TIFF, BMP, PSD, OpenEXR, **animated GIF / WebP / APNG** (streaming ring-buffer playback), **SVG** (sandboxed JS-disabled `WKWebView`), and **camera RAW** (instant embedded preview + one-click full `CIRAWFilter` decode).
- **Smooth zoom & folder browsing**: Supports **cursor-centered scroll-wheel zoom** (`⌘ + scroll` vertical pan, `⇧ + scroll` horizontal pan; switchable in **Settings › Integration** back to standard scroll-to-pan + `⌘ + scroll` zoom), native trackpad pinch-to-zoom, double-click 1:1 / fit toggle, 90° rotation, and `←` / `→` neighbor navigation with background prefetching.
- **Non-destructive annotations & anti-OOM export**: Arrow, rectangle, ellipse, freehand, highlighter, text, **step counter badges**, mosaic, and Gaussian blur with unlimited `⌘Z` / `⌘⇧Z` undo/redo. `⌘S` **defaults to Save As Copy** (format & Original/8K/4K cap, using Core Image GPU tiled export for huge images), plus confirmation-gated Overwrite Original and `⌘C` copy.
- **Drop-in Preview replacement**: Registers `CFBundleDocumentTypes` in `Info.plist`, with one-click default viewer setup and single/multi-window toggle (multi-window by default) in **Settings › Integration**. Temporarily shows a Dock icon (`⌘Tab` support) while viewer windows are open and returns to pure menu-bar mode once all are closed.

### 10. ✂️ Region Screenshot & Floating Pin
- **Instant multi-display freeze**: Pure native `ScreenCaptureKit` (`SCScreenshotManager` on macOS 14+ with `SCStream` fallback on macOS 13) captures every connected Retina display in parallel. Trigger anywhere with **`⌥A`** (customizable in **Settings › Hotkeys**) to freeze menus, tooltips, and animations in place.
- **Smart window snapping & pixel magnifier**: Hovering highlights windows under the pointer (single-click to capture a window, drag for custom regions, 8 resize handles, arrow-key 1px nudging, `⌘A` full display). Includes a live `11×11` pixel loupe and HEX color picker — press **`C`** to copy `#RRGGBB`.
- **In-place vector annotation (with auto-incrementing step badges)**: Liquid Glass toolbar floats beside the selection with **rectangle, ellipse, arrow, freehand, highlighter, mosaic, blur, text, and step badges (click for numbered circle ①②③, drag to extend a callout pointer)**, 7 preset colors, 3 stroke weights, and `⌘Z` / `⇧⌘Z` undo/redo.
- **Floating Pin windows**: Press **`P`** (or click Pin) to float the screenshot always-on-top right where you captured it. Supports multiple simultaneous pins, free dragging, scroll/pinch zoom (20%–500%), **`⌥ + scroll` opacity adjustment (20%–100%)**, double-click thumbnail collapse, 90° rotation, Follow All Spaces, and right-click **re-annotation mode**.
- **Deep clipboard synergy**: Press **`⌥⌘P`** to pin the current clipboard image straight to your screen, or click the Pin button on any image entry in Clipboard History. Clicking Save silently writes PNGs to `~/Pictures/ClipStats` (customizable in Settings; hold `⇧` or press `⇧⌘S` for Save As).

---

## <a id="showcase"></a>🖼 Visual Showcase

### Status Bar & Interactive Feedback

| Default Status Bar (Complication Badge) | Independent Segment Hover (CPU Segment Glow) |
| :---: | :---: |
| <img src="docs/screenshots/statusbar.png" alt="ClipStats Status Bar Normal" width="400" /> | <img src="docs/screenshots/statusbar-hover.png" alt="ClipStats Segment Hover" width="400" /> |
| <sub>Gestalt proximity alignment, compact 269pt width</sub> | <sub>Hovering over CPU illuminates only CPU; badge remains active</sub> |

| Vertical Dual-Row Network Layout | Classic Solid Tint Mode |
| :---: | :---: |
| <img src="docs/screenshots/statusbar-vertical.png" alt="Vertical Network Speed" width="400" /> | <img src="docs/screenshots/statusbar-solid.png" alt="Solid Tint Background" width="400" /> |

---

### Functional Panels

| Running Apps Inspector (Click any Metric) | Native Clipboard Panel (Default `⌥⌘V`) |
| :---: | :---: |
| <img src="docs/screenshots/running-apps.png" alt="Running Apps Panel" width="380" /> | <img src="docs/screenshots/clipboard-panel.png" alt="Clipboard History Panel" width="380" /> |
| <sub>All regular apps ranked by the active metric; per-core chart with axis; VRAM used/total</sub> | <sub>Sub-millisecond search, media previews, pinning, and instant restore</sub> |

| Hover Preview: Image | Hover Preview: Text | Hover Preview: Files |
| :---: | :---: | :---: |
| <img src="docs/screenshots/preview-image.png" alt="Image Hover Preview" width="300" /> | <img src="docs/screenshots/preview-text.png" alt="Text Hover Preview" width="300" /> | <img src="docs/screenshots/preview-files.png" alt="File Hover Preview" width="300" /> |
| <sub>Scaled to 360pt with true pixel dimensions in the caption</sub> | <sub>Height measured with the real font; long text ends in an ellipsis</sub> | <sub>Text files show their first lines; binaries show metadata only</sub> |

---

### Local Music Player

| Folder-based browsing | Playback, progress & `+` to play next |
| :---: | :---: |
| <img src="docs/screenshots/music-folders.png" alt="Folder-based music library" width="380" /> | <img src="docs/screenshots/music-panel.png" alt="Music player panel" width="380" /> |
| <sub>Multiple roots, drill-down by directory, no tag dependency, lazy durations</sub> | <sub>Click + to insert right after the current track; draggable progress, volume and current-track highlight</sub> |

| Up-next queue (remove / clear) | Menu bar entry (note gently bobs while playing) |
| :---: | :---: |
| <img src="docs/screenshots/music-queue.png" alt="Up-next queue" width="380" /> | <img src="docs/screenshots/statusbar-music.png" alt="Menu bar music entry" width="380" /> |
| <sub>Shows the real playback order; click a row to continue from that track</sub> | <sub>Can be limited to "only while playing" so it yields menu bar space when idle</sub> |

---

### Pocket Mini Translator

| `A文` entry in both panel footers | Bidirectional live translation (type one side, the other fills) |
| :---: | :---: |
| <img src="docs/screenshots/translate-entry.png" alt="Translator Entry Points" width="380" /> | <img src="docs/screenshots/translate-panel.png" alt="Translator Popover" width="380" /> |
| <sub>Available from the clipboard panel and the process inspector; theme toggle still lives in the inspector header and Settings</sub> | <sub>Direction is detected automatically — <code>userName</code> → 用户名, 主要按钮 → <code>Main button</code></sub> |

---

### Liquid Glass Preferences

| Appearance & Notch Spacing Sliders | Status Bar Module Reordering |
| :---: | :---: |
| <img src="docs/screenshots/settings-appearance.png" alt="Appearance Settings" width="420" /> | <img src="docs/screenshots/settings-statusbar.png" alt="Status Bar Settings" width="420" /> |
| <sub>Module spacing (5–20pt) and padding sliders — gaps are strictly equal, keeping the bar compact under the notch</sub> | <sub>Toggle and reorder 6 modules with icon/text prefix options</sub> |

| Clipboard History Limits & Privacy Filters | Customizable Global Hotkeys |
| :---: | :---: |
| <img src="docs/screenshots/settings-clipboard.png" alt="Clipboard Settings" width="420" /> | <img src="docs/screenshots/settings-hotkey.png" alt="Hotkey Settings" width="420" /> |

---

### Finder Context Menu

| Right-click menu: terminal, editors, new files | New File panel with live preview |
| :---: | :---: |
| <img src="docs/screenshots/finder-menu.png" alt="Finder context menu" width="230" /> | <img src="docs/screenshots/finder-newfile.png" alt="New File panel" width="430" /> |
| <sub>Every installed IDE gets its own "Open with X" item; creation actions sit below the separator</sub> | <sub>Six types plus a custom extension, duplicate-safe naming, and a live filename preview</sub> |

| Settings › Integration: extension status and one-click enable |
| :---: |
| <img src="docs/screenshots/settings-integration.png" alt="Integration Settings" width="560" /> |
| <sub>Enable state, System Settings shortcut, re-check, reload Finder, and TCC guidance for Desktop/Documents/Downloads</sub> |

---

## <a id="download"></a>📦 Download & Installation

### Option 1: Pre-built Binary Release (Recommended)
Download the latest pre-compiled binaries from [GitHub Releases](https://github.com/sagirilovely/ClipStats/releases):
- `ClipStats-<version>-macos-universal.zip` —— Universal binary archive (Apple Silicon + Intel), uncompress and run.
- `ClipStats-<version>-macos-universal.dmg` —— Standard macOS drag-and-drop installer disk image.

Once installed, ClipStats checks for a newer release 8 seconds after launch and every 24 hours. When one exists, a small glass popover shows the release notes and "Download & Install" fetches the dmg and mounts it, so overwriting the old copy is all it takes. The check can be disabled in **Settings › About › Software Updates**.

> [!TIP]
> **First-time Gatekeeper Warning Resolution**  
> ClipStats is an open-source project signed with local Ad-hoc certificates. If macOS Gatekeeper alerts that the app cannot be opened:
> 1. In Finder, **Right-click ClipStats.app → Select "Open"**, then click "Open" on the security dialog;
> 2. Or remove the quarantine attribute in Terminal:
>    ```bash
>    xattr -dr com.apple.quarantine /Applications/ClipStats.app
>    ```

### After installing: enable the Finder extension (important)

The context menu is provided by a system **Finder extension**, which has to be enabled once:

1. Open ClipStats → **Settings › Integration** and check the extension status;
2. Click **Open System Settings…** and tick **ClipStats Extension** under **General › Login Items & Extensions › Finder Extensions**;
3. Come back and click **Re-check** — status turns green. If the menu still does not show up, click **Reload Finder**.

> [!NOTE]
> - **macOS 15 (Sequoia)** removed the graphical Finder-extensions toggle. Click **Enable Extension** in the Integration tab instead (the app calls `pluginkit` for you); copy the shown command into Terminal as a fallback. The toggle is back on macOS 26.
> - The first time you create a file in **Desktop / Documents / Downloads**, macOS asks for permission once. You can also grant it early from the Integration tab.
> - Keep the app in `/Applications`: running it straight from the DMG triggers App Translocation and the extension registers from a temporary path.

---

### Option 2: Ultra-Fast Build from Source (No Xcode Required!)
No need to download a 40GB+ Xcode installation. ClipStats compiles using standard lightweight Command Line Tools:

```bash
# 1. Install macOS Command Line Tools (skip if already installed)
xcode-select --install

# 2. Clone the repository
git clone https://github.com/sagirilovely/ClipStats.git
cd ClipStats

# 3. Build Universal app and install into /Applications
make install
```

#### Makefile Commands Cheat Sheet:
```bash
make build        # Compiles native binary to build/ClipStats
make bundle       # Packages ClipStats.app and performs Ad-hoc codesigning
make run          # Compiles, bundles, and launches the app immediately for testing
make install      # Installs ClipStats.app into /Applications
make package      # Produces release-ready Universal zip packages in dist/
make clean        # Removes build artifacts and Swift compiler caches
```

> The first build downloads the official 7-Zip 26.06 arm64 + x86_64 binaries (~2 MB) and verifies their SHA256 into `build/tools/7zz`. For offline builds, place that file in advance or run `./scripts/fetch-7zip.sh` first.

---

## <a id="architecture"></a>🛠 Technical Architecture

ClipStats is built with pure **Swift + AppKit + SwiftUI + Low-Level macOS C APIs**. It does not use heavy external package managers or bloated third-party frameworks.

### Architecture Overview

```mermaid
flowchart TD
    subgraph System["macOS Kernel & Driver Interfaces"]
        MachHost["Mach Kernel (host_statistics64)"]
        IOReg["IOKit / IOAccelerator Driver"]
        SMC["AppleSMC User-Space Driver"]
        SysctlNet["BSD sysctl (NET_RT_IFLIST2)"]
        NSPaste["NSPasteboard Service"]
        CarbonKey["Carbon EventHotKey API"]
        TranslateKit["Translation Framework (macOS 15+)"]
        AVF["AVFoundation / Core Audio"]
    end

    subgraph Engine["Background Metric Engine (Utility QoS)"]
        MetricsEng["MetricsEngine (Scheduled Background Polling)"]
        CPUReader["CPUReader (Tick Differentials)"]
        GPUReader["GPUReader (Device Utilization %)"]
        MemReader["MemoryReader (Physical RAM & Swap)"]
        NetReader["NetworkReader (64-bit Byte Differentials)"]
        ThermalReader["ThermalReader (Adaptive SMC Probe Enumerator)"]
        ProcSampler["ProcessSampler (Top 5 Process Sampler)"]
        ClipMon["ClipboardMonitor (changeCount Polling)"]
    end

    subgraph Storage["Data Persistence Layer"]
        SQLite[("SQLite3 (libsqlite3)\nWAL Mode + SHA-256 Deduplication")]
    end

    subgraph Presentation["Presentation Layer (Main Thread)"]
        StatusItem["StatusItemView\n(Equal-spaced flex layout + SegmentHitView Hover)"]
        AppsPanel["RunningAppsPanelView\n(4-Mode Top 5 Process List + Process Kill)"]
        ClipPanel["ClipboardPanelView\n(SwiftUI Responsive Card Panel)"]
        SettingsWin["SettingsWindowController\n(Liquid Glass Preferences Window)"]
        TranslatePanel["TranslationPanelView\n(EN ↔ ZH Mini Popover)"]
        MusicPanel["MusicPanelView\n(Folder browsing / Player)"]
    end

    subgraph Music["Local Music (AVFoundation)"]
        MusicLib["MusicLibrary\nFolder scan / JSON cache / Lazy durations"]
        MusicPlayer["MusicPlayer\nAVPlayer queue & progress"]
    end

    MachHost --> CPUReader & MemReader
    IOReg --> GPUReader
    SMC --> ThermalReader
    SysctlNet --> NetReader
    NSPaste --> ClipMon

    CPUReader & GPUReader & MemReader & NetReader & ThermalReader --> MetricsEng
    MetricsEng --> ProcSampler
    MetricsEng -->|Main Thread Dispatch| StatusItem
    ProcSampler -->|Process Data Update| AppsPanel

    ClipMon -->|Privacy Filter & Insert| SQLite
    SQLite -->|Sub-millisecond Query| ClipPanel

    StatusItem -.->|Click Segment| AppsPanel
    CarbonKey -.->|Trigger ⌥⌘V| ClipPanel
    StatusItem -.->|Click Badge| ClipPanel
    TranslateKit -->|On-device Inference| TranslatePanel
    AVF --> MusicPlayer
    MusicLib -->|Folder tree| MusicPanel
    MusicPlayer -->|Playback state / progress| MusicPanel
    MusicPanel -->|play / pause / seek| MusicPlayer
    StatusItem -.->|Music Segment| MusicPanel
    ClipPanel -.->|A文 Button| TranslatePanel
    AppsPanel -.->|A文 Button| TranslatePanel
    SettingsWin -.->|Apply Configuration| StatusItem & MetricsEng
```

---

### Low-Level Kernel Sampling Details

| Metric | macOS Underlying API | Performance & Engineering Considerations |
| :--- | :--- | :--- |
| **CPU Load** | `host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, ...)` | Calculates delta between `user`, `system`, `idle`, and `nice` ticks. Zero shell subprocess forks. |
| **GPU Load** | IORegistry `IOAccelerator` → `PerformanceStatistics` | Reads real-time hardware `Device Utilization %` for Apple Silicon unified memory GPUs and Intel graphics. |
| **Physical RAM** | `host_statistics64(HOST_VM_INFO64)` + `sysctl("vm.swapusage")` | Computes active, wired, and compressed pages while subtracting purgeable cache to match Activity Monitor. |
| **Network Speed** | `sysctl(NET_RT_IFLIST2)` parsing `if_msghdr2` | Reads 64-bit `ifi_ibytes` / `ifi_obytes` per interface. Sampling deltas avoid counter wrapping on gigabit networks. |
| **Hardware Thermals**| IOKit `AppleSMC` connection (`IOServiceOpen`) | **Adaptive Dynamic Key Discovery**: Probes and categorizes available sensors at launch, eliminating M-series sensor key breakage. |
| **Running Apps** | `libproc` (`proc_listpids`, `proc_pidinfo`) | High-speed process sampling with `NSRunningApplication` high-res Retina icon resolution. |
| **Local Music** | `AVPlayer` + `FileManager.enumerator` + JSON cache | Stat-only folder scan grouped by directory; lazy durations with at most 3 concurrent loads and a 15-second watchdog so a slow network volume cannot stall the queue. |

---

### How Local Music Playback Works

| Stage | Approach | Engineering Consideration |
| :--- | :--- | :--- |
| **Folder scan** | `FileManager.enumerator` + an extension allow-list | Stat-only; 5,000 tracks in ~0.2 s. Skips hidden files, package descendants, symlinks, and unsupported formats. |
| **Folder grouping** | Group by the relative parent directory | No ID3 / artist / album dependency. Multiple roots stay separated; files directly in a root go to "根目录". |
| **Durations** | Lazy `AVURLAsset` load + JSON cache | Read only when a row appears; at most 3 concurrent loads with a 15-second watchdog so one stalled network volume cannot block every later row. |
| **Playback** | `AVPlayer` + sequential queue | MP3 / M4A / AAC / ALAC / WAV / AIFF / CAF / FLAC; auto-advance at track end, stop at the end of the queue, visible errors for missing or undecodable files. |
| **Up-next** | `queue` + `queueIndex`; `+` inserts at `queueIndex + 1` | Shares the same queue as previous / next, so an inserted track plays next. A track already in the queue is moved instead of duplicated; remove / clear only affect entries after the current one. |
| **Menu bar animation** | 20 fps `Timer` + cached tinted bitmaps while playing | The note bobs by about 1.1pt. Stops immediately on pause, hidden music segment, or Reduce Motion; tinting is cached so each frame avoids `lockFocus`. |
| **LRC lyrics** | Same-name `.lrc` + background parsing + timeline highlight | Handles `[mm:ss.xx]` / `[mm:ss:xx]` and multiple time tags per line; cached by track path with stale-result rejection on track changes. Plain-text LRCs keep stanza breaks, and the panel auto-scrolls with click-to-seek. |
| **Privacy** | Read-only local folders | No uploads, no network, no lyrics. The update check remains the only network request. |

---

### How the Mini Translator Works

| Stage | Approach | Engineering Consideration |
| :--- | :--- | :--- |
| **Direction detection** | Scans Unicode ranges (`0x4E00–0x9FFF` etc. for CJK ideographs and kana) | CJK input becomes 中 → 英, everything else 英 → 中; the variable-naming use case defaults to English without manual flipping. |
| **Translation call** | `TranslationSession.Configuration` + SwiftUI `.translationTask` | The task fires whenever the configuration changes; `prepareTranslation()` handles the language pack, then `translate(_:)` produces the text. Inference stays on-device. |
| **Host view** | A 1×1 `TranslationTaskHost` embedded in the popover background | `.translationTask` only fires for views genuinely attached to a window, so a bare background object is not enough; the 1pt view satisfies that without affecting layout. |
| **Failure handling** | Language-pack pre-check + 6-second watchdog | macOS silently withholds the callback when a pack is missing, so the watchdog converts an endless spinner into actionable "去设置 / 重试" actions and an explicit timeout. |
| **Dependency boundary** | Apple's `Translation` framework only | No API key, no third-party SDK, no network request. On macOS 13 / 14 the popover reports that a newer system is required; every other feature is unaffected. |

---

### Privacy & Clipboard Security

1. **WAL-Mode SQLite3 Native Engine**
   - Directly links to Apple's pre-installed `libsqlite3.dylib` without third-party ORMs.
   - Operates in `PRAGMA journal_mode = WAL;`, providing instant non-blocking reads and sub-millisecond keyword queries.
2. **SHA-256 Content Deduplication**
   - Computes SHA-256 digests via Apple's `CryptoKit` to index only unique records.
3. **100% Local Storage, Nothing Uploaded**
   - Stored strictly in `~/Library/Application Support/ClipStats/clipboard.db`; the music index and duration cache live next to it in `music-library.json`. No telemetry, no analytics; the EN ↔ ZH translator likewise runs entirely on the system framework, locally.
4. **The Only Network Request: Update Check**
   - Once at launch and once every 24 hours the app asks GitHub for the latest release (`releases/latest`). It reads **only the version tag, download URL, and release notes** — never clipboard content, device identifiers, or usage data.
   - You can switch it off in **Settings › About › Software Updates**; a manual "Check for Updates" is then the only thing that goes online. No other network code exists in the project.
5. **Zero Accessibility Permissions Required**
   - Utilizes macOS Carbon `RegisterEventHotKey` for instantaneous invocation without opening sensitive Accessibility key-logging permissions.

---

## <a id="diagnostics"></a>🩺 Diagnostic & Debug Commands

ClipStats features built-in developer diagnostic modes accessible from the command line:

```bash
# 1. Enable verbose kernel sampling logs and layout jitter detection
CLIPSTATS_DIAG=1 ./build/ClipStats.app/Contents/MacOS/ClipStats

# 2. Simulate segment hover and capture offscreen UI screenshots to /tmp/shot-*.png
CLIPSTATS_DIAG=1 CLIPSTATS_DIAG_SHOW=snapshot ./build/ClipStats.app/Contents/MacOS/ClipStats

# 3. Launch directly into the Running Apps CPU panel for inspection
CLIPSTATS_DIAG=1 CLIPSTATS_DIAG_SHOW=apps CLIPSTATS_DIAG_APPS_MODE=cpu ./build/ClipStats.app/Contents/MacOS/ClipStats

# 4. Use an isolated test database to protect production clipboard history
CLIPSTATS_DATA_DIR=/tmp/clipstats-dev ./build/ClipStats.app/Contents/MacOS/ClipStats

# 5. Exercise the real hover-preview pipeline (image / text / files)
CLIPSTATS_DIAG=1 CLIPSTATS_DIAG_SHOW=preview CLIPSTATS_DIAG_PREVIEW_KIND=image ./build/ClipStats.app/Contents/MacOS/ClipStats

# 6. Open the translator and run one real translation (log + /tmp/shot-translate.png)
CLIPSTATS_DIAG=1 CLIPSTATS_DIAG_SHOW=translate CLIPSTATS_DIAG_TRANSLATE_TEXT=userName ./build/ClipStats.app/Contents/MacOS/ClipStats

# 7. Open the update popover and run one check (fake an older version / force the rate-limit fallback)
CLIPSTATS_FAKE_VERSION=1.0.0 CLIPSTATS_DIAG=1 CLIPSTATS_DIAG_SHOW=update ./build/ClipStats.app/Contents/MacOS/ClipStats

# 8. Open the music panel, scan a folder, play the first track, and capture /tmp/shot-music.png
CLIPSTATS_DIAG=1 CLIPSTATS_DIAG_SHOW=music \
CLIPSTATS_DIAG_MUSIC_DIR="$HOME/Music" CLIPSTATS_DIAG_MUSIC_PLAY=1 \
./build/ClipStats.app/Contents/MacOS/ClipStats

# 8.1 Add two tracks to the up-next queue and switch to the queue tab.
#     CLIPSTATS_DIAG_MUSIC_ANIM=1 also captures two menu bar frames to verify the bobbing animation.
CLIPSTATS_DIAG=1 CLIPSTATS_DIAG_SHOW=music \
CLIPSTATS_DIAG_MUSIC_DIR="$HOME/Music" CLIPSTATS_DIAG_MUSIC_PLAY=1 \
CLIPSTATS_DIAG_MUSIC_QUEUE=1 CLIPSTATS_DIAG_MUSIC_ANIM=1 \
./build/ClipStats.app/Contents/MacOS/ClipStats
```

---

## <a id="faq"></a>❓ Frequently Asked Questions (FAQ)

<details>
<summary><b>Q1: How does ClipStats compare to running Stats alongside Maccy?</b></summary>
<p>
Previously, users had to run separate apps for system monitoring and clipboard history, wasting 150MB+ of memory and crowding the menu bar (often getting hidden under MacBook camera notches). ClipStats unifies monitoring, clipboard, local music, and translation in a single 269pt menu bar slot with Apple Liquid Glass styling, uses less than 25MB RAM, and requires no Accessibility permissions.
</p>
</details>

<details>
<summary><b>Q2: Why does ClipStats not ask for Accessibility permissions?</b></summary>
<p>
Many clipboard managers request Accessibility permissions to inject keystrokes and capture hotkeys. ClipStats uses the native macOS Carbon EventHotKey API for hotkeys and monitors system pasteboard change counts directly, avoiding invasive permissions entirely.
</p>
</details>

<details>
<summary><b>Q3: Are temperature sensors supported on M1, M2, M3, and M4 chips?</b></summary>
<p>
Yes! Apple changes SMC temperature sensor key names across M-series generations. ClipStats features a dynamic runtime probe discovery algorithm that scans available SMC keys upon launch, providing reliable temperature readings across base, Pro, Max, and Ultra chips.
</p>
</details>

<details>
<summary><b>Q4: Can I really build this without installing Xcode?</b></summary>
<p>
Absolutely! You only need the macOS Command Line Tools (installable via <code>xcode-select --install</code>, ~200MB). The project compiles directly via a clean Makefile and swiftc, taking only a few seconds.
</p>
</details>

<details>
<summary><b>Q6: Does the app phone home? Can I disable the update check?</b></summary>
<p>
The update check is the only network request in the entire app. It reads the public GitHub release endpoint for the latest version tag, the dmg URL, and the release notes — nothing is uploaded, no account is needed, and no identifiers are sent. It runs 8 seconds after launch and then every 24 hours, and can be turned off in <b>Settings › About › Software Updates</b>; after that the app only goes online when you press "Check for Updates" yourself. When a newer version exists a small glass popover appears; "Download & Install" fetches the dmg into the app's own data folder and mounts it, so you can drag ClipStats into Applications.
</p>
</details>

<details>
<summary><b>Q6: The ClipStats menu is missing from the Finder context menu, or clicking does nothing?</b></summary>
<p>
First make sure the extension is enabled: **Settings › Integration** should read "已启用" in green. If it is grey, click **Open System Settings…** and tick ClipStats under **General › Login Items & Extensions › Finder Extensions**; on macOS 15 that toggle does not exist — just press **Enable Extension** in the Integration tab (it runs <code>pluginkit</code> under the hood). Still nothing after enabling? Click **Reload Finder**. Also make sure the app lives in /Applications — launching it from the DMG registers the extension from a temporary path.
</p>
</details>

<details>
<summary><b>Q5: Does the mini translator need a network connection or a paid API?</b></summary>
<p>
Neither. It uses Apple's built-in <code>Translation</code> framework (macOS 15+) and runs the language model locally — no API key, no quota, no telemetry. Before first use you need to download the EN ↔ ZH language pack once from <b>System Settings › General › Language &amp; Region › Translation Languages</b> (roughly 150MB); after that translation stays fully offline. If the pack is missing the popover says so and offers "去设置 / 重试", and a 6-second watchdog reports a timeout instead of spinning forever. On macOS 13 / 14 the popover explains that a newer system is required, and the rest of the app is unaffected.
</p>
</details>

<details>
<summary><b>Q7: Which audio formats does the music player support? Do I need to import a library?</b></summary>
<p>
No import step. Add one or more local folders from the player's <b>…</b> menu; ClipStats scans them recursively and classifies tracks by folder. Native decoding covers MP3, M4A, AAC, ALAC, WAV, AIFF, CAF, and FLAC. OGG, Opus, WMA, and APE are skipped and counted in the summary because macOS has no decoder for them. No artist / album tag parsing and no lyrics.
</p>
</details>

---

## <a id="license"></a>📄 License & Acknowledgements

- Licensed under the **[MIT License](LICENSE)**. Free for personal and commercial use, modification, and distribution.
- Since 3.2 ClipStats bundles the official **7-Zip 26.06** command-line engine (`Contents/Resources/7zz`) for extraction. That component is licensed under **LGPL 2.1+ / BSD / unRAR restriction**; its full license ships inside the app. ClipStats itself remains MIT and does not provide RAR compression. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Metric collection inspired by [Stats](https://github.com/exelban/stats) (MIT License, Copyright © 2019 Serhiy Mytrovtsiy). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for full attribution.
- The mini translator follows the publicly documented approach of using Apple's `Translation` framework, an idea also used by [Easydict](https://github.com/tisfeng/Easydict) (GPL-3.0). **No Easydict source code is used**; ClipStats remains an independent MIT-licensed project.

---

<div align="center">
  <sub>ClipStats · Privacy in Every Copy, Transparency in Every Cycle</sub>
</div>
