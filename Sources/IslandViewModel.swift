import AppKit
import Combine
import Foundation
import SwiftUI

enum IslandMode: Equatable {
    case idle
    case compact
    case alert
    case expanded
}

enum ExpandedViewKind: Equatable {
    case media
    case timer
    case stopwatch
    case avCall
    case shelf
}

enum CompactActivityKind: Equatable {
    case none
    case media
    case timer
    case stopwatch
    case avCall
    case download
    case shelf
}

struct TransientAlert: Equatable {
    enum Kind: Equatable {
        case charging(Int, Bool)
        case audioDevice(String, String)
        case accessory(String, String, Int?)
        case volume(Float, Bool)
        case brightness(Float)
        case keyboardBrightness(Float)
        case capsLock(Bool)
        case focus(Bool, String)
        case downloadDone(String, URL)
        case timerDone(String)
        case info(String, String, Color)
    }
    let id = UUID()
    let kind: Kind
}

/// CenterHUD state machine calibrated to Apple's exact MenuBarAgent constants:
/// - `408 pt` expanded width, `37 pt` compact height, `39 pt` alert height, `44 pt` expanded corners
/// - `dampingRatio = 0.694` jelly overshoot on expand & elastic nudge on media transport taps
/// - Authentic Apple click-to-expand with subtle magnetic hover swell (hover-to-expand optional in menu)
final class IslandViewModel: ObservableObject {
    @Published var geometry: NotchGeometry
    @Published var mode: IslandMode = .idle
    @Published var expandedKind: ExpandedViewKind = .media
    @Published var showInlineVolume: Bool = false
    @Published var activeAlert: TransientAlert?
    @Published var isHovering: Bool = false
    @Published var isPressed: Bool = false
    @Published var isDragTargeted: Bool = false
    @Published var isScrubbing: Bool = false
    @Published var artworkAccent: Color = ArtworkColorExtractor.defaultAccent

    // Elastic jelly feedback when tapping Skip / Play-Pause (iPhone 16 Pro signature feel!)
    @Published var elasticOffsetX: CGFloat = 0
    @Published var elasticScaleX: CGFloat = 1.0
    @Published var elasticScaleY: CGFloat = 1.0

    // Preferences persisted across launches (configured in menu bar / right-click)
    @Published var hoverToExpand: Bool {
        didSet { UserDefaults.standard.set(hoverToExpand, forKey: "AirIsland.hoverToExpand") }
    }
    @Published var showVolumeHUD: Bool {
        didSet { UserDefaults.standard.set(showVolumeHUD, forKey: "AirIsland.showVolumeHUD") }
    }
    @Published var showPrivacyIndicators: Bool {
        didSet { UserDefaults.standard.set(showPrivacyIndicators, forKey: "AirIsland.showPrivacyIndicators") }
    }
    @Published var showCampoGlow: Bool {
        didSet { UserDefaults.standard.set(showCampoGlow, forKey: "AirIsland.showCampoGlow") }
    }
    @Published var enableHaptics: Bool {
        didSet { UserDefaults.standard.set(enableHaptics, forKey: "AirIsland.enableHaptics") }
    }

    // Custom position & scale persisted across launches
    @Published var offsetX: CGFloat {
        didSet { UserDefaults.standard.set(Double(offsetX), forKey: "AirIsland.offsetX") }
    }
    @Published var offsetY: CGFloat {
        didSet { UserDefaults.standard.set(Double(offsetY), forKey: "AirIsland.offsetY") }
    }
    @Published var islandScale: CGFloat {
        didSet { UserDefaults.standard.set(Double(islandScale), forKey: "AirIsland.islandScale") }
    }
    @Published var isRepositionMode: Bool = false

    /// Automatically switches from notch-fused silhouette to floating rounded pill when moved away from the notch.
    var isFloatingDetached: Bool {
        abs(offsetX) > 4 || offsetY < -3
    }

    // Subsystems
    let media = MediaMonitor()
    let battery = BatteryMonitor()
    let audio = AudioMonitor()
    let timer = LiveTimerManager()
    let appleClock = AppleClockMonitor()
    let avPrivacy = AVPrivacyMonitor()
    let hardwareHUD = HardwareHUDMonitor()
    let downloads = DownloadsMonitor()
    let campo = CampoMonitor()
    let shelf = ShelfManager()

    private var cancellables = Set<AnyCancellable>()
    private var alertDismissWork: DispatchWorkItem?
    private var hoverExpandWork: DispatchWorkItem?
    private var hoverCollapseWork: DispatchWorkItem?
    private var isPinnedExpanded = false
    private var lastArtworkID: ObjectIdentifier?
    private var lastInteractionDate: Date = .distantPast

    // Extracted directly from macOS 27.3.1 MenuBarAgent (`0x1005fee00..0x1005feef0`)
    static let expandedWidth: CGFloat = 414
    static let idleExpandedWidth: CGFloat = 372
    static let compactHeight: CGFloat = 37
    static let alertHeight: CGFloat = 39
    static let adjunctPillDiameter: CGFloat = 37
    static let adjunctGap: CGFloat = 8

    var hasAnyTimer: Bool {
        appleClock.hasActiveTimer || timer.isActive
    }

    var hasActiveStopwatch: Bool {
        appleClock.hasActiveStopwatch
    }

    var hasActiveAVActivity: Bool {
        showPrivacyIndicators && avPrivacy.hasAnyPrivacyActivity
    }

    var hasActiveDownload: Bool {
        downloads.activeDownload != nil
    }

    var primaryCompactActivity: CompactActivityKind {
        if hasActiveAVActivity && (avPrivacy.isScreenRecording || avPrivacy.isInCallOrMeeting) { return .avCall }
        if media.track.isPlaying { return .media }
        if appleClock.primaryTimer?.isFiring() == true { return .timer }
        if appleClock.primaryTimer?.isRunning == true || timer.isRunning { return .timer }
        if appleClock.stopwatch?.isRunning == true { return .stopwatch }
        if hasActiveDownload { return .download }
        if hasActiveAVActivity { return .avCall }
        if hasAnyTimer { return .timer }
        if hasActiveStopwatch { return .stopwatch }
        if !shelf.items.isEmpty { return .shelf }
        return .none
    }

    /// Secondary live activity shown in the detached circular Mitosis pill beside the island.
    var mitosisAdjunctKind: CompactActivityKind? {
        switch primaryCompactActivity {
        case .avCall:
            if media.track.isPlaying { return .media }
            if hasAnyTimer { return .timer }
            if hasActiveStopwatch { return .stopwatch }
            if hasActiveDownload { return .download }
            if !shelf.items.isEmpty { return .shelf }
            return nil
        case .media:
            if hasActiveAVActivity { return .avCall }
            if appleClock.primaryTimer?.isRunning == true || timer.isRunning { return .timer }
            if appleClock.stopwatch?.isRunning == true { return .stopwatch }
            if hasActiveDownload { return .download }
            if hasAnyTimer { return .timer }
            if hasActiveStopwatch { return .stopwatch }
            if !shelf.items.isEmpty { return .shelf }
            return nil
        case .timer:
            if hasActiveAVActivity { return .avCall }
            if hasActiveStopwatch { return .stopwatch }
            if hasActiveDownload { return .download }
            if !shelf.items.isEmpty { return .shelf }
            return nil
        case .stopwatch:
            if hasActiveAVActivity { return .avCall }
            if hasAnyTimer { return .timer }
            if hasActiveDownload { return .download }
            if !shelf.items.isEmpty { return .shelf }
            return nil
        case .download:
            if hasActiveAVActivity { return .avCall }
            if hasAnyTimer { return .timer }
            if hasActiveStopwatch { return .stopwatch }
            return nil
        default:
            return nil
        }
    }

    var hasCompactActivity: Bool {
        primaryCompactActivity != .none
    }

    /// Apple CenterHUDAdjunctMitosis: detached circular pill when two live activities coexist.
    var showsMitosisAdjunct: Bool {
        mode == .compact && mitosisAdjunctKind != nil
    }

    var expandedSize: CGSize {
        switch expandedKind {
        case .media:
            if media.track.isEmpty {
                return CGSize(width: 392, height: 198)
            }
            return CGSize(width: Self.expandedWidth, height: showInlineVolume ? 214 : 190)
        case .timer:
            let extraTimers = max(0, min(2, appleClock.activeTimers.count - 1))
            if extraTimers > 0 {
                return CGSize(width: 404, height: 144 + CGFloat(extraTimers) * 32)
            }
            return CGSize(width: 398, height: 138)
        case .stopwatch:
            let hasLaps = !(appleClock.stopwatch?.laps.isEmpty ?? true)
            return CGSize(width: 398, height: hasLaps ? 174 : 138)
        case .avCall:
            return CGSize(width: 400, height: 148)
        case .shelf:
            return CGSize(width: 392, height: shelf.items.isEmpty ? 148 : 168)
        }
    }

    /// Current rendered width & height of the primary black Dynamic Island shell.
    var currentSize: CGSize {
        let baseW = geometry.notchWidth
        let baseH = geometry.notchHeight
        let hoverW: CGFloat = (isHovering && mode != .expanded) ? 14 : 0
        let hoverH: CGFloat = (isHovering && mode != .expanded) ? 2.5 : 0

        switch mode {
        case .idle:
            return CGSize(width: baseW + hoverW, height: baseH + hoverH)
        case .compact:
            let extra: CGFloat
            switch primaryCompactActivity {
            case .stopwatch:
                extra = 146
            case .avCall:
                extra = 138
            case .download:
                extra = 144
            case .timer:
                let longTimer = (appleClock.primaryTimer?.remainingTime() ?? Double(timer.remainingSeconds)) >= 3600
                extra = longTimer ? 146 : 128
            default:
                extra = 112
            }
            return CGSize(
                width: max(baseW + extra, 296) + hoverW,
                height: max(baseH + 3.5, Self.compactHeight) + hoverH
            )
        case .alert:
            return CGSize(
                width: max(baseW + 178, 366),
                height: max(baseH + 5.5, Self.alertHeight)
            )
        case .expanded:
            return expandedSize
        }
    }

    var canvasSize: CGSize {
        let s = max(1.0, islandScale)
        return CGSize(width: ceil(520 * s), height: ceil(270 * s))
    }

    init() {
        let ud = UserDefaults.standard
        self.hoverToExpand = ud.object(forKey: "AirIsland.hoverToExpand") as? Bool ?? false
        self.showVolumeHUD = ud.object(forKey: "AirIsland.showVolumeHUD") as? Bool ?? true
        self.showPrivacyIndicators = ud.object(forKey: "AirIsland.showPrivacyIndicators") as? Bool ?? true
        self.showCampoGlow = ud.object(forKey: "AirIsland.showCampoGlow") as? Bool ?? true
        self.enableHaptics = ud.object(forKey: "AirIsland.enableHaptics") as? Bool ?? true
        self.offsetX = CGFloat(ud.double(forKey: "AirIsland.offsetX"))
        self.offsetY = CGFloat(ud.double(forKey: "AirIsland.offsetY"))
        let savedScale = ud.object(forKey: "AirIsland.islandScale") as? Double ?? 1.0
        self.islandScale = CGFloat(min(1.40, max(0.75, savedScale)))
        self.geometry = NotchGeometry.detect()
        wireMonitors()
    }

    func resetPositionAndSize() {
        withAnimation(CenterHUDSpring.expand) {
            offsetX = 0
            offsetY = 0
            islandScale = 1.0
            isRepositionMode = false
        }
    }

    private func wireMonitors() {
        media.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            DispatchQueue.main.async {
                self.updateArtworkAccentIfNeeded()
                self.reconcileRestingMode()
            }
        }.store(in: &cancellables)

        timer.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.reconcileRestingMode()
        }.store(in: &cancellables)

        appleClock.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            DispatchQueue.main.async {
                if self.mode == .expanded {
                    if self.expandedKind == .timer && !self.hasAnyTimer {
                        self.expandedKind = self.preferredExpandedKind()
                    } else if self.expandedKind == .stopwatch && !self.hasActiveStopwatch {
                        self.expandedKind = self.preferredExpandedKind()
                    }
                }
                self.reconcileRestingMode()
            }
        }.store(in: &cancellables)

        battery.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        audio.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        shelf.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.reconcileRestingMode()
        }.store(in: &cancellables)

        avPrivacy.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            DispatchQueue.main.async {
                if self.mode == .expanded && self.expandedKind == .avCall && !self.hasActiveAVActivity {
                    self.expandedKind = self.preferredExpandedKind()
                }
                self.reconcileRestingMode()
            }
        }.store(in: &cancellables)

        hardwareHUD.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        downloads.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            DispatchQueue.main.async {
                self?.reconcileRestingMode()
            }
        }.store(in: &cancellables)

        campo.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        battery.onPowerStateChange = { [weak self] st in
            self?.presentAlert(.charging(st.percentage, st.isPluggedIn), duration: 2.6)
        }

        audio.onOutputDeviceChanged = { [weak self] name in
            guard let self else { return }
            let batt = self.hardwareHUD.lookupBatteryPercent(forDeviceName: name)
            self.presentAlert(.accessory(name, self.audio.outputSymbolName, batt), duration: 2.8)
        }

        audio.onVolumeChanged = { [weak self] level, muted in
            guard let self, self.showVolumeHUD, self.mode != .expanded else { return }
            self.presentAlert(.volume(level, muted), duration: 1.65)
        }

        hardwareHUD.onBrightnessChanged = { [weak self] level in
            guard let self, self.showVolumeHUD, self.mode != .expanded else { return }
            self.presentAlert(.brightness(level), duration: 1.65)
        }

        hardwareHUD.onKeyboardBrightnessChanged = { [weak self] level in
            guard let self, self.showVolumeHUD, self.mode != .expanded else { return }
            self.presentAlert(.keyboardBrightness(level), duration: 1.65)
        }

        hardwareHUD.onCapsLockChanged = { [weak self] on in
            guard let self, self.showVolumeHUD, self.mode != .expanded else { return }
            self.presentAlert(.capsLock(on), duration: 1.35)
        }

        hardwareHUD.onFocusChanged = { [weak self] enabled, name in
            guard let self, self.showVolumeHUD else { return }
            self.presentAlert(.focus(enabled, name), duration: 2.6)
        }

        downloads.onDownloadCompleted = { [weak self] dl in
            self?.presentAlert(.downloadDone(dl.displayName, dl.url), duration: 3.4)
        }

        timer.onTimerFinished = { [weak self] label in
            self?.presentAlert(.timerDone(label), duration: 4.5)
        }

        appleClock.onTimerFinished = { [weak self] label in
            self?.presentAlert(.timerDone(label), duration: 5.0)
        }
    }

    private func updateArtworkAccentIfNeeded() {
        if let img = media.track.artwork {
            let oid = ObjectIdentifier(img)
            if oid != lastArtworkID {
                lastArtworkID = oid
                let extracted = ArtworkColorExtractor.dominantAccent(from: img)
                withAnimation(.easeInOut(duration: 0.45)) {
                    artworkAccent = extracted
                }
            }
        } else if lastArtworkID != nil {
            lastArtworkID = nil
            withAnimation(.easeInOut(duration: 0.45)) {
                artworkAccent = ArtworkColorExtractor.defaultAccent
            }
        }
    }

    func updateGeometry() {
        let updated = NotchGeometry.detect()
        if updated != geometry {
            geometry = updated
        }
    }

    func triggerHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        guard enableHaptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Signature iPhone 16 Pro / CenterHUD elastic jelly nudge on media transport interactions.
    func triggerElasticNudge(directionX: CGFloat = 0, squish: Bool = false) {
        noteUserInteraction()
        withAnimation(.spring(response: 0.16, dampingFraction: 0.65)) {
            elasticOffsetX = directionX
            elasticScaleX = squish ? 0.985 : (directionX != 0 ? 1.022 : 1.0)
            elasticScaleY = squish ? 0.975 : 1.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { [weak self] in
            withAnimation(CenterHUDSpring.nudge) {
                self?.elasticOffsetX = 0
                self?.elasticScaleX = 1.0
                self?.elasticScaleY = 1.0
            }
        }
    }

    func presentAlert(_ kind: TransientAlert.Kind, duration: TimeInterval = 2.4) {
        alertDismissWork?.cancel()
        activeAlert = TransientAlert(kind: kind)

        if mode != .expanded {
            withAnimation(CenterHUDSpring.expand) {
                mode = .alert
            }
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(CenterHUDSpring.collapse) {
                self.activeAlert = nil
            }
            if self.mode == .alert {
                self.reconcileRestingMode()
            }
        }
        alertDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func reconcileRestingMode() {
        guard mode != .expanded, activeAlert == nil else { return }
        let target: IslandMode = hasCompactActivity ? .compact : .idle
        if mode != target {
            withAnimation(target == .compact ? CenterHUDSpring.expand : CenterHUDSpring.collapse) {
                mode = target
            }
        }
    }

    private func preferredExpandedKind() -> ExpandedViewKind {
        if isDragTargeted { return .shelf }
        if hasActiveAVActivity && (avPrivacy.isScreenRecording || avPrivacy.isInCallOrMeeting) { return .avCall }
        if !media.track.isEmpty && media.track.isPlaying { return .media }
        if appleClock.primaryTimer?.isFiring() == true { return .timer }
        if appleClock.primaryTimer?.isRunning == true || timer.isRunning { return .timer }
        if appleClock.stopwatch?.isRunning == true { return .stopwatch }
        if hasActiveAVActivity { return .avCall }
        if hasAnyTimer { return .timer }
        if hasActiveStopwatch { return .stopwatch }
        return .media
    }

    func expand(kind: ExpandedViewKind? = nil, pin: Bool = false) {
        hoverExpandWork?.cancel()
        hoverCollapseWork?.cancel()
        expandedKind = kind ?? preferredExpandedKind()
        if pin { isPinnedExpanded = true }
        if mode != .expanded {
            triggerHaptic(.alignment)
            withAnimation(CenterHUDSpring.expand) {
                mode = .expanded
            }
        }
    }

    func noteUserInteraction() {
        lastInteractionDate = Date()
        hoverCollapseWork?.cancel()
    }

    func collapse(force: Bool = false) {
        if isScrubbing { return }
        if !force && Date().timeIntervalSince(lastInteractionDate) < 0.9 { return }
        hoverExpandWork?.cancel()
        hoverCollapseWork?.cancel()
        if isPinnedExpanded && !force { return }
        isPinnedExpanded = false
        showInlineVolume = false
        let target: IslandMode = activeAlert != nil ? .alert : (hasCompactActivity ? .compact : .idle)
        if mode != target {
            withAnimation(CenterHUDSpring.collapse) {
                mode = target
            }
        }
    }

    func toggleExpanded() {
        if mode == .expanded {
            collapse(force: true)
        } else {
            expand(pin: true)
        }
    }

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        withAnimation(CenterHUDSpring.hover) {
            isHovering = hovering
        }

        if hovering {
            hoverCollapseWork?.cancel()
            // Only auto-expand on hover if user opted in AND (a live activity is active or they enabled it)
            if hoverToExpand && mode != .expanded {
                hoverExpandWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isHovering else { return }
                    self.expand(pin: false)
                }
                hoverExpandWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
            }
        } else {
            hoverExpandWork?.cancel()
            if mode == .expanded && !isPinnedExpanded && !isDragTargeted && !isScrubbing {
                hoverCollapseWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.isHovering, !self.isDragTargeted, !self.isScrubbing else { return }
                    self.collapse(force: false)
                }
                hoverCollapseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
            }
        }
    }

    func handleDragHover(active: Bool) {
        isDragTargeted = active
        if active {
            expand(kind: .shelf, pin: false)
        } else if !isHovering && !isPinnedExpanded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { [weak self] in
                guard let self, !self.isDragTargeted, !self.isHovering else { return }
                self.collapse(force: false)
            }
        }
    }
}
