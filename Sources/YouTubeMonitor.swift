import AppKit
import CoreAudio
import Foundation

struct YouTubePlaybackState: Equatable {
    var videoID: String
    var title: String
    var channel: String
    var browserName: String
    var browserBundleID: String
    var pageURL: String
    var isPlaying: Bool
    var duration: Double
    var elapsed: Double
    var isMusic: Bool
}

/// Detects YouTube videos (youtube.com/watch, /shorts, /live, music.youtube.com) in
/// Safari, Google Chrome, Arc, Brave, Edge, Vivaldi, Opera, and Orion.
///
/// Performance-optimized design:
/// - Listens to CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` & workspace activation events
/// - Spawns ZERO `/usr/bin/osascript` processes when system audio is idle and no YouTube video is tracked
/// - Only queries browsers actively outputting audio (or the single tracked/frontmost browser)
/// - Adapts poll interval automatically (2.5s while playing -> 6.0s when paused -> dormant when idle)
final class YouTubeMonitor {
    struct BrowserSpec {
        let name: String
        let bundleID: String
        let audioPrefixes: [String]
        let isChromium: Bool
    }

    static let supportedBrowsers: [BrowserSpec] = [
        BrowserSpec(name: "Google Chrome", bundleID: "com.google.Chrome", audioPrefixes: ["com.google.Chrome"], isChromium: true),
        BrowserSpec(name: "Safari", bundleID: "com.apple.Safari", audioPrefixes: ["com.apple.Safari", "com.apple.WebKit"], isChromium: false),
        BrowserSpec(name: "Arc", bundleID: "company.thebrowser.Browser", audioPrefixes: ["company.thebrowser.Browser"], isChromium: true),
        BrowserSpec(name: "Brave Browser", bundleID: "com.brave.Browser", audioPrefixes: ["com.brave.Browser"], isChromium: true),
        BrowserSpec(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", audioPrefixes: ["com.microsoft.edgemac"], isChromium: true),
        BrowserSpec(name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi", audioPrefixes: ["com.vivaldi.Vivaldi"], isChromium: true),
        BrowserSpec(name: "Opera", bundleID: "com.operasoftware.Opera", audioPrefixes: ["com.operasoftware.Opera"], isChromium: true),
        BrowserSpec(name: "Orion", bundleID: "com.kagi.kagimacOS", audioPrefixes: ["com.kagi.kagimacOS", "com.apple.WebKit"], isChromium: false),
    ]

    private static let supportedBundleIDSet = Set(supportedBrowsers.map(\.bundleID))

    var onUpdate: ((YouTubePlaybackState?) -> Void)?
    /// Provided by MediaMonitor so a paused YouTube tab isn't misread as playing while Spotify/Music plays.
    var isDedicatedMusicAppPlaying: (() -> Bool)?

    private let queue = DispatchQueue(label: "local.airisland.youtube", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var currentPollInterval: TimeInterval = 3.0
    private var deniedBundleIDs = Set<String>()
    private var lastReported: YouTubePlaybackState?
    private var lastKnownVideoID: String = ""
    private var syntheticElapsed: Double = 0
    private var lastTickDate = Date()

    // Event-driven CoreAudio & workspace listeners to wake immediately when browser audio starts
    private var monitoredDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var audioRunningListener: AudioObjectPropertyListenerBlock?
    private var workspaceObserver: NSObjectProtocol?
    private var pendingImmediatePoll: DispatchWorkItem?

    func start() {
        guard timer == nil else { return }
        installAudioListeners()
        installWorkspaceObserver()
        scheduleTimer(interval: 3.0, initialDelay: 0.8)
    }

    func stop() {
        pendingImmediatePoll?.cancel()
        pendingImmediatePoll = nil
        timer?.cancel()
        timer = nil
        removeAudioListeners()
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
    }

    /// Seeks the active YouTube `<video>` element to `seconds` (in Chromium or Safari) and updates synthetic time.
    func seek(to seconds: Double, bundleID: String) {
        let clamped = max(0, seconds)
        queue.async { [weak self] in
            guard let self else { return }
            self.syntheticElapsed = clamped
            self.lastTickDate = Date()
            if var prev = self.lastReported {
                prev.elapsed = clamped
                self.lastReported = prev
            }
            guard let spec = Self.supportedBrowsers.first(where: { $0.bundleID == bundleID }),
                  !self.deniedBundleIDs.contains(spec.bundleID) else {
                return
            }
            let script = spec.isChromium
                ? self.chromiumSeekScript(appName: spec.name, seconds: clamped)
                : self.safariSeekScript(appName: spec.name, seconds: clamped)
            let (_, denied) = self.runOsaScript(script)
            if denied {
                self.deniedBundleIDs.insert(spec.bundleID)
            }
        }
    }

    private func scheduleTimer(interval: TimeInterval, initialDelay: TimeInterval? = nil) {
        if timer != nil && abs(currentPollInterval - interval) < 0.05 && initialDelay == nil {
            return
        }
        currentPollInterval = interval
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        let delay = initialDelay ?? interval
        t.schedule(deadline: .now() + delay, repeating: interval, leeway: .milliseconds(400))
        t.setEventHandler { [weak self] in
            self?.poll(force: false)
        }
        timer = t
        t.resume()
    }

    private func triggerImmediatePoll(after delay: TimeInterval = 0.25) {
        pendingImmediatePoll?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.poll(force: true)
        }
        pendingImmediatePoll = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Event-Driven CoreAudio & Browser Activation Listeners

    private func installWorkspaceObserver() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier,
                  Self.supportedBundleIDSet.contains(bid) else {
                return
            }
            // Only wake up immediately if audio is running or we are already tracking a YouTube video
            if self.lastReported != nil || self.isSystemAudioOutputRunning() {
                self.triggerImmediatePoll(after: 0.3)
            }
        }
    }

    private func installAudioListeners() {
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.attachRunningListenerToDefaultDevice()
            self?.triggerImmediatePoll(after: 0.35)
        }
        defaultDeviceListener = devBlock
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devAddr, queue, devBlock)
        attachRunningListenerToDefaultDevice()
    }

    private func attachRunningListenerToDefaultDevice() {
        detachRunningListener()
        var devID = kAudioObjectUnknown
        var dSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var dAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &dAddr, 0, nil, &dSize, &devID) == noErr,
              devID != kAudioObjectUnknown else {
            return
        }
        monitoredDeviceID = devID
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let runBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.triggerImmediatePoll(after: 0.25)
        }
        audioRunningListener = runBlock
        AudioObjectAddPropertyListenerBlock(devID, &runAddr, queue, runBlock)
    }

    private func detachRunningListener() {
        if monitoredDeviceID != kAudioObjectUnknown, let block = audioRunningListener {
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(monitoredDeviceID, &runAddr, queue, block)
        }
        audioRunningListener = nil
        monitoredDeviceID = kAudioObjectUnknown
    }

    private func removeAudioListeners() {
        detachRunningListener()
        if let block = defaultDeviceListener {
            var devAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devAddr, queue, block)
            defaultDeviceListener = nil
        }
    }

    // MARK: - CoreAudio Real-Time Output Detection

    private func isSystemAudioOutputRunning() -> Bool {
        var devID = monitoredDeviceID
        if devID == kAudioObjectUnknown {
            var dSize = UInt32(MemoryLayout<AudioDeviceID>.size)
            var dAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &dAddr, 0, nil, &dSize, &devID) == noErr,
                  devID != kAudioObjectUnknown else {
                return false
            }
        }

        var running: UInt32 = 0
        var rSize = UInt32(MemoryLayout<UInt32>.size)
        var rAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(devID, &rAddr, 0, nil, &rSize, &running) == noErr {
            return running != 0
        }
        return false
    }

    private func activeAudioBundleIDs() -> Set<String> {
        var result = Set<String>()
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else {
            return result
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &objs) == noErr else {
            return result
        }

        for obj in objs {
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(obj, &runAddr, 0, nil, &runSize, &running) == noErr,
                  running != 0 else {
                continue
            }

            var bidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfBid: Unmanaged<CFString>?
            var bidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(obj, &bidAddr, 0, nil, &bidSize, &cfBid) == noErr,
               let bid = cfBid?.takeRetainedValue() as String?, !bid.isEmpty {
                result.insert(bid)
            }

            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &pid) == noErr,
               let appBid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                result.insert(appBid)
            }
        }
        return result
    }

    private func isBrowserOutputtingAudio(_ spec: BrowserSpec, activeBundles: Set<String>, systemAudioRunning: Bool) -> Bool {
        if !activeBundles.isEmpty {
            for bid in activeBundles {
                for prefix in spec.audioPrefixes {
                    if bid.hasPrefix(prefix) {
                        return true
                    }
                }
            }
            return false
        }
        let dedicatedPlaying = isDedicatedMusicAppPlaying?() ?? false
        return systemAudioRunning && !dedicatedPlaying
    }

    // MARK: - Smart Low-Energy Polling

    private func poll(force: Bool) {
        let now = Date()
        let dt = now.timeIntervalSince(lastTickDate)
        lastTickDate = now

        let systemAudioRunning = isSystemAudioOutputRunning()
        let dedicatedPlaying = isDedicatedMusicAppPlaying?() ?? false

        // FAST PATH: Zero subprocesses when Mac audio is silent (or dedicated Music/Spotify owns audio)
        // and we aren't actively displaying a YouTube video!
        if (!systemAudioRunning || dedicatedPlaying) && lastReported == nil {
            scheduleTimer(interval: 8.0)
            return
        }

        // If a YouTube video was previously playing and system audio just stopped, mark paused immediately
        // without even needing to spawn osascript on every idle tick (re-verify only at slow 6s cadence).
        if !force && (!systemAudioRunning || dedicatedPlaying), let prev = lastReported, !prev.isPlaying {
            let runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            if !runningBundleIDs.contains(prev.browserBundleID) {
                lastReported = nil
                DispatchQueue.main.async { [weak self] in self?.onUpdate?(nil) }
                scheduleTimer(interval: 8.0)
                return
            }
            scheduleTimer(interval: 6.0)
            // Still verify tab exists on the 6s cadence below
        }

        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(runningApps.compactMap { $0.bundleIdentifier })
        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""

        let audioBundles = systemAudioRunning ? activeAudioBundleIDs() : Set<String>()

        // Narrow candidate browsers to avoid spawning osascript for unrelated background browsers:
        // - Any browser actively outputting audio
        // - The browser currently hosting our tracked YouTube tab
        // - The frontmost browser (only if system audio is running and dedicated music isn't playing)
        let trackedBundleID = lastReported?.browserBundleID
        let candidates = Self.supportedBrowsers
            .filter { spec in
                guard runningBundleIDs.contains(spec.bundleID),
                      !deniedBundleIDs.contains(spec.bundleID) else { return false }
                let hasAudio = isBrowserOutputtingAudio(spec, activeBundles: audioBundles, systemAudioRunning: systemAudioRunning)
                if hasAudio { return true }
                if spec.bundleID == trackedBundleID { return true }
                if spec.bundleID == frontBundleID && systemAudioRunning && !dedicatedPlaying { return true }
                return false
            }
            .sorted { a, b in
                let aAudio = isBrowserOutputtingAudio(a, activeBundles: audioBundles, systemAudioRunning: systemAudioRunning)
                let bAudio = isBrowserOutputtingAudio(b, activeBundles: audioBundles, systemAudioRunning: systemAudioRunning)
                if aAudio != bAudio { return aAudio }
                if a.bundleID == trackedBundleID { return true }
                if b.bundleID == trackedBundleID { return false }
                return a.bundleID == frontBundleID
            }

        var bestState: YouTubePlaybackState?

        for spec in candidates {
            let browserHasAudio = isBrowserOutputtingAudio(spec, activeBundles: audioBundles, systemAudioRunning: systemAudioRunning)
            if let found = queryBrowserForYouTube(spec: spec, browserHasAudio: browserHasAudio, dt: dt) {
                bestState = found
                if found.isPlaying { break }
            }
        }

        // Adapt poll cadence to playback state:
        // - Actively playing YouTube: 3.0s (smooth elapsed interpolation happens locally in SwiftUI!)
        // - Paused YouTube tab open: 6.0s
        // - No YouTube tab: 8.0s (CoreAudio listener wakes us in 0.25s the instant audio starts!)
        if let state = bestState {
            scheduleTimer(interval: state.isPlaying ? 3.0 : 6.0)
        } else {
            scheduleTimer(interval: 8.0)
        }

        if bestState != lastReported {
            lastReported = bestState
            DispatchQueue.main.async { [weak self] in
                self?.onUpdate?(bestState)
            }
        }
    }

    private func runOsaScript(_ source: String) -> (output: String?, denied: Bool) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", source]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return (nil, false)
        }

        proc.waitUntilExit()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()

        if proc.terminationStatus != 0 {
            let errStr = String(data: errData, encoding: .utf8) ?? ""
            let denied = errStr.contains("-1743") || errStr.localizedCaseInsensitiveContains("Not authorized to send Apple events")
            return (nil, denied)
        }

        let str = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (str, false)
    }

    private func queryBrowserForYouTube(spec: BrowserSpec, browserHasAudio: Bool, dt: TimeInterval) -> YouTubePlaybackState? {
        let scriptSource = spec.isChromium
            ? chromiumScript(appName: spec.name)
            : safariScript(appName: spec.name)

        let (rawOpt, denied) = runOsaScript(scriptSource)
        if denied {
            deniedBundleIDs.insert(spec.bundleID)
            return nil
        }
        guard let raw = rawOpt, !raw.isEmpty else { return nil }

        let fields = raw.components(separatedBy: "|||")
        guard fields.count >= 2 else { return nil }

        let urlStr = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTitle = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let videoID = Self.extractVideoID(from: urlStr) else { return nil }

        let jsPlaying = fields.count > 2 ? fields[2] : "?"
        let jsElapsed = fields.count > 3 ? (Double(fields[3]) ?? -1) : -1
        let jsDuration = fields.count > 4 ? (Double(fields[4]) ?? 0) : 0
        let jsChannel = fields.count > 5 ? fields[5].trimmingCharacters(in: .whitespacesAndNewlines) : ""

        let isPlaying: Bool
        if jsPlaying == "1" {
            isPlaying = true
        } else if jsPlaying == "0" {
            isPlaying = false
        } else {
            isPlaying = browserHasAudio
        }

        if videoID != lastKnownVideoID {
            lastKnownVideoID = videoID
            syntheticElapsed = max(0, jsElapsed)
        } else if jsElapsed >= 0 {
            syntheticElapsed = jsElapsed
        } else if isPlaying {
            syntheticElapsed += min(dt, 4.0)
        }

        let cleanTitle = Self.cleanYouTubeTitle(rawTitle)
        let isMusic = urlStr.contains("music.youtube.com")

        return YouTubePlaybackState(
            videoID: videoID,
            title: cleanTitle,
            channel: jsChannel,
            browserName: spec.name,
            browserBundleID: spec.bundleID,
            pageURL: urlStr,
            isPlaying: isPlaying,
            duration: max(0, jsDuration),
            elapsed: syntheticElapsed,
            isMusic: isMusic
        )
    }

    // MARK: - Browser AppleScripts

    private func chromiumScript(appName: String) -> String {
        """
        tell application "\(appName)"
            if (count of windows) is 0 then return ""
            set chosenTab to missing value
            try
                set t to active tab of front window
                set u to URL of t
                if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                    set chosenTab to t
                end if
            end try
            if chosenTab is missing value then
                repeat with w in windows
                    try
                        set t to active tab of w
                        set u to URL of t
                        if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                            set chosenTab to t
                            exit repeat
                        end if
                    end try
                end repeat
            end if
            if chosenTab is missing value then
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set u to URL of t
                            if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                                set chosenTab to t
                                exit repeat
                            end if
                        end try
                    end repeat
                    if chosenTab is not missing value then exit repeat
                end repeat
            end if
            if chosenTab is missing value then return ""
            set u to URL of chosenTab
            set nm to title of chosenTab
            try
                set jsRes to execute chosenTab javascript "(function(){var v=document.querySelector('video');if(!v)return '';var c=(document.querySelector('#channel-name a, ytd-channel-name a, .byline.ytmusic-player-bar')||{}).textContent||'';return (v.paused?'0':'1')+'|||'+(v.currentTime||0)+'|||'+(isFinite(v.duration)?v.duration:0)+'|||'+c.trim();})()"
                if jsRes is not missing value and jsRes is not "" then
                    return u & "|||" & nm & "|||" & jsRes
                end if
            end try
            return u & "|||" & nm & "|||?|||-1|||0|||"
        end tell
        """
    }

    private func safariScript(appName: String) -> String {
        """
        tell application "\(appName)"
            if (count of windows) is 0 then return ""
            set chosenTab to missing value
            try
                set t to current tab of front window
                set u to URL of t
                if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                    set chosenTab to t
                end if
            end try
            if chosenTab is missing value then
                repeat with w in windows
                    try
                        set t to current tab of w
                        set u to URL of t
                        if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                            set chosenTab to t
                            exit repeat
                        end if
                    end try
                end repeat
            end if
            if chosenTab is missing value then
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            set u to URL of t
                            if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                                set chosenTab to t
                                exit repeat
                            end if
                        end try
                    end repeat
                    if chosenTab is not missing value then exit repeat
                end repeat
            end if
            if chosenTab is missing value then return ""
            set u to URL of chosenTab
            set nm to name of chosenTab
            try
                set jsRes to do JavaScript "(function(){var v=document.querySelector('video');if(!v)return '';var c=(document.querySelector('#channel-name a, ytd-channel-name a, .byline.ytmusic-player-bar')||{}).textContent||'';return (v.paused?'0':'1')+'|||'+(v.currentTime||0)+'|||'+(isFinite(v.duration)?v.duration:0)+'|||'+c.trim();})()" in chosenTab
                if jsRes is not missing value and jsRes is not "" then
                    return u & "|||" & nm & "|||" & jsRes
                end if
            end try
            return u & "|||" & nm & "|||?|||-1|||0|||"
        end tell
        """
    }

    private func chromiumSeekScript(appName: String, seconds: Double) -> String {
        let secStr = String(format: "%.3f", seconds)
        return """
        tell application "\(appName)"
            if (count of windows) is 0 then return ""
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set u to URL of t
                        if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                            execute t javascript "(function(){var v=document.querySelector('video');if(v){v.currentTime=\(secStr);}})()"
                            return "ok"
                        end if
                    end try
                end repeat
            end repeat
            return ""
        end tell
        """
    }

    private func safariSeekScript(appName: String, seconds: Double) -> String {
        let secStr = String(format: "%.3f", seconds)
        return """
        tell application "\(appName)"
            if (count of windows) is 0 then return ""
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set u to URL of t
                        if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                            do JavaScript "(function(){var v=document.querySelector('video');if(v){v.currentTime=\(secStr);}})()" in t
                            return "ok"
                        end if
                    end try
                end repeat
            end repeat
            return ""
        end tell
        """
    }

    // MARK: - Helpers

    static func extractVideoID(from urlString: String) -> String? {
        guard let url = URL(string: urlString),
              let host = url.host?.lowercased(),
              host.contains("youtube.com") || host.contains("youtu.be") else {
            return nil
        }

        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = comps.queryItems?.first(where: { $0.name == "v" })?.value,
           !v.isEmpty {
            return v
        }

        let parts = url.pathComponents.filter { $0 != "/" }
        if host.contains("youtu.be"), let first = parts.first, !first.isEmpty {
            return first
        }
        if parts.count >= 2, ["shorts", "live", "embed"].contains(parts[0]) {
            return parts[1]
        }
        return nil
    }

    static func cleanYouTubeTitle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: #"^\(\d+\)\s+"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        for suffix in [" - YouTube Music", " - YouTube", " — YouTube"] {
            if s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Crops 4:3 YouTube `hqdefault.jpg` (480x360) black top/bottom letterbox bars down to clean 16:9 (480x270).
    static func cropToWidescreenIfLetterboxed(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return image }
        let aspect = Double(w) / Double(h)
        // Standard 4:3 letterboxed thumbnail is ~1.333; crop vertically to 16:9
        if aspect < 1.5 {
            let targetH = Int(Double(w) * 9.0 / 16.0)
            let yOffset = max(0, (h - targetH) / 2)
            let cropRect = CGRect(x: 0, y: yOffset, width: w, height: min(targetH, h - yOffset))
            if let cropped = cg.cropping(to: cropRect) {
                return NSImage(cgImage: cropped, size: NSSize(width: cropRect.width, height: cropRect.height))
            }
        }
        return image
    }
}
