import AppKit
import Combine
import CoreGraphics
import Foundation

enum CampoState: Equatable {
    case inactive
    case spotlight
    case siri
}

/// Mirrors Apple's `CenterHUDCampo...` Siri / Apple Intelligence & Spotlight glowing aperture integration.
/// Uses zero-idle-CPU workspace & keyboard triggers: only checks on-screen Siri/Spotlight overlay windows
/// briefly when summoned so normal idle CPU remains 0.0%.
final class CampoMonitor: ObservableObject {
    @Published private(set) var state: CampoState = .inactive

    private var workspaceObservers: [NSObjectProtocol] = []
    private var watchTimer: Timer?

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        let events: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification
        ]
        for ev in events {
            let obs = nc.addObserver(forName: ev, object: nil, queue: .main) { [weak self] note in
                let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
                if bid == "com.apple.Spotlight" || bid == "com.apple.Siri" || bid == "com.apple.SiriNCService" || self?.state != .inactive {
                    self?.refreshCampoState()
                }
            }
            workspaceObservers.append(obs)
        }

        // Also listen to Siri / Spotlight distributed notifications
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.Spotlight.show", "com.apple.Spotlight.hide", "com.apple.Siri.didActivate", "com.apple.Siri.didDeactivate"] {
            let obs = dnc.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.refreshCampoState()
            }
            workspaceObservers.append(obs)
        }
    }

    deinit {
        watchTimer?.invalidate()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            DistributedNotificationCenter.default().removeObserver(obs)
        }
    }

    func refreshCampoState() {
        let next = detectActiveCampoOverlay()
        if next != state {
            state = next
        }

        if next != .inactive {
            ensureDismissWatcher()
        } else {
            watchTimer?.invalidate()
            watchTimer = nil
        }
    }

    private func ensureDismissWatcher() {
        guard watchTimer == nil else { return }
        // Only polls gently while Spotlight or Siri is visibly open, stops immediately once closed
        let t = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            self?.refreshCampoState()
        }
        t.tolerance = 0.1
        watchTimer = t
    }

    private func detectActiveCampoOverlay() -> CampoState {
        let frontBid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if frontBid == "com.apple.Siri" || frontBid == "com.apple.SiriNCService" {
            return .siri
        }
        if frontBid == "com.apple.Spotlight" {
            return .spotlight
        }

        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return .inactive
        }

        for win in list {
            let owner = (win[kCGWindowOwnerName as String] as? String) ?? ""
            let layer = (win[kCGWindowLayer as String] as? Int) ?? 0
            guard layer > 0 else { continue }
            if owner == "Siri" || owner == "SiriNCService" {
                return .siri
            }
            if owner == "Spotlight" {
                if let bounds = win[kCGWindowBounds as String] as? [String: Any],
                   let h = bounds["Height"] as? Double, h > 40 {
                    return .spotlight
                }
            }
        }
        return .inactive
    }

    static func launchSpotlight() {
        // Opens Spotlight cleanly via standard CoreServices app / shortcut
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/Spotlight.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    static func launchSiri() {
        let url = URL(fileURLWithPath: "/System/Applications/Siri.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
