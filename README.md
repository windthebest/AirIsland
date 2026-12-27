<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="AirIsland App Icon" />
</p>

# AirIsland

A lightweight, native **Swift + AppKit + SwiftUI** Dynamic Island for notched Apple Silicon MacBooks (built and tuned for the MacBook Air 15" M2 and compatible with any notched or non-notched Mac running macOS 14+).

No Electron, no third-party dependencies, and no SIP modifications required.

## Features

- **Notch-Fused Silhouette:** Dynamically reads `NSScreen.auxiliaryTopLeftArea` and `NSScreen.auxiliaryTopRightArea` to lock flush onto your physical notch across display scaling changes, with smooth cubic Bezier top shoulders, continuous bottom corners, a `0.5 pt` specular rim keyline, and full click-through outside the visible island.
- **Cross-Blur-Fade Morphs & Spring Physics:** Fluid damped spring animations (`response: 0.42`, `dampingFraction: 0.78`) with blur + opacity + scale transitions between Idle, Compact, Alert, and Expanded states.
- **Now Playing & YouTube Video Live Activity:** Displays album artwork or 16:9 YouTube video thumbnails, track/video titles, artist/channel names, scrubber progress, dynamic artwork color extraction, a 6-bar animated waveform, and universal Play/Pause/Prev/Next controls for **Apple Music**, **Spotify**, and **YouTube / YouTube Music** across Safari, Chrome, Arc, Brave, Edge, Vivaldi, Opera, and Orion.
- **Mitosis Detached Adjunct Pill:** When both media playback and a timer (or held shelf files) are active while collapsed, a detached circular pill splits off to the right of the island with a live progress ring.
- **Live System Alerts:**
  - **Charging & Low Battery** pills with an Apple-style drawn battery glyph via IOKit (`IOPSCopyPowerSourcesInfo`).
  - **Audio Output Device** switch alerts (AirPods, headphones, speakers) and an inline Control Center-style **Volume Capsule Slider** via CoreAudio.
- **Live Activity Timers:** Quick `5m` / `10m` / `15m` / `25m` timers with a ticking countdown ring on the notch wings and a dedicated expanded Clock-style view.
- **Drag-and-Drop File Shelf:** Drag files onto your notch to auto-open the tray, hold files across Spaces, drag them back out, or share via AirDrop.

## Requirements

- macOS 14.0 (Sonoma) or newer
- Apple Silicon Mac (`arm64`)
- Xcode Command Line Tools (`xcode-select --install`)

## Build & Run

```bash
git clone https://github.com/NoddleGuy/AirIsland.git
cd AirIsland
./build_app.sh
open build/AirIsland.app
```

To install permanently, drag `build/AirIsland.app` into `/Applications`.

## Usage

- **Hover or click** the notch to expand the island; click anywhere outside to collapse.
- **Drag files** onto the notch to hold them in the Drop Shelf.
- **Right-click** the island or use the subtle capsule icon in your menu bar to start timers, toggle hover/volume HUD/haptics, preview alerts, re-center on the notch, or quit.

## Project Structure

```text
Sources/
├── AppMain.swift                 # Accessory app lifecycle (LSUIElement)
├── NotchGeometry.swift           # Public NSScreen notch detection
├── IslandShape.swift             # Cubic Bezier bezel-fused shape & blur transition
├── ColorExtractor.swift          # Dynamic album-art dominant color extraction
├── MediaMonitor.swift            # Apple Music, Spotify & MediaRemote bridge
├── SystemMonitors.swift          # IOKit battery, CoreAudio output/volume, Timer, Shelf
├── IslandViewModel.swift         # State machine & mitosis layout logic
├── IslandView.swift              # SwiftUI island UI & animations
└── IslandWindowController.swift  # Floating NSPanel, click-through hit-testing, menu bar item
```

## License

MIT — see [LICENSE](LICENSE).
