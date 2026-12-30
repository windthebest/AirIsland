import AppKit
import Combine
import CoreGraphics
import Foundation
import IOKit

struct ConnectedAccessory: Equatable {
    let name: String
    let batteryPercent: Int?
    let symbolName: String
}

/// Event-driven Hardware System HUD monitor mirroring MacBook Pro ProLED XDR Dynamic Island:
/// - Display Brightness HUD + live slider (`DisplayServices.framework`)
/// - Keyboard Backlight HUD (`CoreBrightness.framework`)
/// - Caps Lock indicator HUD (`NSEvent` global `.flagsChanged`)
/// - Focus Mode / Do Not Disturb notifications (`DistributedNotificationCenter`)
/// - Bluetooth / Apple Wireless Accessory battery lookup (`IOKit` HID services)
final class HardwareHUDMonitor: ObservableObject {
    @Published var displayBrightness: Float = 0.5
    @Published var keyboardBrightness: Float = 0.0
    @Published var isCapsLockOn: Bool = false
    @Published var isFocusActive: Bool = false
    @Published var activeFocusName: String = "Do Not Disturb"

    var onBrightnessChanged: ((Float) -> Void)?
    var onKeyboardBrightnessChanged: ((Float) -> Void)?
    var onCapsLockChanged: ((Bool) -> Void)?
    var onFocusChanged: ((Bool, String) -> Void)?
    var onAccessoryConnected: ((ConnectedAccessory) -> Void)?

    // DisplayServices function pointers
    private var dsHandle: UnsafeMutableRawPointer?
    private typealias DSGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DSSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias DSRegisterFn = @convention(c) (CGDirectDisplayID, UnsafeMutableRawPointer?, @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void) -> Int32
    private typealias DSUnregisterFn = @convention(c) (CGDirectDisplayID, UnsafeMutableRawPointer?) -> Int32

    private var dsGetBrightness: DSGetBrightnessFn?
    private var dsSetBrightness: DSSetBrightnessFn?
    private var dsUnregister: DSUnregisterFn?
    private var dsRegistered = false
    private var suppressNextBrightnessCallback = false

    // CoreBrightness (KeyboardBacklight)
    private var cbHandle: UnsafeMutableRawPointer?
    private var kbClient: NSObject?
    private typealias KBGetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private var kbGetFn: KBGetFn?
    private var kbGetSel = NSSelectorFromString("brightnessForKeyboard:")

    private var flagsMonitor: Any?
    private var focusObservers: [NSObjectProtocol] = []
    private var knownHIDProducts = Set<String>()

    init() {
        isCapsLockOn = NSEvent.modifierFlags.contains(.capsLock)
        setupDisplayBrightness()
        setupKeyboardBacklight()
        setupCapsLockMonitor()
        setupFocusMonitor()
        snapshotInitialAccessories()
    }

    deinit {
        if let m = flagsMonitor { NSEvent.removeMonitor(m) }
        for obs in focusObservers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        if dsRegistered, let unreg = dsUnregister {
            _ = unreg(CGMainDisplayID(), Unmanaged.passUnretained(self).toOpaque())
        }
        if let client = kbClient {
            let unregSel = NSSelectorFromString("unregisterKeyboardNotificationBlock")
            if client.responds(to: unregSel) {
                _ = client.perform(unregSel)
            }
        }
        if let h = dsHandle { dlclose(h) }
        if let h = cbHandle { dlclose(h) }
    }

    // MARK: - Display Brightness (Event-Driven via DisplayServices)

    private func setupDisplayBrightness() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) else {
            return
        }
        dsHandle = h
        if let s = dlsym(h, "DisplayServicesGetBrightness") {
            dsGetBrightness = unsafeBitCast(s, to: DSGetBrightnessFn.self)
        }
        if let s = dlsym(h, "DisplayServicesSetBrightness") {
            dsSetBrightness = unsafeBitCast(s, to: DSSetBrightnessFn.self)
        }
        if let s = dlsym(h, "DisplayServicesUnregisterForBrightnessChangeNotifications") {
            dsUnregister = unsafeBitCast(s, to: DSUnregisterFn.self)
        }

        if let val = readDisplayBrightness() {
            displayBrightness = val
        }

        if let s = dlsym(h, "DisplayServicesRegisterForBrightnessChangeNotifications") {
            let regFn = unsafeBitCast(s, to: DSRegisterFn.self)
            let observer = Unmanaged.passUnretained(self).toOpaque()
            let err = regFn(CGMainDisplayID(), observer) { obs, _ in
                guard let obs else { return }
                let monitor = Unmanaged<HardwareHUDMonitor>.fromOpaque(obs).takeUnretainedValue()
                DispatchQueue.main.async {
                    monitor.handleDisplayBrightnessEvent()
                }
            }
            dsRegistered = (err == 0)
        }
    }

    private func readDisplayBrightness() -> Float? {
        guard let fn = dsGetBrightness else { return nil }
        var value: Float = 0.5
        let err = fn(CGMainDisplayID(), &value)
        guard err == 0 else { return nil }
        return min(1.0, max(0.0, value))
    }

    private func handleDisplayBrightnessEvent() {
        guard let next = readDisplayBrightness() else { return }
        let changed = abs(next - displayBrightness) > 0.004
        displayBrightness = next
        if suppressNextBrightnessCallback {
            suppressNextBrightnessCallback = false
            return
        }
        if changed {
            onBrightnessChanged?(next)
        }
    }

    func setDisplayBrightness(_ value: Float) {
        let clamped = min(1.0, max(0.0, value))
        displayBrightness = clamped
        guard let fn = dsSetBrightness else { return }
        suppressNextBrightnessCallback = true
        _ = fn(CGMainDisplayID(), clamped)
    }

    // MARK: - Keyboard Backlight (Event-Driven via CoreBrightness)

    private func setupKeyboardBacklight() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY),
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return
        }
        cbHandle = h
        let client = cls.init()
        kbClient = client

        if let imp = class_getMethodImplementation(cls, kbGetSel) {
            kbGetFn = unsafeBitCast(imp, to: KBGetFn.self)
            let initial = kbGetFn?(client, kbGetSel, 1) ?? 0
            keyboardBrightness = min(1.0, max(0.0, initial))
        }

        let regSel = NSSelectorFromString("registerNotificationForKeys:keyboardID:block:")
        if let imp = class_getMethodImplementation(cls, regSel) {
            typealias RegKB = @convention(c) (AnyObject, Selector, NSArray, UInt64, @escaping @convention(block) (Any?, Any?) -> Void) -> Void
            let regFn = unsafeBitCast(imp, to: RegKB.self)
            let keys: NSArray = ["KeyboardBrightness", "DisplayBrightness"]
            regFn(client, regSel, keys, 1) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.handleKeyboardBacklightEvent()
                }
            }
        }
    }

    private func handleKeyboardBacklightEvent() {
        guard let client = kbClient, let fn = kbGetFn else { return }
        let next = min(1.0, max(0.0, fn(client, kbGetSel, 1)))
        if abs(next - keyboardBrightness) > 0.008 {
            keyboardBrightness = next
            onKeyboardBrightnessChanged?(next)
        }
    }

    // MARK: - Caps Lock Monitor (Event-Driven)

    private func setupCapsLockMonitor() {
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self else { return }
            let next = event.modifierFlags.contains(.capsLock)
            if next != self.isCapsLockOn {
                DispatchQueue.main.async {
                    self.isCapsLockOn = next
                    self.onCapsLockChanged?(next)
                }
            }
        }
    }

    // MARK: - Focus Mode / Do Not Disturb Notifications (Event-Driven)

    private func setupFocusMonitor() {
        let dnc = DistributedNotificationCenter.default()

        let onObs = dnc.addObserver(forName: NSNotification.Name("_NSDoNotDisturbEnabledNotification"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isFocusActive = true
            self.activeFocusName = "Do Not Disturb"
            self.onFocusChanged?(true, self.activeFocusName)
        }
        focusObservers.append(onObs)

        let offObs = dnc.addObserver(forName: NSNotification.Name("_NSDoNotDisturbDisabledNotification"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isFocusActive = false
            self.onFocusChanged?(false, self.activeFocusName)
        }
        focusObservers.append(offObs)

        let focusObs = dnc.addObserver(forName: NSNotification.Name("com.apple.focus.state.changed"), object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let name = (note.userInfo?["name"] as? String) ?? (note.userInfo?["modeName"] as? String) ?? "Focus"
            let enabled = (note.userInfo?["enabled"] as? Bool) ?? !self.isFocusActive
            self.isFocusActive = enabled
            self.activeFocusName = name
            self.onFocusChanged?(enabled, name)
        }
        focusObservers.append(focusObs)
    }

    // MARK: - Wireless Accessory / AirPods Battery Lookup (IOKit HID)

    private func snapshotInitialAccessories() {
        let current = queryHIDBatteryAccessories()
        knownHIDProducts = Set(current.map(\.name))
    }

    /// Queries connected Apple/Bluetooth HID peripherals (AirPods, Magic Mouse/Keyboard/Trackpad, headphones)
    /// for a matching battery percentage. Called on CoreAudio output device switch — zero polling!
    func lookupBatteryPercent(forDeviceName name: String) -> Int? {
        let lower = name.lowercased()
        let devices = queryHIDBatteryAccessories()
        if let exact = devices.first(where: { $0.name.lowercased().contains(lower) || lower.contains($0.name.lowercased()) }) {
            return exact.batteryPercent
        }
        // Check newly connected accessory if audio device switched to AirPods/headphones
        for d in devices where !knownHIDProducts.contains(d.name) {
            knownHIDProducts.insert(d.name)
            return d.batteryPercent
        }
        return nil
    }

    func queryHIDBatteryAccessories() -> [ConnectedAccessory] {
        var result: [ConnectedAccessory] = []
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &iter) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(iter) }

        var svc = IOIteratorNext(iter)
        while svc != 0 {
            defer {
                IOObjectRelease(svc)
                svc = IOIteratorNext(iter)
            }
            guard let name = IORegistryEntryCreateCFProperty(svc, "Product" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else {
                continue
            }
            let batt = (IORegistryEntryCreateCFProperty(svc, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
            let lower = name.lowercased()
            let symbol: String
            if lower.contains("airpods max") { symbol = "airpodsmax" }
            else if lower.contains("airpods pro") { symbol = "airpodspro" }
            else if lower.contains("airpods") { symbol = "airpods" }
            else if lower.contains("mouse") { symbol = "magicmouse.fill" }
            else if lower.contains("trackpad") { symbol = "rectangle.and.hand.point.up.left.filled" }
            else if lower.contains("keyboard") { symbol = "keyboard.fill" }
            else { symbol = "headphones" }

            result.append(ConnectedAccessory(name: name, batteryPercent: batt, symbolName: symbol))
        }
        return result
    }
}
