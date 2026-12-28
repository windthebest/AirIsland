<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="AirIsland App Icon" />
</p>

# AirIsland

A lightweight, native Dynamic Island for **macOS (Apple Silicon)** and **Windows 10 / Windows 11 (x64)**.

- **macOS:** Pure Swift + AppKit + SwiftUI (`0.0%` idle CPU, `0` wakeups/sec, no Electron, no SIP modifications).
- **Windows 10/11 x64:** Pure C# + .NET 8 WPF + WinRT SMTC + WASAPI CoreAudio (single standalone `AirIsland.exe`, zero runtime installation needed).

## Features

- **Apple CenterHUD Physics & Visuals:** Damped spring animations (`dampingRatio = 0.694` expand overshoot), OLED black continuous pill silhouette, `0.5 pt` specular rim keyline, artwork-tinted ambient glow, and full click-through outside the visible island so browsers and games underneath are never interrupted.
- **Now Playing, YouTube & Interactive Fluid Scrubber:**
  - Displays album artwork or 16:9 YouTube thumbnails, title/artist, dynamic artwork-tinted 6-bar GPU waveform, and Play/Pause/Prev/Next transport controls for **Spotify**, **Apple Music**, **YouTube / YouTube Music**, and more.
  - **Apple Hold-and-Drag Timeline Scrubber:** Press and hold the progress bar to swell it into a bold `12 pt` luminous bar with bolder live timestamps, elastic edge stretch, and instant seeking.
- **Live Timers & Stopwatches:**
  - **macOS:** Automatically detects live timers and stopwatches created in Apple's **Clock.app** (plus quick built-in presets).
  - **Windows:** Built-in live timers & stopwatch with laps plus quick launch into Windows Clock (`ms-clock:`).
- **Mitosis Detached Adjunct Pill:** When two live activities coexist (e.g. music + timer/stopwatch/shelf), a circular pill detaches beside the island.
- **Live System Alerts & Volume Control:** Charging / Low Battery pills, audio output device switch alerts, and an inline Control Center-style capsule volume slider.
- **Drag-and-Drop File Shelf:** Drag real files or folders onto the island to hold them temporarily, drag them back out, or reveal them in Finder / Explorer (never opens randomly on normal clicks).
- **Position, Size & Customization:** Drag the island anywhere on screen, resize `75%–140%`, toggle **Hover to Open Island**, toggle **Launch at Login / Startup**, or click **Reset to Default**.

---

## Build & Run — macOS (Apple Silicon)

**Requirements:** macOS 14.0+, Apple Silicon (`arm64`), Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/windthebest/AirIsland.git
cd AirIsland
./build_app.sh
open build/AirIsland.app
```

---

## Build & Run — Windows 10 & Windows 11 (x64)

### Option 1: Download Prebuilt `AirIsland.exe`
Download the latest **`AirIsland-win-x64`** artifact from the [GitHub Actions](https://github.com/windthebest/AirIsland/actions) tab, unzip `AirIsland.exe`, and double-click to run (standalone self-contained x64 binary — no .NET runtime install required).

### Option 2: Build From Source on Windows 10/11 (x64)
**Requirements:** Windows 10 (1809+) or Windows 11 (x64) and [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0).

```powershell
git clone https://github.com/windthebest/AirIsland.git
cd AirIsland
.\windows\build_windows.ps1
.\windows\dist\win-x64\AirIsland.exe
```

---

## Project Structure

```text
Sources/                          # macOS (Swift + AppKit + SwiftUI)
├── AppMain.swift
├── AppleClockMonitor.swift       # Live Apple Clock.app timer & stopwatch reader
├── ColorExtractor.swift
├── IslandShape.swift
├── IslandView.swift
├── IslandViewModel.swift
├── IslandWindowController.swift
├── MediaMonitor.swift
├── NotchGeometry.swift
├── PositionSizeWindow.swift
├── SystemMonitors.swift
└── YouTubeMonitor.swift

windows/                          # Windows 10 / 11 x64 (C# + .NET 8 WPF)
├── build_windows.ps1
└── AirIsland/
    ├── AirIsland.csproj
    ├── App.xaml / App.xaml.cs
    ├── Models/AppSettings.cs
    ├── Services/
    │   ├── ColorExtractor.cs
    │   ├── NativeInterop.cs
    │   ├── SpringAnimator.cs
    │   ├── SystemActivityService.cs
    │   ├── WindowsAudioMonitor.cs
    │   └── WindowsMediaMonitor.cs
    └── UI/
        ├── IslandWindow.xaml / .cs
        ├── PositionSizeWindow.xaml / .cs
        ├── TrayManager.cs
        └── WaveformControl.cs
```

## License

MIT — see [LICENSE](LICENSE).
