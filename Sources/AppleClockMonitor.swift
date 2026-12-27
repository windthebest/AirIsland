import AppKit
import Combine
import Foundation

// MARK: - Apple Clock Models (com.apple.mobiletimerd)

struct AppleClockTimer: Identifiable, Equatable {
    enum State: Int, Equatable {
        case unknown = 0
        case stopped = 1
        case paused = 2
        case running = 3
    }

    let id: String
    let title: String
    let duration: TimeInterval
    let state: State
    let fireDate: Date?
    let pausedRemaining: TimeInterval?
    let firedDate: Date?
    let dismissedDate: Date?

    var isRunning: Bool { state == .running }
    var isPaused: Bool { state == .paused }
    var isActive: Bool { state == .running || state == .paused }

    func remainingTime(at now: Date = Date()) -> TimeInterval {
        switch state {
        case .running:
            if let fireDate {
                return fireDate.timeIntervalSince(now)
            }
            return pausedRemaining ?? duration
        case .paused:
            return max(0, pausedRemaining ?? duration)
        default:
            return 0
        }
    }

    func isFiring(at now: Date = Date()) -> Bool {
        guard state == .running else { return false }
        if let fireDate, fireDate <= now {
            if let dismissedDate, dismissedDate >= fireDate {
                return false
            }
            return true
        }
        if let firedDate {
            if let dismissedDate, dismissedDate >= firedDate {
                return false
            }
            return firedDate <= now
        }
        return false
    }

    func progress(at now: Date = Date()) -> Double {
        guard duration > 0 else { return 0 }
        let rem = max(0, remainingTime(at: now))
        return min(1.0, max(0.0, rem / duration))
    }

    func formattedRemaining(at now: Date = Date()) -> String {
        let raw = remainingTime(at: now)
        if raw <= 0 {
            return "0:00"
        }
        let totalSecs = Int(ceil(raw))
        let hours = totalSecs / 3600
        let mins = (totalSecs % 3600) / 60
        let secs = totalSecs % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }
}

struct AppleClockStopwatch: Identifiable, Equatable {
    enum State: Int, Equatable {
        case stopped = 0
        case paused = 1
        case running = 2
        case unknown = 3
    }

    let id: String
    let title: String
    let state: State
    let startDate: Date?
    let offset: TimeInterval
    let previousLapsTotalInterval: TimeInterval
    let laps: [TimeInterval]

    var isRunning: Bool { state == .running }
    var isPaused: Bool { state == .paused }
    var isActive: Bool { state == .running || state == .paused }

    /// Exact Apple MobileTimerSupport (`MTStopwatchViewModel`) lap elapsed formula.
    func currentLapElapsed(at now: Date = Date()) -> TimeInterval {
        if state == .running, let startDate {
            return max(0, offset + max(0, now.timeIntervalSince(startDate)))
        }
        return max(0, offset)
    }

    /// Exact Apple MobileTimerSupport (`MTStopwatchViewModel`) total elapsed formula.
    func totalElapsed(at now: Date = Date()) -> TimeInterval {
        max(0, previousLapsTotalInterval + currentLapElapsed(at: now))
    }

    var currentLapNumber: Int {
        laps.count + 1
    }

    static func formatCompact(_ interval: TimeInterval) -> String {
        let clamped = max(0, interval)
        let hours = Int(clamped) / 3600
        let mins = (Int(clamped) % 3600) / 60
        let secs = Int(clamped) % 60
        let tenths = Int((clamped.truncatingRemainder(dividingBy: 1.0)) * 10.0)
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }

    static func formatDetailed(_ interval: TimeInterval) -> String {
        let clamped = max(0, interval)
        let hours = Int(clamped) / 3600
        let mins = (Int(clamped) % 3600) / 60
        let secs = Int(clamped) % 60
        let centis = Int((clamped.truncatingRemainder(dividingBy: 1.0)) * 100.0)
        if hours > 0 {
            let tenths = centis / 10
            return String(format: "%d:%02d:%02d.%d", hours, mins, secs, tenths)
        }
        return String(format: "%02d:%02d.%02d", mins, secs, centis)
    }
}

// MARK: - Live Apple Clock Monitor (Reads com.apple.mobiletimerd Preferences)

final class AppleClockMonitor: ObservableObject {
    @Published private(set) var activeTimers: [AppleClockTimer] = []
    @Published private(set) var stopwatch: AppleClockStopwatch?

    var onTimerFinished: ((String) -> Void)?

    var primaryTimer: AppleClockTimer? { activeTimers.first }
    var hasActiveTimer: Bool { !activeTimers.isEmpty }
    var hasActiveStopwatch: Bool { stopwatch?.isActive == true }
    var hasAnyActivity: Bool { hasActiveTimer || hasActiveStopwatch }

    private static let domain = "com.apple.mobiletimerd" as CFString
    private static let clockAppURL = URL(fileURLWithPath: "/System/Applications/Clock.app")

    private var pollTimer: Timer?
    private var currentPollInterval: TimeInterval = 0
    private var nextFireWork: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var notifiedFiredKeys = Set<String>()
    private var darwinObserverRegistered = false

    init() {
        registerDarwinNotifications()
        registerWorkspaceObservers()
        refresh()
    }

    deinit {
        pollTimer?.invalidate()
        nextFireWork?.cancel()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if darwinObserverRegistered {
            CFNotificationCenterRemoveEveryObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque()
            )
        }
    }

    private func registerWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let events: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ]
        for event in events {
            let obs = nc.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == "com.apple.clock" else {
                    return
                }
                self?.refresh()
            }
            workspaceObservers.append(obs)
        }
    }

    private func isClockAppRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.clock" }
    }

    private func updatePollCadence() {
        let target: TimeInterval = (hasAnyActivity || isClockAppRunning()) ? 0.85 : 3.0
        guard abs(target - currentPollInterval) > 0.05 else { return }
        currentPollInterval = target
        pollTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: target, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        t.tolerance = target >= 2.0 ? 0.8 : 0.18
        pollTimer = t
    }

    private func scheduleExactNextFireRefresh(now: Date) {
        nextFireWork?.cancel()
        nextFireWork = nil
        guard let soonest = activeTimers.first(where: { $0.isRunning && !$0.isFiring(at: now) }),
              let fireDate = soonest.fireDate else {
            return
        }
        let delay = fireDate.timeIntervalSince(now)
        guard delay > 0.05, delay < 86400 else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.refresh()
        }
        nextFireWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.05, execute: work)
    }

    private func registerDarwinNotifications() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        let names = [
            "com.apple.mobiletimer.user-preferences-changed",
            "com.apple.mobiletimerd.timers.changed",
            "com.apple.mobiletimerd.stopwatches.changed"
        ]
        for name in names {
            CFNotificationCenterAddObserver(
                center,
                observer,
                { _, obs, _, _, _ in
                    guard let obs else { return }
                    let monitor = Unmanaged<AppleClockMonitor>.fromOpaque(obs).takeUnretainedValue()
                    DispatchQueue.main.async {
                        monitor.refresh()
                    }
                },
                name as CFString,
                nil,
                .deliverImmediately
            )
        }
        darwinObserverRegistered = true
    }

    func refresh() {
        CFPreferencesAppSynchronize(Self.domain)
        let now = Date()

        let parsedTimers = readTimers(now: now)
        let parsedStopwatch = readStopwatch()

        // Fire one-shot completion alert when a running Apple Clock timer reaches 0:00
        for t in parsedTimers where t.isFiring(at: now) {
            let fireStamp = t.fireDate.map { Int($0.timeIntervalSince1970) } ?? 0
            let key = "\(t.id)-\(fireStamp)"
            if !notifiedFiredKeys.contains(key) {
                notifiedFiredKeys.insert(key)
                onTimerFinished?(t.title)
            }
        }
        // Prune keys for timers no longer firing
        let currentKeys = Set(parsedTimers.filter { $0.isFiring(at: now) }.map { t in
            "\(t.id)-\(t.fireDate.map { Int($0.timeIntervalSince1970) } ?? 0)"
        })
        notifiedFiredKeys = notifiedFiredKeys.intersection(currentKeys)

        if parsedTimers != activeTimers {
            activeTimers = parsedTimers
            scheduleExactNextFireRefresh(now: now)
        }
        if parsedStopwatch != stopwatch {
            stopwatch = parsedStopwatch
        }
        updatePollCadence()
    }

    private func readTimers(now: Date) -> [AppleClockTimer] {
        guard let root = CFPreferencesCopyAppValue("MTTimers" as CFString, Self.domain) as? [String: Any],
              let list = root["MTTimers"] as? [[String: Any]] else {
            return []
        }

        var results: [AppleClockTimer] = []
        for wrapper in list {
            guard let dict = wrapper["$MTTimer"] as? [String: Any] else { continue }
            let rawState = (dict["MTTimerState"] as? NSNumber)?.intValue ?? 0
            guard let state = AppleClockTimer.State(rawValue: rawState),
                  state == .running || state == .paused else {
                continue
            }

            let id = (dict["MTTimerID"] as? String) ?? UUID().uuidString
            let rawTitle = (dict["MTTimerTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = (rawTitle.isEmpty || rawTitle == "CURRENT_TIMER") ? "Timer" : rawTitle
            let duration = (dict["MTTimerDuration"] as? NSNumber)?.doubleValue ?? 0
            let firedDate = dict["MTTimerFiredDate"] as? Date
            let dismissedDate = dict["MTTimerDismissedDate"] as? Date

            var fireDate: Date?
            var pausedRemaining: TimeInterval?
            if let fireTime = dict["MTTimerFireTime"] as? [String: Any] {
                if let dateWrap = fireTime["$MTTimerDate"] as? [String: Any] {
                    fireDate = dateWrap["MTTimerTimeDate"] as? Date
                }
                if let ivWrap = fireTime["$MTTimerTimeInterval"] as? [String: Any] {
                    pausedRemaining = (ivWrap["MTTimerTimeInterval"] as? NSNumber)?.doubleValue
                }
            }

            let timer = AppleClockTimer(
                id: id,
                title: title,
                duration: duration,
                state: state,
                fireDate: fireDate,
                pausedRemaining: pausedRemaining,
                firedDate: firedDate,
                dismissedDate: dismissedDate
            )

            // Ignore stale un-dismissed timers more than 30 minutes past expiration
            if timer.state == .running, let fd = timer.fireDate, now.timeIntervalSince(fd) > 1800 {
                continue
            }
            if timer.state == .running, let fd = timer.fireDate, let dd = timer.dismissedDate, dd >= fd {
                continue
            }

            results.append(timer)
        }

        // Priority: firing first, then running (soonest first), then paused (shortest remaining first)
        results.sort { a, b in
            let af = a.isFiring(at: now)
            let bf = b.isFiring(at: now)
            if af != bf { return af }
            if a.isRunning != b.isRunning { return a.isRunning }
            return a.remainingTime(at: now) < b.remainingTime(at: now)
        }

        return results
    }

    private func readStopwatch() -> AppleClockStopwatch? {
        guard let root = CFPreferencesCopyAppValue("MTStopwatches" as CFString, Self.domain) as? [String: Any],
              let list = root["MTStopwatches"] as? [[String: Any]] else {
            return nil
        }

        var candidates: [AppleClockStopwatch] = []
        for wrapper in list {
            guard let dict = wrapper["$MTStopwatch"] as? [String: Any] else { continue }
            let rawState = (dict["MTStopwatchState"] as? NSNumber)?.intValue ?? 0
            guard let state = AppleClockStopwatch.State(rawValue: rawState),
                  state == .running || state == .paused else {
                continue
            }

            let id = (dict["MTStopwatchIdentifier"] as? String) ?? "default-stopwatch"
            let rawTitle = (dict["MTStopwatchTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? "Stopwatch" : rawTitle
            let startDate = dict["MTStopwatchStartDate"] as? Date
            let offset = (dict["MTStopwatchOffset"] as? NSNumber)?.doubleValue ?? 0
            let prevLapsTotal = (dict["MTStopwatchPreviousLapsTotalInterval"] as? NSNumber)?.doubleValue ?? 0
            let laps = (dict["MTStopwatchLaps"] as? [NSNumber])?.map { $0.doubleValue } ?? []

            let sw = AppleClockStopwatch(
                id: id,
                title: title,
                state: state,
                startDate: startDate,
                offset: offset,
                previousLapsTotalInterval: prevLapsTotal,
                laps: laps
            )

            // Ignore a paused stopwatch at literally 0.00 with no laps
            if sw.state == .paused && sw.totalElapsed() < 0.005 && sw.laps.isEmpty {
                continue
            }
            candidates.append(sw)
        }

        // Prefer actively running stopwatch over paused
        return candidates.first(where: { $0.isRunning }) ?? candidates.first
    }

    static func openClockApp() {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: clockAppURL, configuration: config)
    }
}
