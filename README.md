# Citrus

Citrus is a lightweight, silent background macOS utility for converting files, running quick editing tools, and performing file actions through a drag-and-drop radial wheel.

## Features

- **Silent background operation** — Runs with no Dock icon and no menu bar icon (`LSUIElement`). Reopen Settings anytime by launching Citrus from Spotlight.
- **Drag-and-drop radial wheels** — Start dragging one or more files in Finder and tap/hold a modifier key to summon a radial wheel around the cursor:
  - **⇧ Shift** — Format Conversion wheel
  - **⌘ Cmd** — Tools wheel
  - **⌃ Ctrl** — Actions wheel
- **Liquid Glass ring** — Uses macOS 26's native `NSGlassEffectView` optics when available, with automatic fallback to SwiftUI materials on earlier macOS versions and a Solid wheel style option.
- **Built-in editors & tools** — Compress (image, PDF, video, audio), Crop (with aspect ratio presets), Annotate (pen, arrow, rectangle, text), Redact (blackout, pixelate, blur + Vision OCR text detection), Add Background (gradient frame, corners, shadow), QR code reader, Metadata inspector & privacy stripper, Video/Audio Trim, Video to GIF, Video Snapshot, Merge/Split PDF, PDF Watermark, and PDF Sign.
- **Quick actions & Float shelf** — Float (edge-docked drag-and-drop pill shelf), AirDrop, Copy, Move, Copy Path, and Open in Terminal.
- **Batch conversion & HUD** — Processes multiple files in the background with a floating progress HUD, sound/haptic feedback, and optional Finder reveal or replace-original (moves original to Trash).

## Supported Formats

| Category | Formats | Notes |
| --- | --- | --- |
| Images | JPG, PNG, WebP, HEIC, TIFF, SVG (input), AVIF, GIF | Native ImageIO; `ffmpeg` recommended for WebP, AVIF, SVG, and GIF |
| Video | MP4, MOV, MKV, WebM | Powered by `ffmpeg` (also extracts GIF, MP3, M4A, WAV) |
| Audio | MP3, M4A, WAV, FLAC, OGG, Opus | Powered by `ffmpeg` |
| Documents | PDF, TXT, MD | PDF → JPG/PNG/TXT, Images → PDF, TXT ↔ MD |
| Subtitles | SRT, VTT | SRT ↔ VTT, SRT/VTT → TXT |
| Archives | RAR → ZIP | Powered by `unar` + `/usr/bin/zip` |

## Requirements

- macOS 14.0+ (macOS 26.0+ SDK to compile with `scripts/build_app.sh` and enable native Liquid Glass optics)
- Xcode Command Line Tools (`swiftc`)
- Optional CLI tools (auto-detected from `/opt/homebrew/bin` and `/usr/local/bin`):
  - `ffmpeg` / `ffprobe` — video/audio conversion, compression, trim, GIF, snapshots, WebP/AVIF
  - `exiftool` — fallback metadata stripping for non-image/non-PDF files
  - `unar` — RAR extraction for RAR → ZIP conversion

## Build & Run

### One-step rebuild and relaunch (recommended for development)

Stops any running Citrus instance, rebuilds `dist/Citrus.app`, and opens the new app:

```bash
./scripts/run.sh
```

### Build only

Compiles the Swift sources into `dist/Citrus.app` and applies an ad-hoc code signature:

```bash
./scripts/build_app.sh
```

### Re-tune the wheel's glass

The Liquid Glass values were fitted to screenshots of a reference wheel over a known test pattern. If a macOS update changes how the glass looks, fit them again:

```bash
./scripts/fit_glass.sh
```

With no arguments it lists the options; the steps are at the top of the script. Bring your own reference screenshots, since none are included.

## Project Structure

```text
Sources/Citrus/
├── App/          # Entry point, AppDelegate, UserDefaults settings, DebugLog
├── Engines/      # ConversionEngine, JobRunner, ToolLocator
├── Float/        # FloatShelfManager (edge-docked drop shelf)
├── Formats/      # FileFormat, ConversionMatrix, ToolID, ActionID, WheelItem
├── Radial/       # DragMonitor, RadialWheelPanel, RadialWheelView
├── Settings/     # SettingsWindowController, SettingsView
├── Tools/        # ActionExecutor, ToolsEngine, and 8 floating editor windows
└── UI/           # NativeGlassView, LensGlassView, ProgressHUD, Theme/Feedback sounds
scripts/
├── build_app.sh  # Compile & bundle dist/Citrus.app
├── fit_glass.sh  # Fit the wheel's glass to a reference screenshot
├── verify.sh     # Run the conversion checks
└── run.sh        # Quit old instance, rebuild, and launch
Tests/Verify/     # Checks run by verify.sh
Tools/GlassFit/   # Source of the glass fitting tool
Resources/        # Info.plist and app icons
```

## Troubleshooting

- **Logs**: Runtime and error logs are written to `~/Library/Logs/Citrus/debug.log`.
- **Reopen Settings**: Search for **Citrus** in Spotlight or click **Quit Citrus** inside the General/About tab to exit.
- **Check installed engines**: Open **Settings → Compatibility** to see which local tools (`ffmpeg`, `ffprobe`, `exiftool`, `unar`, `pandoc`, LibreOffice) were detected.
