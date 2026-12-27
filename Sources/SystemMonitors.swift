import AppKit
import AudioToolbox
import Combine
import CoreAudio
import Foundation
import IOKit.ps

// MARK: - Battery Monitor (IOKit Power Sources)

struct BatteryStatus: Equatable {
    var percentage: Int = 100
    var isCharging: Bool = false
    var isPluggedIn: Bool = false
    var isLow: Bool { percentage <= 20 && !isPluggedIn }
}

final class BatteryMonitor: ObservableObject {
    @Published var status = BatteryStatus()
    var onPowerStateChange: ((BatteryStatus) -> Void)?

    private var runLoopSource: CFRunLoopSource?
    private var didInitialize = false

    init() {
        refresh(notify: false)
        didInitialize = true

        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async {
                monitor.refresh(notify: true)
            }
        }, context)?.takeRetainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    deinit {
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
    }

    func refresh(notify: Bool) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let current = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 100
            let maxCap = max(1, desc[kIOPSMaxCapacityKey as String] as? Int ?? 100)
            let pct = Int(round(Double(current) / Double(maxCap) * 100.0))
            let powerSource = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
            let isPlugged = (powerSource == kIOPSACPowerValue as String)
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false

            let next = BatteryStatus(percentage: pct, isCharging: isCharging, isPluggedIn: isPlugged)
            let pluggedChanged = (next.isPluggedIn != status.isPluggedIn)
            let crossedLow = (!status.isLow && next.isLow)

            status = next
            if notify && didInitialize && (pluggedChanged || crossedLow) {
                onPowerStateChange?(next)
            }
            break
        }
    }
}

// MARK: - CoreAudio Output Device & Volume Monitor

final class AudioMonitor: ObservableObject {
    @Published var outputDeviceName: String = "MacBook Air Speakers"
    @Published var volume: Float = 0.5
    @Published var isMuted: Bool = false

    var onOutputDeviceChanged: ((String) -> Void)?
    var onVolumeChanged: ((Float, Bool) -> Void)?

    private var currentDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var volumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var muteListenerBlock: AudioObjectPropertyListenerBlock?
    private var suppressNextVolumeCallback = false

    var outputSymbolName: String {
        let lower = outputDeviceName.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("headphone") || lower.contains("beats") || lower.contains("sony") || lower.contains("bose") {
            return "headphones"
        }
        if lower.contains("homepod") { return "homepod.fill" }
        if lower.contains("hdmi") || lower.contains("display") || lower.contains("studio") {
            return "display"
        }
        return "laptopcomputer"
    }

    init() {
        updateDefaultDevice(notify: false)
        installDefaultDeviceListener()
    }

    deinit {
        removeDeviceListeners(for: currentDeviceID)
        if let block = defaultDeviceListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
        }
    }

    private func installDefaultDeviceListener() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.updateDefaultDevice(notify: true)
        }
        defaultDeviceListenerBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
    }

    private func updateDefaultDevice(notify: Bool) {
        var deviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        guard err == noErr, deviceID != kAudioObjectUnknown else { return }

        let prevID = currentDeviceID
        if prevID != deviceID {
            removeDeviceListeners(for: prevID)
            currentDeviceID = deviceID
            installDeviceListeners(for: deviceID)
        }

        let name = fetchDeviceName(deviceID) ?? "Speakers"
        let changed = (name != outputDeviceName)
        outputDeviceName = name
        refreshVolume(notify: false)

        if notify && changed {
            onOutputDeviceChanged?(name)
        }
    }

    private func fetchDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfName)
        guard status == noErr, let str = cfName?.takeRetainedValue() else { return nil }
        return str as String
    }

    private func installDeviceListeners(for deviceID: AudioDeviceID) {
        guard deviceID != kAudioObjectUnknown else { return }
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let vBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshVolume(notify: true)
        }
        volumeListenerBlock = vBlock
        AudioObjectAddPropertyListenerBlock(deviceID, &volAddr, DispatchQueue.main, vBlock)

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let mBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshVolume(notify: true)
        }
        muteListenerBlock = mBlock
        AudioObjectAddPropertyListenerBlock(deviceID, &muteAddr, DispatchQueue.main, mBlock)
    }

    private func removeDeviceListeners(for deviceID: AudioDeviceID) {
        guard deviceID != kAudioObjectUnknown else { return }
        if let vBlock = volumeListenerBlock {
            var volAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &volAddr, DispatchQueue.main, vBlock)
        }
        if let mBlock = muteListenerBlock {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &muteAddr, DispatchQueue.main, mBlock)
        }
    }

    private func refreshVolume(notify: Bool) {
        guard currentDeviceID != kAudioObjectUnknown else { return }
        var vol: Float32 = volume
        var size = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(currentDeviceID, &volAddr) {
            AudioObjectGetPropertyData(currentDeviceID, &volAddr, 0, nil, &size, &vol)
        }

        var mutedVal: UInt32 = isMuted ? 1 : 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(currentDeviceID, &muteAddr) {
            AudioObjectGetPropertyData(currentDeviceID, &muteAddr, 0, nil, &muteSize, &mutedVal)
        }

        let changed = abs(vol - volume) > 0.005 || (mutedVal != 0) != isMuted
        volume = min(1, max(0, vol))
        isMuted = (mutedVal != 0)

        if suppressNextVolumeCallback {
            suppressNextVolumeCallback = false
            return
        }
        if notify && changed {
            onVolumeChanged?(volume, isMuted)
        }
    }

    func setVolume(_ newValue: Float) {
        guard currentDeviceID != kAudioObjectUnknown else { return }
        let clamped = min(1, max(0, newValue))
        volume = clamped
        isMuted = clamped <= 0.001
        suppressNextVolumeCallback = true

        var vol: Float32 = clamped
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(currentDeviceID, &volAddr) {
            AudioObjectSetPropertyData(currentDeviceID, &volAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol)
        }
        var mutedVal: UInt32 = isMuted ? 1 : 0
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(currentDeviceID, &muteAddr) {
            AudioObjectSetPropertyData(currentDeviceID, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &mutedVal)
        }
    }
}

// MARK: - Live Activity Timer Manager

final class LiveTimerManager: ObservableObject {
    @Published var totalSeconds: Int = 0
    @Published var remainingSeconds: Int = 0
    @Published var isRunning: Bool = false
    @Published var isPaused: Bool = false
    @Published var label: String = "Timer"

    var onTimerFinished: ((String) -> Void)?
    private var tickTimer: Timer?

    var isActive: Bool { isRunning || isPaused }

    var progress: Double {
        guard totalSeconds > 0 else { return 0 }
        return Double(remainingSeconds) / Double(totalSeconds)
    }

    var formattedRemaining: String {
        let mins = remainingSeconds / 60
        let secs = remainingSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    func start(minutes: Int, label: String = "Timer") {
        stop()
        self.label = label
        self.totalSeconds = max(1, minutes * 60)
        self.remainingSeconds = self.totalSeconds
        self.isRunning = true
        self.isPaused = false
        scheduleTick()
    }

    func togglePause() {
        guard isActive else { return }
        if isRunning {
            tickTimer?.invalidate()
            tickTimer = nil
            isRunning = false
            isPaused = true
        } else {
            isRunning = true
            isPaused = false
            scheduleTick()
        }
    }

    func addMinute() {
        guard isActive else { return }
        totalSeconds += 60
        remainingSeconds += 60
    }

    func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
        isRunning = false
        isPaused = false
        remainingSeconds = 0
        totalSeconds = 0
    }

    private func scheduleTick() {
        tickTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.isRunning else { return }
            if self.remainingSeconds > 1 {
                self.remainingSeconds -= 1
            } else {
                let finishedLabel = self.label
                self.stop()
                NSSound(named: "Glass")?.play()
                self.onTimerFinished?(finishedLabel)
            }
        }
        t.tolerance = 0.15
        tickTimer = t
    }
}

// MARK: - Drop Shelf Manager

struct ShelfItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let name: String
    let icon: NSImage

    init(url: URL) {
        self.url = url
        self.name = url.lastPathComponent
        let img = NSWorkspace.shared.icon(forFile: url.path)
        img.size = NSSize(width: 32, height: 32)
        self.icon = img
    }

    static func == (lhs: ShelfItem, rhs: ShelfItem) -> Bool {
        lhs.id == rhs.id && lhs.url == rhs.url
    }
}

final class ShelfManager: ObservableObject {
    @Published var items: [ShelfItem] = []

    func add(urls: [URL]) {
        for url in urls {
            if !items.contains(where: { $0.url == url }) {
                items.append(ShelfItem(url: url))
            }
        }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
    }

    func clear() {
        items.removeAll()
    }

    func airDropAll(from view: NSView?) {
        guard !items.isEmpty else { return }
        let urls = items.map { $0.url }
        if let service = NSSharingService(named: .sendViaAirDrop) {
            service.perform(withItems: urls)
        }
    }

    func reveal(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }
}
