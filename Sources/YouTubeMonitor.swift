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
/// Uses thread-safe `/usr/bin/osascript` polling for running browsers combined with:
/// 1. Direct `<video>` DOM inspection when "Allow JavaScript from Apple Events" is enabled
/// 2. CoreAudio per-process output check + default audio output `IsRunningSomewhere` fallback
///    (works out-of-the-box with zero browser developer flags!)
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

    var onUpdate: ((YouTubePlaybackState?) -> Void)?
    /// Provided by MediaMonitor so a paused YouTube tab isn't misread as playing while Spotify/Music plays.
    var isDedicatedMusicAppPlaying: (() -> Bool)?

    private let queue = DispatchQueue(label: "local.airisland.youtube", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var deniedBundleIDs = Set<String>()
    private var lastReported: YouTubePlaybackState?
    private var lastKnownVideoID: String = ""
    private var syntheticElapsed: Double = 0
    private var lastTickDate = Date()

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 1.2)
        t.setEventHandler { [weak self] in
            self?.poll()
        }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    // MARK: - CoreAudio Real-Time Output Detection

    /// Checks whether the Mac's default audio output device is actively playing audio right now.
    private func isSystemAudioOutputRunning() -> Bool {
        var devID = kAudioObjectUnknown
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

    /// Queries CoreAudio process objects for bundle IDs of processes currently outputting audio.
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

            // Also resolve PID -> NSRunningApplication bundleID in case CoreAudio bundleID is empty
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
        // Fallback when process list is empty: if system audio is running and Spotify/Music isn't playing, browser is playing!
        let dedicatedPlaying = isDedicatedMusicAppPlaying?() ?? false
        return systemAudioRunning && !dedicatedPlaying
    }

    // MARK: - Polling

    private func poll() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTickDate)
        lastTickDate = now

        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(runningApps.compactMap { $0.bundleIdentifier })
        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""

        let audioBundles = activeAudioBundleIDs()
        let systemAudioRunning = isSystemAudioOutputRunning()

        // Always inspect running supported browsers (prioritizing browsers outputting audio or frontmost)
        let candidates = Self.supportedBrowsers
            .filter { runningBundleIDs.contains($0.bundleID) && !deniedBundleIDs.contains($0.bundleID) }
            .sorted { a, b in
                let aAudio = isBrowserOutputtingAudio(a, activeBundles: audioBundles, systemAudioRunning: systemAudioRunning)
                let bAudio = isBrowserOutputtingAudio(b, activeBundles: audioBundles, systemAudioRunning: systemAudioRunning)
                if aAudio != bAudio { return aAudio }
                if a.bundleID == frontBundleID { return true }
                if b.bundleID == frontBundleID { return false }
                return false
            }

        var bestState: YouTubePlaybackState?

        for spec in candidates {
            let browserHasAudio = isBrowserOutputtingAudio(spec, activeBundles: audioBundles, systemAudioRunning: systemAudioRunning)
            if let found = queryBrowserForYouTube(spec: spec, browserHasAudio: browserHasAudio, dt: dt) {
                bestState = found
                if found.isPlaying { break }
            }
        }

        if bestState != lastReported {
            lastReported = bestState
            DispatchQueue.main.async { [weak self] in
                self?.onUpdate?(bestState)
            }
        }
    }

    /// Runs `/usr/bin/osascript` safely on the background queue (thread-safe & cleanly attributed to AirIsland.app).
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

        // Format: URL \t TITLE \t PLAYING_STATE ("1"/"0"/"?") \t ELAPSED \t DURATION \t CHANNEL
        let fields = raw.components(separatedBy: "\t")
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
            syntheticElapsed += min(dt, 3.0)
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
            -- 1. Prefer active tab of front window
            try
                set t to active tab of front window
                set u to URL of t
                if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                    set chosenTab to t
                end if
            end try
            -- 2. Prefer active tab of any other window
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
            -- 3. Fallback to any background YouTube tab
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
                set jsRes to execute chosenTab javascript "(function(){var v=document.querySelector('video');if(!v)return '';var c=(document.querySelector('#channel-name a, ytd-channel-name a, .byline.ytmusic-player-bar')||{}).textContent||'';return (v.paused?'0':'1')+'\\t'+(v.currentTime||0)+'\\t'+(isFinite(v.duration)?v.duration:0)+'\\t'+c.trim();})()"
                if jsRes is not missing value and jsRes is not "" then
                    return u & tab & nm & tab & jsRes
                end if
            end try
            return u & tab & nm & tab & "?" & tab & "-1" & tab & "0" & tab & ""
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
                set jsRes to do JavaScript "(function(){var v=document.querySelector('video');if(!v)return '';var c=(document.querySelector('#channel-name a, ytd-channel-name a, .byline.ytmusic-player-bar')||{}).textContent||'';return (v.paused?'0':'1')+'\\t'+(v.currentTime||0)+'\\t'+(isFinite(v.duration)?v.duration:0)+'\\t'+c.trim();})()" in chosenTab
                if jsRes is not missing value and jsRes is not "" then
                    return u & tab & nm & tab & jsRes
                end if
            end try
            return u & tab & nm & tab & "?" & tab & "-1" & tab & "0" & tab & ""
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
        for suffix in [" - YouTube Music", " - YouTube"] {
            if s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cropToWidescreenIfLetterboxed(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }
        let w = cg.width
        let h = cg.height
        let aspect = Double(w) / max(1.0, Double(h))
        guard aspect < 1.5 else { return image }
        let targetH = Int(round(Double(w) * 9.0 / 16.0))
        guard targetH > 0 && targetH < h else { return image }
        let yOffset = (h - targetH) / 2
        let cropRect = CGRect(x: 0, y: yOffset, width: w, height: targetH)
        guard let cropped = cg.cropping(to: cropRect) else { return image }
        return NSImage(cgImage: cropped, size: NSSize(width: w, height: targetH))
    }
}
