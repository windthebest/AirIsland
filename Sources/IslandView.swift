import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Authentic Apple Components

/// 6-bar Dynamic Island audio waveform with bell-curve amplitude envelope & artwork-tinted bars.
struct AppleWaveformView: View {
    let isPlaying: Bool
    var tint: Color
    var height: CGFloat = 15

    private let weights: [CGFloat] = [0.55, 0.85, 1.0, 0.92, 0.72, 0.48]
    private let speeds: [Double] = [4.6, 5.8, 5.1, 6.4, 4.9, 5.5]
    private let phases: [Double] = [0.2, 1.5, 2.7, 0.9, 3.8, 2.1]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 1.9) {
                ForEach(0..<6, id: \.self) { i in
                    let wave = 0.5 + 0.35 * sin(t * speeds[i] + phases[i]) + 0.15 * sin(t * (speeds[i] * 1.7) + phases[i] * 2.1)
                    let targetH = isPlaying ? max(3.0, height * weights[i] * CGFloat(wave)) : 2.6
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [tint, tint.opacity(0.68)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 2.2, height: targetH)
                }
            }
            .frame(height: height)
        }
    }
}

/// Drawn Apple-exact Battery Pill glyph (matches iOS/macOS Dynamic Island charging indicator).
struct AppleBatteryGlyph: View {
    let percentage: Int
    let isCharging: Bool
    let isPluggedIn: Bool

    private var fillColor: Color {
        if isPluggedIn { return Color(red: 0.19, green: 0.82, blue: 0.35) } // Apple System Green #30D158
        if percentage <= 20 { return Color(red: 1.0, green: 0.27, blue: 0.23) } // Apple System Red #FF453A
        return .white
    }

    var body: some View {
        HStack(spacing: 1.5) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .stroke(Color.white.opacity(0.38), lineWidth: 1.1)
                    .frame(width: 24, height: 12)

                let fillW = max(2.5, 20.0 * CGFloat(min(100, max(0, percentage))) / 100.0)
                RoundedRectangle(cornerRadius: 2.0, style: .continuous)
                    .fill(fillColor)
                    .frame(width: fillW, height: 8.2)
                    .padding(.leading, 2.0)

                if isPluggedIn {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7.5, weight: .black))
                        .foregroundColor(.black.opacity(0.88))
                        .frame(width: 24, height: 12)
                }
            }

            // Positive terminal nub
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.white.opacity(0.38))
                .frame(width: 1.6, height: 4.5)
        }
    }
}

/// Authentic macOS Control Center-style thick capsule volume slider (no legacy knob).
struct AppleVolumeCapsuleSlider: View {
    @Binding var value: Float
    let isMuted: Bool
    var onChange: (Float) -> Void

    @State private var isDragging = false

    private var speakerIcon: String {
        if isMuted || value <= 0.01 { return "speaker.slash.fill" }
        if value < 0.33 { return "speaker.wave.1.fill" }
        if value < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let clamped = CGFloat(min(1, max(0, isMuted ? 0 : value)))

            ZStack(alignment: .leading) {
                // Dark glass track
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.14))

                // Pure white fluid fill
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: max(geo.size.height, w * clamped))

                // Embedded adaptive speaker symbol on left
                Image(systemName: speakerIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(clamped > 0.14 ? .black.opacity(0.82) : .white.opacity(0.85))
                    .padding(.leading, 8)
            }
            .clipShape(Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
            )
            .scaleEffect(y: isDragging ? 1.08 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isDragging)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isDragging = true
                        let next = Float(min(1, max(0, drag.location.x / w)))
                        value = next
                        onChange(next)
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
        }
        .frame(height: 24)
    }
}

/// Tactile Apple bounce button style.
struct IslandBounceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1.0)
            .opacity(configuration.isPressed ? 0.75 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

// MARK: - Main Apple CenterHUD Dynamic Island View

struct IslandView: View {
    @ObservedObject var vm: IslandViewModel

    private var topShoulder: CGFloat {
        switch vm.mode {
        case .idle: return 8
        case .compact: return 11
        case .alert: return 13
        case .expanded: return 18
        }
    }

    private var bottomCorner: CGFloat {
        switch vm.mode {
        case .idle: return 11
        case .compact: return 16
        case .alert: return 19
        case .expanded: return 30
        }
    }

    private var islandShape: NotchIslandShape {
        NotchIslandShape(topShoulderRadius: topShoulder, bottomCornerRadius: bottomCorner)
    }

    private var keyLineOpacity: Double {
        switch vm.mode {
        case .idle: return 0.0
        case .compact: return 0.13
        case .alert: return 0.16
        case .expanded: return 0.20
        }
    }

    var body: some View {
        let size = vm.currentSize
        let adjunctDiameter = IslandViewModel.adjunctPillDiameter
        let adjunctOffset = size.width / 2 + IslandViewModel.adjunctGap + adjunctDiameter / 2

        ZStack(alignment: .top) {
            // DETACHED MITOSIS ADJUNCT PILL (Apple CenterHUDAdjunctMitosisZone!)
            if vm.showsMitosisAdjunct {
                mitosisAdjunctPill
                    .frame(width: adjunctDiameter, height: adjunctDiameter)
                    .offset(x: adjunctOffset, y: 0)
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.4).combined(with: .opacity).combined(with: .offset(x: -24)),
                            removal: .scale(scale: 0.4).combined(with: .opacity).combined(with: .offset(x: -20))
                        )
                    )
            }

            // PRIMARY DYNAMIC ISLAND SHELL
            ZStack(alignment: .top) {
                // Pure OLED Matte Black Body + Subtle Ambient Glow (expanded media only)
                islandShape
                    .fill(Color.black)
                    .overlay(
                        Group {
                            if vm.mode == .expanded && vm.expandedKind == .media && !vm.media.track.isEmpty {
                                RadialGradient(
                                    colors: [vm.artworkAccent.opacity(0.14), Color.clear],
                                    center: UnitPoint(x: 0.18, y: 0.46),
                                    startRadius: 8,
                                    endRadius: 150
                                )
                                .clipShape(islandShape)
                                .allowsHitTesting(false)
                            }
                        }
                    )
                    // Apple CenterHUD Hairline Specular KeyLine (0.5pt Retina crisp, invisible at top bezel)
                    .overlay(
                        islandShape
                            .stroke(
                                LinearGradient(
                                    stops: [
                                        .init(color: Color.white.opacity(0.0), location: 0.0),
                                        .init(color: Color.white.opacity(keyLineOpacity * 0.45), location: 0.25),
                                        .init(color: Color.white.opacity(keyLineOpacity), location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.5
                            )
                            .allowsHitTesting(false)
                    )
                    // Dual-layer Apple soft ambient shadow (0 in idle so notch blends 100% invisibly)
                    .shadow(
                        color: Color.black.opacity(vm.mode == .expanded ? 0.48 : (vm.mode == .idle ? 0.0 : 0.22)),
                        radius: vm.mode == .expanded ? 24 : 8,
                        x: 0,
                        y: vm.mode == .expanded ? 12 : 3
                    )
                    .shadow(
                        color: Color.black.opacity(vm.mode == .expanded ? 0.30 : 0.0),
                        radius: 6,
                        x: 0,
                        y: 2
                    )

                // Active Content with Apple CrossBlurFade transition
                Group {
                    switch vm.mode {
                    case .idle:
                        EmptyView()
                    case .compact:
                        compactContent(totalWidth: size.width)
                            .transition(.centerHUDBlur)
                    case .alert:
                        if let alert = vm.activeAlert {
                            alertContent(alert, totalWidth: size.width)
                                .transition(.centerHUDBlur)
                        }
                    case .expanded:
                        expandedContent(totalWidth: size.width)
                            .transition(.centerHUDBlur)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(islandShape)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .contentShape(islandShape)
            .onTapGesture {
                if vm.mode != .expanded {
                    vm.expand(pin: true)
                }
            }
            .contextMenu {
                Button(vm.mode == .expanded ? "Collapse" : "Expand") {
                    vm.toggleExpanded()
                }
                Divider()
                Menu("Timer") {
                    Button("1 Minute") { vm.timer.start(minutes: 1, label: "Timer") }
                    Button("5 Minutes") { vm.timer.start(minutes: 5, label: "Timer") }
                    Button("10 Minutes") { vm.timer.start(minutes: 10, label: "Timer") }
                    Button("15 Minutes") { vm.timer.start(minutes: 15, label: "Timer") }
                    Button("25 Minutes · Focus") { vm.timer.start(minutes: 25, label: "Focus") }
                    if vm.timer.isActive {
                        Divider()
                        Button("Stop Timer") { vm.timer.stop() }
                    }
                }
                Button("Open Shelf") { vm.expand(kind: .shelf, pin: true) }
                Divider()
                Toggle("Hover to Expand", isOn: $vm.hoverToExpand)
                Toggle("Volume Indicator", isOn: $vm.showVolumeHUD)
                Toggle("Haptic Feedback", isOn: $vm.enableHaptics)
                Divider()
                Button("Quit AirIsland") { NSApp.terminate(nil) }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: vm.mode)
            .animation(.spring(response: 0.34, dampingFraction: 0.80), value: vm.expandedKind)
            .animation(.spring(response: 0.34, dampingFraction: 0.80), value: vm.showInlineVolume)
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: vm.isHovering)
            .animation(.spring(response: 0.40, dampingFraction: 0.76), value: vm.showsMitosisAdjunct)
        }
        .frame(width: vm.canvasSize.width, height: vm.canvasSize.height, alignment: .top)
    }

    // MARK: - Mitosis Detached Adjunct Pill

    private var mitosisAdjunctPill: some View {
        Button {
            vm.expand(kind: vm.timer.isActive ? .timer : .shelf, pin: true)
        } label: {
            ZStack {
                Circle()
                    .fill(Color.black)
                    .overlay(
                        Circle()
                            .stroke(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.06), Color.white.opacity(0.18)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.5
                            )
                    )
                    .shadow(color: .black.opacity(0.32), radius: 8, y: 3)

                if vm.timer.isActive {
                    ZStack {
                        Circle()
                            .stroke(Color.orange.opacity(0.24), lineWidth: 2.2)
                            .frame(width: 22, height: 22)
                        Circle()
                            .trim(from: 0, to: vm.timer.progress)
                            .stroke(Color(red: 1.0, green: 0.62, blue: 0.04), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 22, height: 22)
                        Image(systemName: "timer")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(Color(red: 1.0, green: 0.62, blue: 0.04))
                    }
                } else {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.88))
                }
            }
        }
        .buttonStyle(IslandBounceButtonStyle())
    }

    // MARK: - Compact Wings (Flanking Physical Notch)

    @ViewBuilder
    private func compactContent(totalWidth: CGFloat) -> some View {
        let notchGap = vm.geometry.notchWidth
        let wingWidth = max(42, (totalWidth - notchGap) / 2 - 12)

        HStack(spacing: 0) {
            // LEFT WING
            HStack {
                if vm.media.track.isPlaying {
                    compactArtworkView
                } else if vm.timer.isActive {
                    ZStack {
                        Circle()
                            .stroke(Color.orange.opacity(0.24), lineWidth: 2.2)
                            .frame(width: 20, height: 20)
                        Circle()
                            .trim(from: 0, to: vm.timer.progress)
                            .stroke(Color(red: 1.0, green: 0.62, blue: 0.04), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 20, height: 20)
                        Image(systemName: "timer")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(Color(red: 1.0, green: 0.62, blue: 0.04))
                    }
                } else if !vm.shelf.items.isEmpty {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.88))
                }
            }
            .frame(width: wingWidth, alignment: .leading)
            .padding(.leading, 15)

            // PHYSICAL CAMERA NOTCH SAFE GAP
            Spacer().frame(width: notchGap)

            // RIGHT WING
            HStack {
                if vm.media.track.isPlaying {
                    AppleWaveformView(isPlaying: true, tint: vm.artworkAccent, height: 14)
                } else if vm.timer.isActive {
                    Text(vm.timer.formattedRemaining)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(Color(red: 1.0, green: 0.62, blue: 0.04))
                } else if !vm.shelf.items.isEmpty {
                    Text("\(vm.shelf.items.count)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                }
            }
            .frame(width: wingWidth, alignment: .trailing)
            .padding(.trailing, 15)
        }
        .frame(height: max(vm.geometry.notchHeight + 3.5, IslandViewModel.compactHeight))
    }

    private var compactArtworkView: some View {
        let isVideo = vm.media.track.isVideo
        return Group {
            if let art = vm.media.track.artwork {
                Image(nsImage: art)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(
                    colors: isVideo
                        ? [Color(red: 1.0, green: 0.23, blue: 0.19), Color(red: 0.72, green: 0.08, blue: 0.12)]
                        : [vm.artworkAccent, vm.artworkAccent.opacity(0.55)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay(
                    Image(systemName: isVideo ? "play.fill" : "music.note")
                        .font(.system(size: isVideo ? 9 : 10, weight: .semibold))
                        .foregroundColor(.white)
                )
            }
        }
        .frame(width: isVideo ? 29 : 21, height: isVideo ? 19 : 21)
        .clipShape(RoundedRectangle(cornerRadius: isVideo ? 5 : 6, style: .continuous))
    }

    // MARK: - Transient CenterHUD Alert Pill

    @ViewBuilder
    private func alertContent(_ alert: TransientAlert, totalWidth: CGFloat) -> some View {
        let notchGap = vm.geometry.notchWidth
        let wingWidth = max(62, (totalWidth - notchGap) / 2 - 14)

        HStack(spacing: 0) {
            switch alert.kind {
            case .charging(let pct, let plugged):
                Text(plugged ? "Charging" : "Low Battery")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                HStack(spacing: 6) {
                    Text("\(pct)%")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(plugged ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.27, blue: 0.23))
                    AppleBatteryGlyph(percentage: pct, isCharging: plugged, isPluggedIn: plugged)
                }
                .frame(width: wingWidth, alignment: .trailing)
                .padding(.trailing, 18)

            case .audioDevice(let name, let symbol):
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.90))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: wingWidth, alignment: .trailing)
                    .padding(.trailing, 18)

            case .volume(let level, let muted):
                let icon = muted || level < 0.01 ? "speaker.slash.fill" : (level < 0.35 ? "speaker.wave.1.fill" : (level < 0.7 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"))
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(muted ? Color(red: 1.0, green: 0.27, blue: 0.23) : .white.opacity(0.92))
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous).fill(Color.white.opacity(0.22))
                        Capsule(style: .continuous)
                            .fill(muted ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color.white)
                            .frame(width: max(5, geo.size.width * CGFloat(muted ? 0 : level)))
                    }
                }
                .frame(width: min(wingWidth - 4, 68), height: 5)
                .frame(width: wingWidth, alignment: .trailing)
                .padding(.trailing, 18)

            case .timerDone(let label):
                HStack(spacing: 6) {
                    Image(systemName: "alarm.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color(red: 1.0, green: 0.62, blue: 0.04))
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .frame(width: wingWidth, alignment: .leading)
                .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                Text("0:00")
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundColor(Color(red: 1.0, green: 0.62, blue: 0.04))
                    .frame(width: wingWidth, alignment: .trailing)
                    .padding(.trailing, 18)

            case .info(let title, let symbol, let tint):
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tint)
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                    .frame(width: wingWidth, alignment: .trailing)
                    .padding(.trailing, 18)
            }
        }
        .frame(height: max(vm.geometry.notchHeight + 6.5, 40))
    }

    // MARK: - Expanded CenterHUD Platter (408pt wide, Concentric Apple Design)

    @ViewBuilder
    private func expandedContent(totalWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Minimal, notch-safe top header flanking the camera cutout (no chunky pill tabs!)
            let notchGap = vm.geometry.notchWidth
            let wing = max(72, (totalWidth - notchGap) / 2 - 22)

            HStack(spacing: 0) {
                // Far-left subtle contextual switcher (only shown when relevant)
                HStack(spacing: 6) {
                    if vm.timer.isActive {
                        subtleHeaderIcon(
                            "timer",
                            active: vm.expandedKind == .timer,
                            accent: Color(red: 1.0, green: 0.62, blue: 0.04)
                        ) {
                            vm.triggerHaptic(.generic)
                            vm.expandedKind = (vm.expandedKind == .timer) ? .media : .timer
                        }
                    }
                    if !vm.shelf.items.isEmpty || vm.expandedKind == .shelf {
                        subtleHeaderIcon(
                            "tray.and.arrow.down.fill",
                            active: vm.expandedKind == .shelf,
                            accent: .white
                        ) {
                            vm.triggerHaptic(.generic)
                            vm.expandedKind = (vm.expandedKind == .shelf) ? .media : .shelf
                        }
                    }
                }
                .frame(width: wing, alignment: .leading)
                .padding(.leading, 24)

                Spacer().frame(width: notchGap)

                // Far-right quiet battery indicator
                HStack(spacing: 5) {
                    Text("\(vm.battery.status.percentage)%")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(.white.opacity(0.50))
                    AppleBatteryGlyph(
                        percentage: vm.battery.status.percentage,
                        isCharging: vm.battery.status.isCharging,
                        isPluggedIn: vm.battery.status.isPluggedIn
                    )
                    .scaleEffect(0.82)
                }
                .frame(width: wing, alignment: .trailing)
                .padding(.trailing, 24)
            }
            .frame(height: max(vm.geometry.notchHeight, 33.5))

            // MAIN CONTENT BELOW NOTCH (exact concentric padding: 14pt horizontal + 14pt bottom -> inner radius = 30 - 14 = 16pt)
            Group {
                switch vm.expandedKind {
                case .media:
                    if vm.media.track.isEmpty {
                        expandedIdleHubView
                            .transition(.centerHUDBlur)
                    } else {
                        expandedNowPlayingView
                            .transition(.centerHUDBlur)
                    }
                case .timer:
                    expandedTimerView
                        .transition(.centerHUDBlur)
                case .shelf:
                    expandedShelfView
                        .transition(.centerHUDBlur)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 6)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func subtleHeaderIcon(_ symbol: String, active: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(active ? accent : .white.opacity(0.45))
                .frame(width: 22, height: 22)
                .background(active ? accent.opacity(0.18) : Color.white.opacity(0.06), in: Circle())
        }
        .buttonStyle(IslandBounceButtonStyle())
    }

    // MARK: Expanded — Authentic Apple Dynamic Island Media Player

    private var expandedNowPlayingView: some View {
        let isVideo = vm.media.track.isVideo
        let thumbW: CGFloat = isVideo ? 78 : 54
        let thumbH: CGFloat = isVideo ? 46 : 54
        let thumbRadius: CGFloat = isVideo ? 11 : 14

        return VStack(spacing: 12) {
            // Top Row: Concentric Artwork (16:9 for YouTube, 1:1 for Music/Spotify) + Title/Channel + Waveform
            HStack(spacing: 12) {
                Button {
                    vm.triggerHaptic(.generic)
                    vm.media.openSourceApp()
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        if let art = vm.media.track.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            LinearGradient(
                                colors: isVideo
                                    ? [Color(red: 1.0, green: 0.23, blue: 0.19), Color(red: 0.62, green: 0.06, blue: 0.10)]
                                    : [vm.artworkAccent, vm.artworkAccent.opacity(0.45)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: isVideo ? "play.fill" : "music.note")
                                .font(.system(size: isVideo ? 18 : 22, weight: .semibold))
                                .foregroundColor(.white.opacity(0.92))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }

                        if isVideo {
                            Image(systemName: "play.fill")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2.5)
                                .background(Color(red: 1.0, green: 0.23, blue: 0.19).opacity(0.92), in: Capsule())
                                .padding(4)
                        }
                    }
                    .frame(width: thumbW, height: thumbH)
                    .clipShape(RoundedRectangle(cornerRadius: thumbRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 8, y: 4)
                }
                .buttonStyle(IslandBounceButtonStyle())
                .help("Open \(vm.media.track.appName)")

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(vm.media.track.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(vm.media.track.artist.isEmpty ? vm.media.track.appName : vm.media.track.artist)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    vm.media.openSourceApp()
                }

                AppleWaveformView(isPlaying: vm.media.track.isPlaying, tint: vm.artworkAccent, height: 17)
            }

            // Middle Row: Apple Scrubber Bar (or clean YouTube live status pill when duration isn't exposed by browser)
            if vm.media.track.duration > 0 {
                HStack(spacing: 8) {
                    Text(formatTime(vm.media.track.elapsed))
                        .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(.white.opacity(0.45))

                    GeometryReader { geo in
                        let pct = CGFloat(min(1, max(0, vm.media.track.elapsed / vm.media.track.duration)))
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.18))
                            Capsule(style: .continuous)
                                .fill(isVideo ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color.white.opacity(0.88))
                                .frame(width: max(4, geo.size.width * pct))
                        }
                    }
                    .frame(height: 4.5)

                    Text("-\(formatTime(max(0, vm.media.track.duration - vm.media.track.elapsed)))")
                        .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(.white.opacity(0.45))
                }
            } else {
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.media.track.isPlaying ? (isVideo ? Color(red: 1.0, green: 0.27, blue: 0.23) : vm.artworkAccent) : Color.white.opacity(0.3))
                        .frame(width: 5.5, height: 5.5)
                    Text(vm.media.track.isPlaying ? "Playing in \(vm.media.track.album.isEmpty ? vm.media.track.appName : vm.media.track.album)" : "Paused")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.48))
                    Spacer()
                    if vm.media.track.elapsed > 0 {
                        Text(formatTime(vm.media.track.elapsed))
                            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundColor(.white.opacity(0.40))
                    }
                }
                .padding(.vertical, 1)
            }

            // Optional inline Apple Volume bar when toggled via the audio output icon
            if vm.showInlineVolume {
                AppleVolumeCapsuleSlider(
                    value: Binding(
                        get: { vm.audio.volume },
                        set: { vm.audio.setVolume($0) }
                    ),
                    isMuted: vm.audio.isMuted,
                    onChange: { vm.audio.setVolume($0) }
                )
                .transition(.centerHUDBlur)
            }

            // Bottom Row: Centered Apple Transport Trio flanked by Timer & Audio Output
            HStack {
                // Left: Quick Timer button
                Button {
                    vm.triggerHaptic(.generic)
                    if vm.timer.isActive {
                        vm.expandedKind = .timer
                    } else {
                        vm.timer.start(minutes: 5, label: "Timer")
                    }
                } label: {
                    Image(systemName: "timer")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(vm.timer.isActive ? Color(red: 1.0, green: 0.62, blue: 0.04) : .white.opacity(0.48))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(IslandBounceButtonStyle())
                .help(vm.timer.isActive ? "Show Timer" : "Start 5m Timer")

                Spacer()

                // Center: Authentic Apple Media Controls
                HStack(spacing: 28) {
                    Button {
                        vm.noteUserInteraction()
                        vm.triggerHaptic(.generic)
                        vm.media.previousTrack()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white.opacity(0.90))
                    }
                    .buttonStyle(IslandBounceButtonStyle())

                    Button {
                        vm.noteUserInteraction()
                        vm.triggerHaptic(.alignment)
                        vm.media.togglePlayPause()
                    } label: {
                        Image(systemName: vm.media.track.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 23, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(IslandBounceButtonStyle())

                    Button {
                        vm.noteUserInteraction()
                        vm.triggerHaptic(.generic)
                        vm.media.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white.opacity(0.90))
                    }
                    .buttonStyle(IslandBounceButtonStyle())
                }

                Spacer()

                // Right: Audio Output / Inline Volume toggle
                Button {
                    vm.triggerHaptic(.generic)
                    vm.showInlineVolume.toggle()
                } label: {
                    Image(systemName: vm.audio.outputSymbolName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(vm.showInlineVolume ? .white : .white.opacity(0.55))
                        .frame(width: 30, height: 30)
                        .background(vm.showInlineVolume ? Color.white.opacity(0.14) : Color.clear, in: Circle())
                }
                .buttonStyle(IslandBounceButtonStyle())
                .help(vm.audio.outputDeviceName)
            }
        }
    }

    // MARK: Expanded — Minimal Idle Control Hub (Nothing Playing)

    private var expandedIdleHubView: some View {
        VStack(spacing: 14) {
            // Top row: Audio Output + Quick Resume Play button
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                    Image(systemName: vm.audio.outputSymbolName)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.90))
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.audio.outputDeviceName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("Not Playing")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Quick transport controls to resume last media immediately
                HStack(spacing: 14) {
                    Button {
                        vm.triggerHaptic(.alignment)
                        vm.media.togglePlayPause()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(IslandBounceButtonStyle())

                    Button {
                        vm.triggerHaptic(.generic)
                        vm.expandedKind = .shelf
                    } label: {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.80))
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.09), in: Circle())
                    }
                    .buttonStyle(IslandBounceButtonStyle())
                    .help("Drop Shelf")
                }
            }

            // Middle: Authentic Apple Control Center Volume Capsule Slider
            AppleVolumeCapsuleSlider(
                value: Binding(
                    get: { vm.audio.volume },
                    set: { vm.audio.setVolume($0) }
                ),
                isMuted: vm.audio.isMuted,
                onChange: { vm.audio.setVolume($0) }
            )

            // Bottom: Minimal Quick Timers
            HStack(spacing: 6) {
                Image(systemName: "timer")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color(red: 1.0, green: 0.62, blue: 0.04))

                ForEach([5, 10, 15, 25], id: \.self) { mins in
                    Button {
                        vm.triggerHaptic(.alignment)
                        vm.timer.start(minutes: mins, label: mins == 25 ? "Focus" : "Timer")
                        vm.expandedKind = .timer
                    } label: {
                        Text("\(mins)m")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundColor(Color(red: 1.0, green: 0.68, blue: 0.16))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.orange.opacity(0.14), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(IslandBounceButtonStyle())
                }

                Spacer()
            }
        }
    }

    // MARK: Expanded — Authentic Apple Clock Dynamic Island Timer

    private var expandedTimerView: some View {
        let appleOrange = Color(red: 1.0, green: 0.62, blue: 0.04)

        return HStack(spacing: 14) {
            // Left: Authentic iOS/macOS Dynamic Island circular Pause & Cancel buttons
            HStack(spacing: 10) {
                Button {
                    vm.triggerHaptic(.alignment)
                    vm.timer.togglePause()
                } label: {
                    Image(systemName: vm.timer.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(appleOrange)
                        .frame(width: 46, height: 46)
                        .background(appleOrange.opacity(0.22), in: Circle())
                }
                .buttonStyle(IslandBounceButtonStyle())

                Button {
                    vm.triggerHaptic(.generic)
                    vm.timer.stop()
                    vm.expandedKind = .media
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white.opacity(0.90))
                        .frame(width: 46, height: 46)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(IslandBounceButtonStyle())
            }

            Spacer()

            // Right: Apple Clock label + crisp SF Pro Light tabular countdown
            VStack(alignment: .trailing, spacing: 0) {
                HStack(spacing: 6) {
                    Button {
                        vm.triggerHaptic(.generic)
                        vm.timer.addMinute()
                    } label: {
                        Text("+1m")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(appleOrange.opacity(0.9))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(appleOrange.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(IslandBounceButtonStyle())

                    Text(vm.timer.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(appleOrange)
                }

                Text(vm.timer.formattedRemaining)
                    .font(.system(size: 38, weight: .light, design: .rounded).monospacedDigit())
                    .foregroundColor(appleOrange)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.easeInOut(duration: 0.2), value: vm.timer.remainingSeconds)
            }
        }
        .padding(.top, 10)
    }

    // MARK: Expanded — Clean Concentric Drop Shelf

    private var expandedShelfView: some View {
        VStack(spacing: 10) {
            if vm.shelf.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: vm.isDragTargeted ? "arrow.down.circle.fill" : "tray.and.arrow.down")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(vm.isDragTargeted ? .white : .white.opacity(0.55))
                    Text(vm.isDragTargeted ? "Drop to Hold" : "Drop Files Here")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(vm.isDragTargeted ? 0.50 : 0.14),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color.white.opacity(vm.isDragTargeted ? 0.10 : 0.03))
                        )
                )
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(vm.shelf.items) { item in
                            VStack(spacing: 4) {
                                ZStack(alignment: .topTrailing) {
                                    Image(nsImage: item.icon)
                                        .resizable()
                                        .frame(width: 34, height: 34)
                                        .padding(4)
                                    Button {
                                        vm.shelf.remove(item)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundColor(.white.opacity(0.65))
                                    }
                                    .buttonStyle(.plain)
                                }
                                Text(item.name)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.white.opacity(0.82))
                                    .lineLimit(1)
                                    .frame(width: 64)
                            }
                            .padding(6)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .onTapGesture { vm.shelf.reveal(item) }
                            .onDrag { NSItemProvider(object: item.url as NSURL) }
                        }
                    }
                }
                .frame(height: 76)

                HStack {
                    Button {
                        vm.triggerHaptic(.alignment)
                        vm.shelf.airDropAll(from: nil)
                    } label: {
                        Label("AirDrop", systemImage: "airplayaudio")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(Color.white, in: Capsule(style: .continuous))
                    }
                    .buttonStyle(IslandBounceButtonStyle())

                    Spacer()

                    Button {
                        vm.triggerHaptic(.generic)
                        vm.shelf.clear()
                        vm.expandedKind = .media
                    } label: {
                        Text("Clear")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.60))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(IslandBounceButtonStyle())
                }
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
