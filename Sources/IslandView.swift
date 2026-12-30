import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Authentic Apple Components

/// Pure GPU-composited 6-bar Dynamic Island audio waveform using CoreAnimation `CAKeyframeAnimation`.
/// Runs on WindowServer GPU at native display refresh rate with 0.0% main-thread CPU and 0 wakeups/sec!
final class WaveformNSView: NSView {
    private var barLayers: [CALayer] = []
    private var currentIsPlaying = false
    private var currentTintCG: CGColor = NSColor.white.cgColor
    private var currentHeight: CGFloat = 15

    private let weights: [CGFloat] = [0.52, 0.84, 1.0, 0.90, 0.70, 0.46]
    private let durations: [CFTimeInterval] = [0.76, 0.62, 0.70, 0.58, 0.74, 0.66]
    private let timeOffsets: [CFTimeInterval] = [0.05, 0.22, 0.41, 0.14, 0.53, 0.31]
    private let barWidth: CGFloat = 2.3
    private let barSpacing: CGFloat = 2.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setupBars()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupBars() {
        guard let root = layer else { return }
        for _ in 0..<6 {
            let bar = CALayer()
            bar.cornerRadius = barWidth / 2
            bar.cornerCurve = .continuous
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            root.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    override func layout() {
        super.layout()
        layoutBars()
    }

    private func layoutBars() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let midY = bounds.midY
        for (i, bar) in barLayers.enumerated() {
            let maxH = max(4.0, currentHeight * weights[i])
            let x = CGFloat(i) * (barWidth + barSpacing) + barWidth / 2
            bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: maxH)
            bar.position = CGPoint(x: x, y: midY)
            bar.backgroundColor = currentTintCG
        }
        CATransaction.commit()
    }

    func update(isPlaying: Bool, tint: NSColor, height: CGFloat) {
        let newCG = tint.cgColor
        let heightChanged = abs(height - currentHeight) > 0.1
        let playingChanged = (isPlaying != currentIsPlaying)

        currentHeight = height
        currentTintCG = newCG
        currentIsPlaying = isPlaying

        if heightChanged {
            layoutBars()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for bar in barLayers {
                bar.backgroundColor = newCG
            }
            CATransaction.commit()
        }

        if playingChanged || heightChanged {
            applyAnimations()
        }
    }

    private func applyAnimations() {
        for (i, bar) in barLayers.enumerated() {
            bar.removeAnimation(forKey: "wave")
            let maxH = max(4.0, currentHeight * weights[i])
            let minScale = max(0.18, 2.6 / maxH)

            if currentIsPlaying {
                let anim = CAKeyframeAnimation(keyPath: "transform.scale.y")
                anim.values = [minScale + 0.12, 0.98, 0.42, 0.86, minScale + 0.12]
                anim.keyTimes = [0.0, 0.28, 0.55, 0.80, 1.0]
                anim.duration = durations[i]
                anim.timeOffset = timeOffsets[i]
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                anim.isRemovedOnCompletion = false
                bar.transform = CATransform3DIdentity
                bar.add(anim, forKey: "wave")
            } else {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.22)
                bar.transform = CATransform3DMakeScale(1.0, minScale, 1.0)
                CATransaction.commit()
            }
        }
    }
}

struct AppleWaveformView: NSViewRepresentable {
    let isPlaying: Bool
    var tint: Color
    var height: CGFloat = 15

    private var totalWidth: CGFloat { 6 * 2.3 + 5 * 2.0 }

    func makeNSView(context: Context) -> WaveformNSView {
        let v = WaveformNSView(frame: NSRect(x: 0, y: 0, width: totalWidth, height: height))
        v.update(isPlaying: isPlaying, tint: NSColor(tint), height: height)
        return v
    }

    func updateNSView(_ nsView: WaveformNSView, context: Context) {
        nsView.update(isPlaying: isPlaying, tint: NSColor(tint), height: height)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WaveformNSView, context: Context) -> CGSize? {
        CGSize(width: totalWidth, height: height)
    }
}

/// Drawn Apple-exact Battery Pill glyph (matches iOS/macOS Dynamic Island charging indicator).
struct AppleBatteryGlyph: View {
    let percentage: Int
    let isCharging: Bool
    let isPluggedIn: Bool

    private var fillColor: Color {
        if isPluggedIn { return Color(red: 0.19, green: 0.82, blue: 0.35) }
        if percentage <= 20 { return Color(red: 1.0, green: 0.27, blue: 0.23) }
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
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.14))

                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.94))
                    .frame(width: max(geo.size.height, w * clamped))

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

/// Authentic macOS Control Center-style thick capsule Display Brightness slider.
struct AppleBrightnessCapsuleSlider: View {
    @Binding var value: Float
    var onChange: (Float) -> Void

    @State private var isDragging = false

    private var sunIcon: String {
        value < 0.38 ? "sun.min.fill" : "sun.max.fill"
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let clamped = CGFloat(min(1, max(0, value)))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.14))

                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.94))
                    .frame(width: max(geo.size.height, w * clamped))

                Image(systemName: sunIcon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(clamped > 0.14 ? .black.opacity(0.82) : .white.opacity(0.85))
                    .padding(.leading, 7.5)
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

/// Authentic Apple Dynamic Island / iOS 18 interactive media scrubber.
/// - Resting: sleek 5.5pt translucent track with muted timestamps
/// - Hold & Drag: smoothly swells to a bold 12pt luminous capsule with brighter, bolder timestamps,
///   elastic edge stretch when pulled past 0% / 100%, and tactile haptic feedback!
struct AppleMediaScrubber: View {
    let duration: Double
    let currentElapsed: Double
    let isVideo: Bool
    var onScrubStateChanged: (Bool) -> Void
    var onSeek: (Double) -> Void
    var onHaptic: (NSHapticFeedbackManager.FeedbackPattern) -> Void

    @State private var isDragging = false
    @State private var isHovering = false
    @State private var dragFraction: CGFloat = 0
    @State private var elasticStretch: CGFloat = 0
    @State private var hitEdgeHaptic = false

    private var activeFillColor: Color {
        if isVideo {
            return isDragging ? Color(red: 1.0, green: 0.23, blue: 0.19) : Color(red: 1.0, green: 0.27, blue: 0.23)
        }
        return isDragging ? Color.white : Color.white.opacity(isHovering ? 0.94 : 0.86)
    }

    private var trackHeight: CGFloat {
        if isDragging { return 12.0 }
        if isHovering { return 7.0 }
        return 5.5
    }

    private var displayedElapsed: Double {
        if isDragging {
            return Double(dragFraction) * duration
        }
        return min(max(0, currentElapsed), duration)
    }

    var body: some View {
        let elapsed = displayedElapsed
        let remaining = max(0, duration - elapsed)
        let pct = CGFloat(duration > 0 ? min(1, max(0, elapsed / duration)) : 0)

        HStack(spacing: 9) {
            Text(formatScrubTime(elapsed))
                .font(.system(
                    size: isDragging ? 11.2 : 10.5,
                    weight: isDragging ? .bold : .medium,
                    design: .rounded
                ).monospacedDigit())
                .foregroundColor(Color.white.opacity(isDragging ? 0.96 : 0.45))
                .frame(width: 34, alignment: .leading)

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let fillW = min(w, max(pct > 0 ? max(4, w * pct) : 0, 0))

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(isDragging ? 0.28 : (isHovering ? 0.22 : 0.18)))
                        .frame(width: w, height: trackHeight)

                    Rectangle()
                        .fill(activeFillColor)
                        .frame(width: fillW, height: trackHeight)
                }
                .frame(width: w, height: trackHeight, alignment: .leading)
                .clipShape(Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color.white.opacity(isDragging ? 0.24 : 0.0), lineWidth: 0.5)
                        .frame(width: w, height: trackHeight)
                )
                .scaleEffect(x: 1.0 + abs(elasticStretch) * 0.02, y: 1.0, anchor: elasticStretch >= 0 ? .leading : .trailing)
                .offset(x: elasticStretch)
                .frame(width: w, height: 22, alignment: .center)
                .contentShape(Rectangle())
                .coordinateSpace(name: "appleScrubber")
                .onHover { hovering in
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
                        isHovering = hovering
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("appleScrubber"))
                        .onChanged { value in
                            let raw = value.location.x / w
                            let clamped = min(1, max(0, raw))
                            dragFraction = clamped

                            if !isDragging {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                                    isDragging = true
                                }
                                onScrubStateChanged(true)
                                onHaptic(.alignment)
                            }

                            // Signature Apple rubber-band elastic pull at 0% and 100% edges
                            if raw < 0 {
                                elasticStretch = max(-4.0, raw * 18.0)
                                if !hitEdgeHaptic {
                                    hitEdgeHaptic = true
                                    onHaptic(.generic)
                                }
                            } else if raw > 1 {
                                elasticStretch = min(4.0, (raw - 1.0) * 18.0)
                                if !hitEdgeHaptic {
                                    hitEdgeHaptic = true
                                    onHaptic(.generic)
                                }
                            } else {
                                if elasticStretch != 0 {
                                    elasticStretch = 0
                                }
                                hitEdgeHaptic = false
                            }
                        }
                        .onEnded { value in
                            let finalPct = min(1, max(0, value.location.x / w))
                            let targetSeconds = Double(finalPct) * duration
                            dragFraction = finalPct
                            onSeek(targetSeconds)
                            onHaptic(.generic)

                            withAnimation(.spring(response: 0.28, dampingFraction: 0.74)) {
                                isDragging = false
                                elasticStretch = 0
                            }
                            hitEdgeHaptic = false
                            onScrubStateChanged(false)
                        }
                )
            }
            .frame(height: 22)

            Text("-\(formatScrubTime(remaining))")
                .font(.system(
                    size: isDragging ? 11.2 : 10.5,
                    weight: isDragging ? .bold : .medium,
                    design: .rounded
                ).monospacedDigit())
                .foregroundColor(Color.white.opacity(isDragging ? 0.96 : 0.45))
                .frame(width: 38, alignment: .trailing)
        }
    }

    private func formatScrubTime(_ secs: Double) -> String {
        let total = max(0, Int(secs.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

struct IslandBounceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.84 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

// MARK: - Main Apple CenterHUD Dynamic Island View

struct IslandView: View {
    @ObservedObject var vm: IslandViewModel
    var onOpenPositionSize: (() -> Void)? = nil

    private var topShoulder: CGFloat {
        switch vm.mode {
        case .idle: return 8
        case .compact: return 10
        case .alert: return 11
        case .expanded: return 13
        }
    }

    /// Exact Apple Dynamic Island corner radii extracted from MenuBarAgent (`44–45pt` expanded, semicircular compact).
    private var bottomCorner: CGFloat {
        switch vm.mode {
        case .idle: return 11
        case .compact: return 18.5
        case .alert: return 19.5
        case .expanded: return 42
        }
    }

    private var islandShape: NotchIslandShape {
        NotchIslandShape(
            topShoulderRadius: topShoulder,
            bottomCornerRadius: bottomCorner,
            detached: vm.isFloatingDetached
        )
    }

    private var keyLineOpacity: Double {
        if vm.isRepositionMode { return 0.35 }
        switch vm.mode {
        case .idle: return (vm.isHovering || vm.isFloatingDetached) ? 0.16 : 0.0
        case .compact: return vm.isHovering ? 0.20 : 0.12
        case .alert: return 0.16
        case .expanded: return 0.20
        }
    }

    var body: some View {
        let size = vm.currentSize
        let adjunctDiameter = IslandViewModel.adjunctPillDiameter
        let adjunctOffset = size.width / 2 + IslandViewModel.adjunctGap + adjunctDiameter / 2

        ZStack(alignment: .top) {
            // DETACHED MITOSIS ADJUNCT PILL (Apple CenterHUDAdjunctMitosisZone)
            if vm.showsMitosisAdjunct {
                mitosisAdjunctPill
                    .frame(width: adjunctDiameter, height: adjunctDiameter)
                    .offset(x: adjunctOffset, y: 0)
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.35).combined(with: .opacity).combined(with: .offset(x: -26)),
                            removal: .scale(scale: 0.35).combined(with: .opacity).combined(with: .offset(x: -22))
                        )
                    )
            }

            // PRIMARY DYNAMIC ISLAND SHELL
            ZStack(alignment: .top) {
                islandShape
                    .fill(Color.black)
                    .overlay(
                        Group {
                            if vm.mode == .expanded && vm.expandedKind == .media && !vm.media.track.isEmpty {
                                RadialGradient(
                                    colors: [vm.artworkAccent.opacity(0.16), Color.clear],
                                    center: UnitPoint(x: 0.20, y: 0.45),
                                    startRadius: 8,
                                    endRadius: 160
                                )
                                .clipShape(islandShape)
                                .allowsHitTesting(false)
                            }
                        }
                    )
                    // Apple CenterHUD 0.5pt Retina Specular KeyLine (or Siri/Spotlight Campo iridescent rim!)
                    .overlay(
                        Group {
                            if vm.showCampoGlow && vm.campo.state != .inactive {
                                islandShape
                                    .stroke(
                                        LinearGradient(
                                            colors: [
                                                Color(red: 1.0, green: 0.43, blue: 0.78),
                                                Color(red: 0.66, green: 0.33, blue: 0.97),
                                                Color(red: 0.22, green: 0.74, blue: 0.97),
                                                Color(red: 0.20, green: 0.83, blue: 0.60),
                                                Color(red: 0.98, green: 0.75, blue: 0.14)
                                            ],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        ),
                                        lineWidth: 2.0
                                    )
                                    .shadow(color: Color(red: 0.66, green: 0.33, blue: 0.97).opacity(0.65), radius: 10)
                            } else {
                                islandShape
                                    .stroke(
                                        vm.isRepositionMode
                                            ? LinearGradient(colors: [.cyan.opacity(0.85), .cyan.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                                            : LinearGradient(
                                                stops: [
                                                    .init(color: Color.white.opacity(vm.isFloatingDetached ? keyLineOpacity * 0.7 : 0.0), location: 0.0),
                                                    .init(color: Color.white.opacity(keyLineOpacity * 0.45), location: 0.28),
                                                    .init(color: Color.white.opacity(keyLineOpacity), location: 1.0)
                                                ],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            ),
                                        lineWidth: vm.isRepositionMode ? 1.5 : 0.5
                                    )
                            }
                        }
                        .allowsHitTesting(false)
                    )
                    // Dual-layer Apple soft ambient shadow (`GlassShadowOpacity = 0.5`, skipped when idle)
                    .shadow(
                        color: vm.mode == .idle ? .clear : Color.black.opacity(vm.mode == .expanded ? 0.50 : 0.24),
                        radius: vm.mode == .expanded ? 28 : (vm.mode == .idle ? 0 : 8),
                        x: 0,
                        y: vm.mode == .expanded ? 14 : (vm.mode == .idle ? 0 : 3)
                    )
                    .shadow(
                        color: vm.mode == .expanded ? Color.black.opacity(0.28) : .clear,
                        radius: vm.mode == .expanded ? 6 : 0,
                        x: 0,
                        y: vm.mode == .expanded ? 2 : 0
                    )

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
            .scaleEffect(
                x: vm.elasticScaleX * (vm.isPressed ? 0.965 : 1.0),
                y: vm.elasticScaleY * (vm.isPressed ? 0.965 : 1.0),
                anchor: .top
            )
            .offset(x: vm.elasticOffsetX)
            .contentShape(islandShape)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !vm.isRepositionMode else { return }
                        if vm.mode != .expanded && !vm.isPressed {
                            withAnimation(CenterHUDSpring.hover) { vm.isPressed = true }
                        }
                    }
                    .onEnded { _ in
                        guard !vm.isRepositionMode else { return }
                        if vm.isPressed {
                            withAnimation(CenterHUDSpring.hover) { vm.isPressed = false }
                        }
                        if vm.mode != .expanded {
                            vm.expand(pin: true)
                        }
                    }
            )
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
                Button("Position & Size…") { onOpenPositionSize?() }
                Button("Reset to Default") { vm.resetPositionAndSize() }
                Divider()
                Toggle("Auto-Expand on Hover", isOn: $vm.hoverToExpand)
                Toggle("Hardware HUDs (Volume / Brightness / Focus)", isOn: $vm.showVolumeHUD)
                Toggle("Camera / Mic & Call Indicators", isOn: $vm.showPrivacyIndicators)
                Toggle("Siri & Spotlight Glow", isOn: $vm.showCampoGlow)
                Toggle("Haptic Feedback", isOn: $vm.enableHaptics)
                Divider()
                Button("Quit AirIsland") { NSApp.terminate(nil) }
            }
            .animation(CenterHUDSpring.expand, value: vm.mode)
            .animation(CenterHUDSpring.collapse, value: vm.expandedKind)
            .animation(CenterHUDSpring.collapse, value: vm.showInlineVolume)
            .animation(CenterHUDSpring.hover, value: vm.isHovering)
            .animation(CenterHUDSpring.expand, value: vm.showsMitosisAdjunct)
        }
        .scaleEffect(vm.islandScale, anchor: .top)
        .frame(width: vm.canvasSize.width, height: vm.canvasSize.height, alignment: .top)
    }

    // MARK: - Mitosis Detached Adjunct Pill

    private var mitosisAdjunctPill: some View {
        let appleOrange = Color(red: 1.0, green: 0.62, blue: 0.04)
        let adjunctKind = vm.mitosisAdjunctKind

        return Button {
            switch adjunctKind {
            case .avCall:
                vm.expand(kind: .avCall, pin: true)
            case .media:
                vm.expand(kind: .media, pin: true)
            case .timer:
                vm.expand(kind: .timer, pin: true)
            case .stopwatch:
                vm.expand(kind: .stopwatch, pin: true)
            case .download:
                if let url = vm.downloads.activeDownload?.url {
                    vm.downloads.revealInFinder(url)
                }
            default:
                vm.expand(kind: .shelf, pin: true)
            }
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

                switch adjunctKind {
                case .avCall:
                    HStack(spacing: 3) {
                        if vm.avPrivacy.isScreenRecording {
                            Circle().fill(Color(red: 1.0, green: 0.27, blue: 0.23)).frame(width: 8, height: 8)
                        } else {
                            if vm.avPrivacy.isCameraActive {
                                Circle().fill(Color(red: 0.19, green: 0.82, blue: 0.35)).frame(width: 7, height: 7)
                            }
                            if vm.avPrivacy.isMicActive {
                                Circle().fill(vm.avPrivacy.isMicMuted ? Color(red: 1.0, green: 0.27, blue: 0.23) : appleOrange).frame(width: 7, height: 7)
                            }
                        }
                    }
                case .media:
                    Image(systemName: "music.note")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(vm.artworkAccent)
                case .download:
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.04, green: 0.52, blue: 1.0))
                case .timer:
                    if let ct = vm.appleClock.primaryTimer {
                        TimelineView(.periodic(from: .now, by: ct.isRunning ? 0.5 : 60.0)) { tl in
                            let prog = ct.progress(at: tl.date)
                            let tint = ct.isPaused ? appleOrange.opacity(0.55) : appleOrange
                            ZStack {
                                Circle()
                                    .stroke(tint.opacity(0.24), lineWidth: 2.2)
                                    .frame(width: 22, height: 22)
                                Circle()
                                    .trim(from: 0, to: prog)
                                    .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 22, height: 22)
                                Image(systemName: ct.isFiring(at: tl.date) ? "alarm.fill" : "timer")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(tint)
                            }
                        }
                    } else {
                        ZStack {
                            Circle()
                                .stroke(Color.orange.opacity(0.24), lineWidth: 2.2)
                                .frame(width: 22, height: 22)
                            Circle()
                                .trim(from: 0, to: vm.timer.progress)
                                .stroke(appleOrange, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 22, height: 22)
                            Image(systemName: "timer")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(appleOrange)
                        }
                    }
                case .stopwatch:
                    let running = vm.appleClock.stopwatch?.isRunning == true
                    Image(systemName: "stopwatch.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(running ? appleOrange : appleOrange.opacity(0.55))
                default:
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
        let appleOrange = Color(red: 1.0, green: 0.62, blue: 0.04)
        let notchGap = vm.geometry.notchWidth
        let wingWidth = max(44, (totalWidth - notchGap) / 2 - 12)
        let primary = vm.primaryCompactActivity

        HStack(spacing: 0) {
            // LEFT WING
            HStack {
                switch primary {
                case .media:
                    compactArtworkView
                case .timer:
                    if let ct = vm.appleClock.primaryTimer {
                        TimelineView(.periodic(from: .now, by: ct.isRunning ? 0.5 : 60.0)) { tl in
                            let prog = ct.progress(at: tl.date)
                            let tint = ct.isPaused ? appleOrange.opacity(0.55) : appleOrange
                            ZStack {
                                Circle()
                                    .stroke(tint.opacity(0.24), lineWidth: 2.2)
                                    .frame(width: 20, height: 20)
                                Circle()
                                    .trim(from: 0, to: prog)
                                    .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 20, height: 20)
                                Image(systemName: ct.isFiring(at: tl.date) ? "alarm.fill" : "timer")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(tint)
                            }
                        }
                    } else {
                        ZStack {
                            Circle()
                                .stroke(Color.orange.opacity(0.24), lineWidth: 2.2)
                                .frame(width: 20, height: 20)
                            Circle()
                                .trim(from: 0, to: vm.timer.progress)
                                .stroke(appleOrange, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 20, height: 20)
                            Image(systemName: "timer")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(appleOrange)
                        }
                    }
                case .stopwatch:
                    let running = vm.appleClock.stopwatch?.isRunning == true
                    Image(systemName: "stopwatch.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(running ? appleOrange : appleOrange.opacity(0.58))
                case .avCall:
                    HStack(spacing: 5) {
                        if vm.avPrivacy.isScreenRecording {
                            Circle()
                                .fill(Color(red: 1.0, green: 0.27, blue: 0.23))
                                .frame(width: 8, height: 8)
                            Image(systemName: "record.circle")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Color(red: 1.0, green: 0.27, blue: 0.23))
                        } else {
                            if vm.avPrivacy.isCameraActive {
                                Circle()
                                    .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                                    .frame(width: 7.5, height: 7.5)
                            }
                            if vm.avPrivacy.isMicActive {
                                Image(systemName: vm.avPrivacy.isMicMuted ? "mic.slash.fill" : "mic.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(vm.avPrivacy.isMicMuted ? Color(red: 1.0, green: 0.27, blue: 0.23) : appleOrange)
                            }
                        }
                    }
                case .download:
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.04, green: 0.52, blue: 1.0))
                case .shelf:
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.88))
                case .none:
                    EmptyView()
                }
            }
            .frame(width: wingWidth, alignment: .leading)
            .padding(.leading, 16)

            Spacer().frame(width: notchGap)

            // RIGHT WING
            HStack {
                switch primary {
                case .media:
                    AppleWaveformView(isPlaying: true, tint: vm.artworkAccent, height: 14)
                case .timer:
                    if let ct = vm.appleClock.primaryTimer {
                        TimelineView(.periodic(from: .now, by: ct.isRunning ? 0.25 : 60.0)) { tl in
                            Text(ct.formattedRemaining(at: tl.date))
                                .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                                .foregroundColor(ct.isPaused ? appleOrange.opacity(0.62) : appleOrange)
                                .lineLimit(1)
                        }
                    } else {
                        Text(vm.timer.formattedRemaining)
                            .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundColor(appleOrange)
                            .lineLimit(1)
                    }
                case .stopwatch:
                    if let sw = vm.appleClock.stopwatch {
                        TimelineView(.periodic(from: .now, by: sw.isRunning ? 0.1 : 60.0)) { tl in
                            Text(AppleClockStopwatch.formatCompact(sw.totalElapsed(at: tl.date)))
                                .font(.system(size: 12.0, weight: .medium, design: .rounded).monospacedDigit())
                                .foregroundColor(sw.isRunning ? appleOrange : appleOrange.opacity(0.60))
                                .lineLimit(1)
                        }
                    }
                case .avCall:
                    TimelineView(.periodic(from: .now, by: 1.0)) { tl in
                        let durColor: Color = vm.avPrivacy.isScreenRecording
                            ? Color(red: 1.0, green: 0.27, blue: 0.23)
                            : (vm.avPrivacy.isCameraActive ? Color(red: 0.19, green: 0.82, blue: 0.35) : appleOrange)
                        Text(AVPrivacyMonitor.formatDuration(since: vm.avPrivacy.activeSessionStartDate, at: tl.date))
                            .font(.system(size: 12.0, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundColor(durColor)
                            .lineLimit(1)
                    }
                case .download:
                    if let dl = vm.downloads.activeDownload {
                        Text(dl.formattedSize)
                            .font(.system(size: 11.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundColor(Color(red: 0.35, green: 0.72, blue: 1.0))
                            .lineLimit(1)
                    }
                case .shelf:
                    Text("\(vm.shelf.items.count)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                case .none:
                    EmptyView()
                }
            }
            .frame(width: wingWidth, alignment: .trailing)
            .padding(.trailing, 16)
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
        .frame(width: isVideo ? 30 : 22, height: isVideo ? 19 : 22)
        .clipShape(RoundedRectangle(cornerRadius: isVideo ? 5.5 : 6.5, style: .continuous))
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

            case .accessory(let name, let symbol, let batteryPct):
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.94))
                    Text(name)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.90))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(width: wingWidth, alignment: .leading)
                .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                if let pct = batteryPct {
                    let ringColor: Color = pct <= 20 ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 0.19, green: 0.82, blue: 0.35)
                    HStack(spacing: 5) {
                        Text("\(pct)%")
                            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundColor(ringColor)
                        ZStack {
                            Circle().stroke(ringColor.opacity(0.25), lineWidth: 2.2)
                            Circle()
                                .trim(from: 0, to: CGFloat(min(100, max(0, pct))) / 100.0)
                                .stroke(ringColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 16, height: 16)
                    }
                    .frame(width: wingWidth, alignment: .trailing)
                    .padding(.trailing, 18)
                } else {
                    Text("Connected")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(Color(red: 0.19, green: 0.82, blue: 0.35))
                        .frame(width: wingWidth, alignment: .trailing)
                        .padding(.trailing, 18)
                }

            case .brightness(let level):
                Image(systemName: level < 0.38 ? "sun.min.fill" : "sun.max.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.94))
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous).fill(Color.white.opacity(0.22))
                        Capsule(style: .continuous)
                            .fill(Color.white)
                            .frame(width: max(5, geo.size.width * CGFloat(level)))
                    }
                }
                .frame(width: min(wingWidth - 4, 68), height: 5)
                .frame(width: wingWidth, alignment: .trailing)
                .padding(.trailing, 18)

            case .keyboardBrightness(let level):
                Image(systemName: level < 0.05 ? "light.min" : "light.max")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous).fill(Color.white.opacity(0.22))
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.92))
                            .frame(width: max(5, geo.size.width * CGFloat(level)))
                    }
                }
                .frame(width: min(wingWidth - 4, 68), height: 5)
                .frame(width: wingWidth, alignment: .trailing)
                .padding(.trailing, 18)

            case .capsLock(let on):
                Image(systemName: on ? "capslock.fill" : "capslock")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(on ? .white : .white.opacity(0.55))
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                Text(on ? "Caps Lock" : "Off")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(on ? .white : .white.opacity(0.55))
                    .frame(width: wingWidth, alignment: .trailing)
                    .padding(.trailing, 18)

            case .focus(let enabled, let name):
                let focusPurple = Color(red: 0.56, green: 0.42, blue: 0.96)
                Image(systemName: enabled ? "moon.fill" : "moon")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(enabled ? focusPurple : .white.opacity(0.55))
                    .frame(width: wingWidth, alignment: .leading)
                    .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                Text(enabled ? name : "Focus Off")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(enabled ? focusPurple : .white.opacity(0.60))
                    .lineLimit(1)
                    .frame(width: wingWidth, alignment: .trailing)
                    .padding(.trailing, 18)

            case .downloadDone(let filename, let url):
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color(red: 0.19, green: 0.82, blue: 0.35))
                    Text("Saved")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.90))
                }
                .frame(width: wingWidth, alignment: .leading)
                .padding(.leading, 18)

                Spacer().frame(width: notchGap)

                Text(filename)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color(red: 0.35, green: 0.72, blue: 1.0))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: wingWidth, alignment: .trailing)
                    .padding(.trailing, 18)
                    .onTapGesture {
                        vm.downloads.revealInFinder(url)
                    }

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
        .frame(height: max(vm.geometry.notchHeight + 5.5, IslandViewModel.alertHeight))
    }

    // MARK: - Expanded CenterHUD Platter (Pure iPhone 16 Pro / MacBook Pro Layout)

    @ViewBuilder
    private func expandedContent(totalWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Pure notch clearance zone — completely clean & uncluttered (only shows subtle switcher dot if secondary activity exists)
            let notchGap = vm.geometry.notchWidth
            let wing = max(56, (totalWidth - notchGap) / 2 - 24)

            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    if vm.hasActiveAVActivity {
                        let privColor: Color = vm.avPrivacy.isScreenRecording
                            ? Color(red: 1.0, green: 0.27, blue: 0.23)
                            : (vm.avPrivacy.isCameraActive ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 1.0, green: 0.62, blue: 0.04))
                        subtleHeaderIcon(
                            vm.avPrivacy.isScreenRecording ? "record.circle" : (vm.avPrivacy.isCameraActive ? "video.fill" : "mic.fill"),
                            active: vm.expandedKind == .avCall,
                            accent: privColor
                        ) {
                            vm.noteUserInteraction()
                            vm.triggerHaptic(.generic)
                            vm.expandedKind = (vm.expandedKind == .avCall) ? .media : .avCall
                        }
                    }
                    if vm.hasAnyTimer {
                        subtleHeaderIcon("timer", active: vm.expandedKind == .timer, accent: Color(red: 1.0, green: 0.62, blue: 0.04)) {
                            vm.noteUserInteraction()
                            vm.triggerHaptic(.generic)
                            vm.expandedKind = (vm.expandedKind == .timer) ? .media : .timer
                        }
                    }
                    if vm.hasActiveStopwatch {
                        subtleHeaderIcon("stopwatch.fill", active: vm.expandedKind == .stopwatch, accent: Color(red: 1.0, green: 0.62, blue: 0.04)) {
                            vm.noteUserInteraction()
                            vm.triggerHaptic(.generic)
                            vm.expandedKind = (vm.expandedKind == .stopwatch) ? .media : .stopwatch
                        }
                    }
                    if !vm.shelf.items.isEmpty || vm.expandedKind == .shelf {
                        subtleHeaderIcon("tray.and.arrow.down.fill", active: vm.expandedKind == .shelf, accent: .white) {
                            vm.noteUserInteraction()
                            vm.triggerHaptic(.generic)
                            vm.expandedKind = (vm.expandedKind == .shelf) ? .media : .shelf
                        }
                    }
                }
                .frame(width: wing, alignment: .leading)
                .padding(.leading, 26)

                Spacer().frame(width: notchGap)

                HStack(spacing: 6) {
                    if vm.hardwareHUD.isFocusActive {
                        Image(systemName: "moon.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.42, blue: 0.96))
                            .help(vm.hardwareHUD.activeFocusName)
                    }
                    if vm.hasActiveAVActivity {
                        HStack(spacing: 4) {
                            if vm.avPrivacy.isCameraActive {
                                Circle().fill(Color(red: 0.19, green: 0.82, blue: 0.35)).frame(width: 6.5, height: 6.5)
                            }
                            if vm.avPrivacy.isMicActive {
                                Circle().fill(vm.avPrivacy.isMicMuted ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 1.0, green: 0.62, blue: 0.04)).frame(width: 6.5, height: 6.5)
                            }
                            if vm.avPrivacy.isScreenRecording {
                                Circle().fill(Color(red: 1.0, green: 0.27, blue: 0.23)).frame(width: 6.5, height: 6.5)
                            }
                        }
                    }
                }
                .frame(width: wing, alignment: .trailing)
                .padding(.trailing, 26)
            }
            .frame(height: max(vm.geometry.notchHeight - 2, 30))

            // MAIN CONTENT BELOW PHYSICAL NOTCH — generous Apple 26pt horizontal / 20pt bottom concentric margins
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
                case .stopwatch:
                    expandedStopwatchView
                        .transition(.centerHUDBlur)
                case .avCall:
                    expandedAVCallView
                        .transition(.centerHUDBlur)
                case .shelf:
                    expandedShelfView
                        .transition(.centerHUDBlur)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 4)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func subtleHeaderIcon(_ symbol: String, active: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(active ? accent : .white.opacity(0.42))
                .frame(width: 22, height: 22)
                .background(active ? accent.opacity(0.18) : Color.white.opacity(0.06), in: Circle())
        }
        .buttonStyle(IslandBounceButtonStyle())
    }

    // MARK: Expanded — Authentic iPhone 16 Pro / MacBook Pro Media Dynamic Island

    private var expandedNowPlayingView: some View {
        let isVideo = vm.media.track.isVideo
        let thumbW: CGFloat = isVideo ? 82 : 58
        let thumbH: CGFloat = isVideo ? 48 : 58
        let thumbRadius: CGFloat = isVideo ? 13 : 16

        return VStack(spacing: 13) {
            // Row 1: Concentric Artwork + SF Pro Title/Artist + 6-bar Waveform
            HStack(spacing: 13) {
                Button {
                    vm.noteUserInteraction()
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
                                .font(.system(size: isVideo ? 18 : 23, weight: .semibold))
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
                            .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.50), radius: 10, y: 4)
                }
                .buttonStyle(IslandBounceButtonStyle())
                .help("Open \(vm.media.track.appName)")

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(vm.media.track.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(vm.media.track.artist.isEmpty ? vm.media.track.appName : vm.media.track.artist)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(.white.opacity(0.56))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    vm.media.openSourceApp()
                }

                AppleWaveformView(isPlaying: vm.media.track.isPlaying, tint: vm.artworkAccent, height: 18)
            }

            // Row 2: Scrubber Bar (or Inline Volume Slider when audio output icon tapped)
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
            } else if vm.media.track.duration > 0 {
                TimelineView(.periodic(from: .now, by: vm.media.track.isPlaying ? 1.0 : 60.0)) { tl in
                    AppleMediaScrubber(
                        duration: vm.media.track.duration,
                        currentElapsed: vm.media.track.currentElapsed(at: tl.date),
                        isVideo: isVideo,
                        onScrubStateChanged: { active in
                            vm.noteUserInteraction()
                            vm.isScrubbing = active
                        },
                        onSeek: { target in
                            vm.noteUserInteraction()
                            vm.media.seek(to: target)
                        },
                        onHaptic: { pattern in
                            vm.triggerHaptic(pattern)
                        }
                    )
                }
            } else {
                TimelineView(.periodic(from: .now, by: vm.media.track.isPlaying ? 1.0 : 60.0)) { tl in
                    let liveElapsed = vm.media.track.currentElapsed(at: tl.date)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.media.track.isPlaying ? (isVideo ? Color(red: 1.0, green: 0.27, blue: 0.23) : vm.artworkAccent) : Color.white.opacity(0.3))
                            .frame(width: 5.5, height: 5.5)
                        Text(vm.media.track.isPlaying ? "\(vm.media.track.album.isEmpty ? vm.media.track.appName : vm.media.track.album)" : "Paused")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.48))
                        Spacer()
                        if liveElapsed > 0 {
                            Text(formatTime(liveElapsed))
                                .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                                .foregroundColor(.white.opacity(0.42))
                        }
                    }
                }
            }

            // Row 3: Spacious Apple Transport Trio + AirPlay/Audio Output button
            HStack {
                // Symmetrical balance spacer on left
                Color.clear.frame(width: 30, height: 30)

                Spacer()

                HStack(spacing: 34) {
                    Button {
                        vm.triggerElasticNudge(directionX: -5)
                        vm.triggerHaptic(.generic)
                        vm.media.previousTrack()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                    }
                    .buttonStyle(IslandBounceButtonStyle())

                    Button {
                        vm.triggerElasticNudge(squish: true)
                        vm.triggerHaptic(.alignment)
                        vm.media.togglePlayPause()
                    } label: {
                        Image(systemName: vm.media.track.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 32, height: 30)
                    }
                    .buttonStyle(IslandBounceButtonStyle())

                    Button {
                        vm.triggerElasticNudge(directionX: 5)
                        vm.triggerHaptic(.generic)
                        vm.media.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                    }
                    .buttonStyle(IslandBounceButtonStyle())
                }

                Spacer()

                Button {
                    vm.noteUserInteraction()
                    vm.triggerHaptic(.generic)
                    vm.showInlineVolume.toggle()
                } label: {
                    Image(systemName: vm.audio.outputSymbolName)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundColor(vm.showInlineVolume ? .white : .white.opacity(0.56))
                        .frame(width: 30, height: 30)
                        .background(vm.showInlineVolume ? Color.white.opacity(0.15) : Color.clear, in: Circle())
                }
                .buttonStyle(IslandBounceButtonStyle())
                .help(vm.audio.outputDeviceName)
            }
        }
    }

    // MARK: Expanded — MacBook Pro ProLED XDR System Control Hub (Idle)

    private var expandedIdleHubView: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.09))
                    Image(systemName: vm.audio.outputSymbolName)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(vm.audio.outputDeviceName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(vm.hardwareHUD.isFocusActive ? vm.hardwareHUD.activeFocusName : "Not Playing")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(vm.hardwareHUD.isFocusActive ? Color(red: 0.56, green: 0.42, blue: 0.96) : .white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    vm.triggerElasticNudge(squish: true)
                    vm.triggerHaptic(.alignment)
                    vm.media.togglePlayPause()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(IslandBounceButtonStyle())
            }

            AppleVolumeCapsuleSlider(
                value: Binding(
                    get: { vm.audio.volume },
                    set: { vm.audio.setVolume($0) }
                ),
                isMuted: vm.audio.isMuted,
                onChange: { vm.audio.setVolume($0) }
            )

            AppleBrightnessCapsuleSlider(
                value: Binding(
                    get: { vm.hardwareHUD.displayBrightness },
                    set: { vm.hardwareHUD.setDisplayBrightness($0) }
                ),
                onChange: { vm.hardwareHUD.setDisplayBrightness($0) }
            )

            // Quick ProLED XDR Aperture Actions (Spotlight, Siri, Mic Mute, 5m Timer, Drop Shelf)
            HStack(spacing: 8) {
                quickHubPill("magnifyingglass", label: "Search", tint: .white) {
                    vm.collapse(force: true)
                    CampoMonitor.launchSpotlight()
                }
                quickHubPill("sparkles", label: "Siri", tint: Color(red: 0.72, green: 0.48, blue: 1.0)) {
                    vm.collapse(force: true)
                    CampoMonitor.launchSiri()
                }
                quickHubPill(
                    vm.avPrivacy.isMicMuted ? "mic.slash.fill" : "mic.fill",
                    label: vm.avPrivacy.isMicMuted ? "Muted" : "Mic",
                    tint: vm.avPrivacy.isMicMuted ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 1.0, green: 0.62, blue: 0.04)
                ) {
                    vm.noteUserInteraction()
                    vm.triggerHaptic(.alignment)
                    vm.avPrivacy.toggleMicMute()
                }
                quickHubPill("timer", label: "5m", tint: Color(red: 1.0, green: 0.62, blue: 0.04)) {
                    vm.noteUserInteraction()
                    vm.timer.start(minutes: 5, label: "Timer")
                    vm.expandedKind = .timer
                }
                quickHubPill("tray.and.arrow.down", label: "Shelf", tint: .white.opacity(0.9)) {
                    vm.noteUserInteraction()
                    vm.expandedKind = .shelf
                }
            }
        }
    }

    private func quickHubPill(_ symbol: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(tint)
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.86))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .background(Color.white.opacity(0.09), in: Capsule())
        }
        .buttonStyle(IslandBounceButtonStyle())
    }

    // MARK: Expanded — Active Call, Camera/Mic Privacy & Screen Recording Card

    private var expandedAVCallView: some View {
        let appleGreen = Color(red: 0.19, green: 0.82, blue: 0.35)
        let appleOrange = Color(red: 1.0, green: 0.62, blue: 0.04)
        let appleRed = Color(red: 1.0, green: 0.27, blue: 0.23)

        let titleText: String = {
            if vm.avPrivacy.isScreenRecording { return "Screen Recording" }
            if !vm.avPrivacy.activeCallAppName.isEmpty { return vm.avPrivacy.activeCallAppName }
            if vm.avPrivacy.isCameraActive && vm.avPrivacy.isMicActive { return "Camera & Mic Active" }
            if vm.avPrivacy.isCameraActive { return "Camera Active" }
            return "Microphone Active"
        }()

        let badgeColor: Color = vm.avPrivacy.isScreenRecording ? appleRed : (vm.avPrivacy.isCameraActive ? appleGreen : appleOrange)

        return HStack(spacing: 14) {
            HStack(spacing: 10) {
                if vm.avPrivacy.canMuteMic {
                    Button {
                        vm.triggerElasticNudge(squish: true)
                        vm.triggerHaptic(.alignment)
                        vm.avPrivacy.toggleMicMute()
                    } label: {
                        Image(systemName: vm.avPrivacy.isMicMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(vm.avPrivacy.isMicMuted ? .white : appleOrange)
                            .frame(width: 46, height: 46)
                            .background(vm.avPrivacy.isMicMuted ? appleRed : appleOrange.opacity(0.20), in: Circle())
                    }
                    .buttonStyle(IslandBounceButtonStyle())
                    .help(vm.avPrivacy.isMicMuted ? "Unmute Microphone" : "Mute Microphone")
                }

                if !vm.avPrivacy.activeCallBundleID.isEmpty {
                    Button {
                        vm.noteUserInteraction()
                        vm.triggerHaptic(.generic)
                        vm.avPrivacy.openActiveCallApp()
                    } label: {
                        Image(systemName: "arrow.up.forward.app.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .frame(width: 46, height: 46)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(IslandBounceButtonStyle())
                    .help("Open \(vm.avPrivacy.activeCallAppName)")
                }
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    if vm.avPrivacy.isCameraActive {
                        HStack(spacing: 3.5) {
                            Circle().fill(appleGreen).frame(width: 6, height: 6)
                            Text("Cam").font(.system(size: 10, weight: .semibold)).foregroundColor(appleGreen)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(appleGreen.opacity(0.16), in: Capsule())
                    }
                    if vm.avPrivacy.isMicActive {
                        let mColor = vm.avPrivacy.isMicMuted ? appleRed : appleOrange
                        HStack(spacing: 3.5) {
                            Circle().fill(mColor).frame(width: 6, height: 6)
                            Text(vm.avPrivacy.isMicMuted ? "Muted" : "Mic").font(.system(size: 10, weight: .semibold)).foregroundColor(mColor)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(mColor.opacity(0.16), in: Capsule())
                    }
                }

                Text(titleText)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                TimelineView(.periodic(from: .now, by: 1.0)) { tl in
                    Text(AVPrivacyMonitor.formatDuration(since: vm.avPrivacy.activeSessionStartDate, at: tl.date))
                        .font(.system(size: 26, weight: .light, design: .rounded).monospacedDigit())
                        .foregroundColor(badgeColor)
                }
            }
        }
        .padding(.top, 6)
    }

    // MARK: Expanded — Authentic Apple Clock Dynamic Island Timer

    @ViewBuilder
    private var expandedTimerView: some View {
        let appleOrange = Color(red: 1.0, green: 0.62, blue: 0.04)

        if let primary = vm.appleClock.primaryTimer {
            let secondaryTimers = Array(vm.appleClock.activeTimers.dropFirst().prefix(2))

            VStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: primary.isRunning ? 0.25 : 60.0)) { tl in
                    let isFiring = primary.isFiring(at: tl.date)
                    let prog = primary.progress(at: tl.date)
                    let tint = primary.isPaused ? appleOrange.opacity(0.65) : appleOrange

                    HStack(spacing: 14) {
                        Button {
                            vm.triggerElasticNudge(squish: true)
                            vm.triggerHaptic(.alignment)
                            AppleClockMonitor.openClockApp()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(tint.opacity(0.16))
                                    .frame(width: 48, height: 48)
                                Circle()
                                    .stroke(tint.opacity(0.24), lineWidth: 3)
                                    .frame(width: 44, height: 44)
                                Circle()
                                    .trim(from: 0, to: prog)
                                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 44, height: 44)
                                Image(systemName: isFiring ? "alarm.fill" : (primary.isPaused ? "pause.fill" : "timer"))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(tint)
                            }
                        }
                        .buttonStyle(IslandBounceButtonStyle())
                        .help("Open Apple Clock")

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: "clock.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(tint.opacity(0.88))
                                Text("Clock")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.65))
                                if primary.isPaused {
                                    Text("Paused")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(appleOrange.opacity(0.9))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(appleOrange.opacity(0.16), in: Capsule())
                                } else if isFiring {
                                    Text("Done")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(appleOrange, in: Capsule())
                                }
                            }

                            Button {
                                vm.noteUserInteraction()
                                vm.triggerHaptic(.generic)
                                AppleClockMonitor.openClockApp()
                            } label: {
                                HStack(spacing: 4) {
                                    Text("Open Clock")
                                        .font(.system(size: 11, weight: .medium))
                                    Image(systemName: "arrow.up.forward")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .foregroundColor(.white.opacity(0.84))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.11), in: Capsule())
                            }
                            .buttonStyle(IslandBounceButtonStyle())
                        }

                        Spacer(minLength: 6)

                        VStack(alignment: .trailing, spacing: 0) {
                            Text(primary.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(tint)
                                .lineLimit(1)

                            Text(primary.formattedRemaining(at: tl.date))
                                .font(.system(size: primary.remainingTime(at: tl.date) >= 3600 ? 30 : 38, weight: .light, design: .rounded).monospacedDigit())
                                .foregroundColor(tint)
                                .lineLimit(1)
                                .contentTransition(.numericText(countsDown: true))
                        }
                    }
                }
                .padding(.top, 6)

                if !secondaryTimers.isEmpty {
                    Rectangle()
                        .fill(Color.white.opacity(0.10))
                        .frame(height: 0.5)

                    TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                        VStack(spacing: 5) {
                            ForEach(secondaryTimers) { extra in
                                HStack(spacing: 8) {
                                    Image(systemName: extra.isPaused ? "pause.circle.fill" : "timer")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(extra.isPaused ? appleOrange.opacity(0.55) : appleOrange)
                                    Text(extra.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.white.opacity(0.78))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(extra.formattedRemaining(at: tl.date))
                                        .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                                        .foregroundColor(extra.isPaused ? appleOrange.opacity(0.6) : appleOrange)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 14) {
                HStack(spacing: 10) {
                    Button {
                        vm.triggerElasticNudge(squish: true)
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
                        vm.noteUserInteraction()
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

                VStack(alignment: .trailing, spacing: 0) {
                    HStack(spacing: 6) {
                        Button {
                            vm.noteUserInteraction()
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
            .padding(.top, 8)
        }
    }

    // MARK: Expanded — Authentic Apple Clock Dynamic Island Stopwatch

    @ViewBuilder
    private var expandedStopwatchView: some View {
        let appleOrange = Color(red: 1.0, green: 0.62, blue: 0.04)

        if let sw = vm.appleClock.stopwatch {
            let tint = sw.isRunning ? appleOrange : appleOrange.opacity(0.60)

            VStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: sw.isRunning ? 0.05 : 60.0)) { tl in
                    let total = sw.totalElapsed(at: tl.date)
                    let curLap = sw.currentLapElapsed(at: tl.date)

                    VStack(spacing: 10) {
                        HStack(spacing: 14) {
                            Button {
                                vm.triggerElasticNudge(squish: true)
                                vm.triggerHaptic(.alignment)
                                AppleClockMonitor.openClockApp()
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(tint.opacity(0.18))
                                        .frame(width: 48, height: 48)
                                    Circle()
                                        .stroke(tint.opacity(0.35), lineWidth: 1.5)
                                        .frame(width: 46, height: 46)
                                    Image(systemName: "stopwatch.fill")
                                        .font(.system(size: 19, weight: .semibold))
                                        .foregroundColor(tint)
                                }
                            }
                            .buttonStyle(IslandBounceButtonStyle())
                            .help("Open Apple Clock")

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(sw.isRunning ? Color(red: 0.19, green: 0.82, blue: 0.35) : appleOrange.opacity(0.65))
                                        .frame(width: 6, height: 6)
                                    Text(sw.isRunning ? "Running" : "Paused")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.72))
                                }

                                Button {
                                    vm.noteUserInteraction()
                                    vm.triggerHaptic(.generic)
                                    AppleClockMonitor.openClockApp()
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("Open Clock")
                                            .font(.system(size: 11, weight: .medium))
                                        Image(systemName: "arrow.up.forward")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .foregroundColor(.white.opacity(0.84))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.11), in: Capsule())
                                }
                                .buttonStyle(IslandBounceButtonStyle())
                            }

                            Spacer(minLength: 6)

                            VStack(alignment: .trailing, spacing: 1) {
                                Text(sw.laps.isEmpty ? sw.title : "Lap \(sw.currentLapNumber)")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(tint)
                                    .lineLimit(1)

                                Text(AppleClockStopwatch.formatDetailed(total))
                                    .font(.system(size: total >= 3600 ? 27 : 34, weight: .light, design: .rounded).monospacedDigit())
                                    .foregroundColor(sw.isRunning ? .white : .white.opacity(0.65))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.top, 6)

                        if let lastLap = sw.laps.last {
                            Rectangle()
                                .fill(Color.white.opacity(0.10))
                                .frame(height: 0.5)

                            HStack {
                                HStack(spacing: 5) {
                                    Text("Lap \(sw.currentLapNumber)")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(.white.opacity(0.55))
                                    Text(AppleClockStopwatch.formatDetailed(curLap))
                                        .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                                        .foregroundColor(tint)
                                }

                                Spacer()

                                HStack(spacing: 5) {
                                    Text("Last")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundColor(.white.opacity(0.45))
                                    Text(AppleClockStopwatch.formatDetailed(lastLap))
                                        .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                                        .foregroundColor(.white.opacity(0.78))
                                }
                            }
                        }
                    }
                }
            }
        } else {
            expandedIdleHubView
        }
    }

    // MARK: Expanded — Concentric Drop Shelf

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
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(vm.isDragTargeted ? 0.50 : 0.14),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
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
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .onTapGesture { vm.shelf.reveal(item) }
                            .onDrag { NSItemProvider(object: item.url as NSURL) }
                        }
                    }
                }
                .frame(height: 76)

                HStack {
                    Button {
                        vm.noteUserInteraction()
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
                        vm.noteUserInteraction()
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
