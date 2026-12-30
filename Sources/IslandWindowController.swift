import AppKit
import Combine
import SwiftUI

/// Hosting view that passes clicks through transparent regions outside the visible island
/// (and optional detached mitosis pill) and accepts file drags directly onto the MacBook Air notch.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var visibleIslandRectsProvider: (() -> [CGRect])?
    var isRepositionModeProvider: (() -> Bool)?
    var onRepositionDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    private var dragStartMouse: NSPoint?

    @MainActor @preconcurrency required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes([.fileURL])
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let rects = visibleIslandRectsProvider?() else {
            return super.hitTest(point)
        }
        if rects.contains(where: { $0.contains(point) }) {
            if isRepositionModeProvider?() == true {
                return self
            }
            return super.hitTest(point)
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        if isRepositionModeProvider?() == true {
            dragStartMouse = NSEvent.mouseLocation
            NSCursor.closedHand.push()
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isRepositionModeProvider?() == true, let last = dragStartMouse {
            let cur = NSEvent.mouseLocation
            let dx = cur.x - last.x
            let dy = cur.y - last.y
            dragStartMouse = cur
            onRepositionDragDelta?(dx, dy)
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if dragStartMouse != nil {
            dragStartMouse = nil
            NSCursor.pop()
            return
        }
        super.mouseUp(with: event)
    }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else {
            return []
        }
        onDragStateChanged?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragStateChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragStateChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragStateChanged?(false)
        let pb = sender.draggingPasteboard
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            return false
        }
        onFilesDropped?(urls)
        return true
    }
}

final class IslandPanel: NSPanel {
    // Never steal key/focus from Chrome or any foreground app
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class IslandWindowController: NSObject {
    let viewModel = IslandViewModel()
    private var panel: IslandPanel!
    private var hostingView: IslandHostingView<IslandView>!
    private var statusItem: NSStatusItem?
    private lazy var positionSizeController = PositionSizeWindowController(viewModel: viewModel)

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalClickMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var launchAtLoginMenuItem: NSMenuItem?
    private var hoverToOpenMenuItem: NSMenuItem?
    private var hardwareHUDsMenuItem: NSMenuItem?
    private var privacyIndicatorsMenuItem: NSMenuItem?
    private var campoGlowMenuItem: NSMenuItem?
    private var cancellables = Set<AnyCancellable>()

    // Cached hit-test geometry so global 60-120Hz mouse moves reject off-island pointers in nanoseconds
    private var cachedPanelFrame: CGRect = .zero
    private var cachedScreenRects: [CGRect] = []
    private var lastPointerInside = false

    private static let launchAgentLabel = "local.airisland.app"
    private static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    override init() {
        super.init()
        setupPanel()
        setupMenuBarItem()
        installMonitors()
    }

    deinit {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = globalClickMonitor { NSEvent.removeMonitor(m) }
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
    }

    private func setupPanel() {
        let canvas = viewModel.canvasSize
        let frame = panelFrame(for: viewModel.geometry, canvas: canvas)

        let p = IslandPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovable = false
        p.isMovableByWindowBackground = false
        p.hidesOnDeactivate = false
        p.acceptsMouseMovedEvents = true
        // Start completely click-through so transparent canvas NEVER blocks browser clicks below!
        p.ignoresMouseEvents = true

        let rootView = IslandView(vm: viewModel) { [weak self] in
            self?.menuOpenPositionSize()
        }
        let hv = IslandHostingView(rootView: rootView)
        hv.frame = NSRect(origin: .zero, size: canvas)
        hv.wantsLayer = true
        hv.layer?.backgroundColor = NSColor.clear.cgColor

        hv.visibleIslandRectsProvider = { [weak self] in
            guard let self else { return [] }
            return self.visibleIslandRectsInView()
        }
        hv.isRepositionModeProvider = { [weak self] in
            self?.viewModel.isRepositionMode == true
        }
        hv.onRepositionDragDelta = { [weak self] dx, dy in
            guard let self else { return }
            self.viewModel.offsetX += dx
            // Clamp top edge so island can't be dragged off the top of the screen
            self.viewModel.offsetY = min(0, self.viewModel.offsetY + dy)
        }
        hv.onDragStateChanged = { [weak self] active in
            DispatchQueue.main.async {
                self?.viewModel.handleDragHover(active: active)
            }
        }
        hv.onFilesDropped = { [weak self] urls in
            DispatchQueue.main.async {
                guard let self else { return }
                self.viewModel.shelf.add(urls: urls)
                self.viewModel.expand(kind: .shelf, pin: true)
                self.viewModel.triggerHaptic(.alignment)
            }
        }

        p.contentView = hv
        p.orderFrontRegardless()

        self.panel = p
        self.hostingView = hv
        refreshCachedHitRects()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.repositionPanel()
        }

        // Re-sync WindowServer click-through & cached hit-test rects whenever visible silhouette changes
        Publishers.CombineLatest4(
            viewModel.$mode,
            viewModel.$expandedKind,
            viewModel.$isDragTargeted,
            viewModel.$showInlineVolume
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _, _ in
            self?.refreshCachedHitRects()
            self?.syncMousePassthrough()
        }
        .store(in: &cancellables)

        viewModel.objectWillChange
            .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshCachedHitRects()
            }
            .store(in: &cancellables)

        // Keep menu bar checkmark in sync if toggled via right-click context menu
        viewModel.$hoverToExpand
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                self?.hoverToOpenMenuItem?.state = enabled ? .on : .off
            }
            .store(in: &cancellables)

        // Update panel frame live whenever custom position, scale, or reposition mode changes
        Publishers.CombineLatest3(viewModel.$offsetX, viewModel.$offsetY, viewModel.$islandScale)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in
                self?.applyPanelGeometry()
            }
            .store(in: &cancellables)

        viewModel.$isRepositionMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncMousePassthrough()
            }
            .store(in: &cancellables)

        viewModel.$isScrubbing
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncMousePassthrough()
            }
            .store(in: &cancellables)
    }

    private func applyPanelGeometry() {
        let canvas = viewModel.canvasSize
        let frame = panelFrame(for: viewModel.geometry, canvas: canvas)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        if hostingView.frame.size != canvas {
            hostingView.frame = NSRect(origin: .zero, size: canvas)
        }
        refreshCachedHitRects()
        syncMousePassthrough()
    }

    private func refreshCachedHitRects() {
        cachedPanelFrame = panel.frame
        cachedScreenRects = visibleIslandRectsOnScreen()
    }

    private func syncMousePassthrough() {
        let mouse = NSEvent.mouseLocation
        let rects = cachedScreenRects.isEmpty ? visibleIslandRectsOnScreen() : cachedScreenRects
        let inside = rects.contains(where: { $0.contains(mouse) })
        lastPointerInside = inside
        let shouldCapture = inside || viewModel.isDragTargeted || viewModel.isScrubbing
        if panel.ignoresMouseEvents == shouldCapture {
            panel.ignoresMouseEvents = !shouldCapture
        }
    }

    private func panelFrame(for geom: NotchGeometry, canvas: CGSize) -> CGRect {
        let x = round(geom.notchRect.midX - canvas.width / 2 + viewModel.offsetX)
        let y = round(geom.screenFrame.maxY - canvas.height + viewModel.offsetY)
        return CGRect(x: x, y: y, width: canvas.width, height: canvas.height)
    }

    func repositionPanel() {
        viewModel.updateGeometry()
        applyPanelGeometry()
    }

    /// Returns exact active visible rects (scaled cleanly from top-center) in hostingView coordinates.
    private func visibleIslandRectsInView() -> [CGRect] {
        let canvas = viewModel.canvasSize
        let scale = viewModel.islandScale
        let sz = viewModel.currentSize
        let scaledW = sz.width * scale
        let scaledH = sz.height * scale
        let x = (canvas.width - scaledW) / 2
        let y = canvas.height - scaledH

        var rects = [CGRect(x: x, y: y, width: scaledW, height: scaledH)]

        if viewModel.showsMitosisAdjunct {
            let d = IslandViewModel.adjunctPillDiameter * scale
            let gap = IslandViewModel.adjunctGap * scale
            let ax = canvas.width / 2 + scaledW / 2 + gap
            let ay = canvas.height - d
            rects.append(CGRect(x: ax, y: ay, width: d, height: d))
        }
        return rects
    }

    private func visibleIslandRectsOnScreen() -> [CGRect] {
        let origin = panel.frame.origin
        return visibleIslandRectsInView().map { r in
            CGRect(x: origin.x + r.minX, y: origin.y + r.minY, width: r.width, height: r.height)
        }
    }

    private func installMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.handlePointerMove(event: event)
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.handlePointerMove(event: event)
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.viewModel.mode == .expanded else { return }
            let loc = NSEvent.mouseLocation
            // Only collapse on clicks clearly outside the expanded island (never on rapid button clicks inside it)
            let expandedBounds = self.visibleIslandRectsOnScreen().map { $0.insetBy(dx: -8, dy: -8) }
            if !expandedBounds.contains(where: { $0.contains(loc) }) {
                self.viewModel.collapse(force: true)
            }
        }
    }

    private func handlePointerMove(event: NSEvent) {
        let mouse = NSEvent.mouseLocation

        // Ultra-fast O(1) reject when pointer is anywhere outside the panel's bounding box
        if !cachedPanelFrame.contains(mouse) && !lastPointerInside && !viewModel.isDragTargeted && !viewModel.isScrubbing {
            return
        }

        let rects = cachedScreenRects.isEmpty ? visibleIslandRectsOnScreen() : cachedScreenRects
        let inside = rects.contains(where: { $0.contains(mouse) })
        lastPointerInside = inside

        // Dynamically toggle WindowServer-level click-through:
        // ONLY capture mouse events while the pointer is actually inside the visible island silhouette
        // (or while a real NSDraggingDestination file drag is targeting the notch).
        let shouldCapture = inside || viewModel.isDragTargeted || viewModel.isScrubbing
        if panel.ignoresMouseEvents == shouldCapture {
            panel.ignoresMouseEvents = !shouldCapture
        }

        if inside != viewModel.isHovering {
            viewModel.setHovering(inside)
        }
    }

    // MARK: - Subtle Menu Bar Control

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "capsule.tophalf.filled", accessibilityDescription: "AirIsland")
            img?.isTemplate = true
            button.image = img
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Toggle Dynamic Island", action: #selector(menuToggle), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Start 5m Timer", action: #selector(menuTimer5), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Start 25m Focus", action: #selector(menuTimer25), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Apple Clock", action: #selector(menuOpenClock), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Drop Shelf", action: #selector(menuOpenShelf), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Preview Charging Pill", action: #selector(menuPreviewCharging), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Preview Audio Output Pill", action: #selector(menuPreviewAudio), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Preview Focus Pill", action: #selector(menuPreviewFocus), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Preview Brightness HUD", action: #selector(menuPreviewBrightness), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Position & Size…", action: #selector(menuOpenPositionSize), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Reset to Default", action: #selector(menuResetToDefault), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        let hoverItem = NSMenuItem(title: "Hover to Open Island", action: #selector(menuToggleHoverToOpen), keyEquivalent: "")
        hoverItem.state = viewModel.hoverToExpand ? .on : .off
        menu.addItem(hoverItem)
        self.hoverToOpenMenuItem = hoverItem

        let hudItem = NSMenuItem(title: "Hardware HUDs (Volume / Brightness / Focus)", action: #selector(menuToggleHardwareHUDs), keyEquivalent: "")
        hudItem.state = viewModel.showVolumeHUD ? .on : .off
        menu.addItem(hudItem)
        self.hardwareHUDsMenuItem = hudItem

        let privItem = NSMenuItem(title: "Camera / Mic & Call Indicators", action: #selector(menuTogglePrivacyIndicators), keyEquivalent: "")
        privItem.state = viewModel.showPrivacyIndicators ? .on : .off
        menu.addItem(privItem)
        self.privacyIndicatorsMenuItem = privItem

        let campoItem = NSMenuItem(title: "Siri & Spotlight Glow", action: #selector(menuToggleCampoGlow), keyEquivalent: "")
        campoItem.state = viewModel.showCampoGlow ? .on : .off
        menu.addItem(campoItem)
        self.campoGlowMenuItem = campoItem

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(menuToggleLaunchAtLogin), keyEquivalent: "")
        loginItem.state = isLaunchAtLoginEnabled() ? .on : .off
        menu.addItem(loginItem)
        self.launchAtLoginMenuItem = loginItem
        menu.addItem(NSMenuItem(title: "Re-center on Notch", action: #selector(menuRecenter), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Quit AirIsland", action: #selector(menuQuit), keyEquivalent: "q"))

        for mi in menu.items { mi.target = self }
        item.menu = menu
        self.statusItem = item
    }

    private func isLaunchAtLoginEnabled() -> Bool {
        FileManager.default.fileExists(atPath: Self.launchAgentURL.path)
    }

    private func setLaunchAtLogin(enabled: Bool) {
        let url = Self.launchAgentURL
        if enabled {
            guard let execPath = Bundle.main.executablePath else { return }
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "Label": Self.launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive"
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: url, options: .atomic)
            }
        } else {
            try? FileManager.default.removeItem(at: url)
        }
        launchAtLoginMenuItem?.state = isLaunchAtLoginEnabled() ? .on : .off
    }

    @objc private func menuOpenClock() {
        AppleClockMonitor.openClockApp()
    }

    @objc private func menuOpenPositionSize() {
        positionSizeController.show()
    }

    @objc private func menuResetToDefault() {
        viewModel.resetPositionAndSize()
        repositionPanel()
    }

    @objc private func menuToggleHoverToOpen() {
        viewModel.hoverToExpand.toggle()
        hoverToOpenMenuItem?.state = viewModel.hoverToExpand ? .on : .off
    }

    @objc private func menuToggleHardwareHUDs() {
        viewModel.showVolumeHUD.toggle()
        hardwareHUDsMenuItem?.state = viewModel.showVolumeHUD ? .on : .off
    }

    @objc private func menuTogglePrivacyIndicators() {
        viewModel.showPrivacyIndicators.toggle()
        privacyIndicatorsMenuItem?.state = viewModel.showPrivacyIndicators ? .on : .off
        viewModel.reconcileRestingMode()
    }

    @objc private func menuToggleCampoGlow() {
        viewModel.showCampoGlow.toggle()
        campoGlowMenuItem?.state = viewModel.showCampoGlow ? .on : .off
    }

    @objc private func menuPreviewFocus() {
        viewModel.presentAlert(.focus(true, "Do Not Disturb"), duration: 2.6)
    }

    @objc private func menuPreviewBrightness() {
        viewModel.presentAlert(.brightness(viewModel.hardwareHUD.displayBrightness), duration: 2.0)
    }

    @objc private func menuToggleLaunchAtLogin() {
        setLaunchAtLogin(enabled: !isLaunchAtLoginEnabled())
    }

    @objc private func menuToggle() { viewModel.toggleExpanded() }
    @objc private func menuTimer5() { viewModel.timer.start(minutes: 5, label: "Timer"); viewModel.reconcileRestingMode() }
    @objc private func menuTimer25() { viewModel.timer.start(minutes: 25, label: "Focus"); viewModel.reconcileRestingMode() }
    @objc private func menuOpenShelf() { viewModel.expand(kind: .shelf, pin: true) }
    @objc private func menuPreviewCharging() {
        viewModel.collapse(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.viewModel.presentAlert(.charging(self.viewModel.battery.status.percentage, true), duration: 2.6)
        }
    }
    @objc private func menuPreviewAudio() {
        viewModel.collapse(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.viewModel.presentAlert(.audioDevice(self.viewModel.audio.outputDeviceName, self.viewModel.audio.outputSymbolName), duration: 2.6)
        }
    }
    @objc private func menuRecenter() { repositionPanel() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
