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

/// Detects YouTube videos (youtube.com/watch, /shorts, /live, music.youtube.com) playing in
/// Safari, Google Chrome, Arc, Brave, Edge, Vivaldi, Opera, and Orion.
///
/// Combines:
/// 1. CoreAudio process-output monitoring (zero-permission real-time browser audio detection)
/// 2. Lightweight background AppleScript tab URL/title inspection (with optional JS video-time read if enabled)
/// 3. Public YouTube oEmbed metadata (clean title + channel name) & 16:9 cropped `i.ytimg.com` thumbnails
final class YouTubeMonitor {
    struct BrowserSpec {
        let name: String
        let bundleID: String
        let audioPrefixes: [String]
        let isChromium: Bool
    }

    static let supportedBrowsers: [BrowserSpec] = [
        BrowserSpec(name: "Safari", bundleID: "com.apple.Safari", audioPrefixes: ["com.apple.Safari", "com.apple.WebKit"], isChromium: false),
        BrowserSpec(name: "Google Chrome", bundleID: "com.google.Chrome", audioPrefixes: ["com.google.Chrome"], isChromium: true),
        BrowserSpec(name: "Arc", bundleID: "company.thebrowser.Browser", audioPrefixes: ["company.thebrowser.Browser"], isChromium: true),
        BrowserSpec(name: "Brave Browser", bundleID: "com.brave.Browser", audioPrefixes: ["com.brave.Browser"], isChromium: true),
        BrowserSpec(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", audioPrefixes: ["com.microsoft.edgemac"], isChromium: true),
        BrowserSpec(name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi", audioPrefixes: ["com.vivaldi.Vivaldi"], isChromium: true),
        BrowserSpec(name: "Opera", bundleID: "com.operasoftware.Opera", audioPrefixes: ["com.operasoftware.Opera"], isChromium: true),
        BrowserSpec(name: "Orion", bundleID: "com.kagi.kagimacOS", audioPrefixes: ["com.kagi.kagimacOS", "com.apple.WebKit"], isChromium: false),
    ]

    var onUpdate: ((YouTubePlaybackState?) -> Void)?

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
        t.schedule(deadline: .now() + 0.8, repeating: 1.5)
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

    /// Queries macOS CoreAudio for bundle IDs of processes actively outputting audio right now.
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
               let bid = cfBid?.takeRetainedValue() as String? {
                result.insert(bid)
            }
        }
        return result
    }

    private func isBrowserOutputtingAudio(_ spec: BrowserSpec, activeBundles: Set<String>) -> Bool {
        for bid in activeBundles {
            for prefix in spec.audioPrefixes {
                if bid.hasPrefix(prefix) {
                    return true
                }
            }
        }
        return false
    }

    private func poll() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTickDate)
        lastTickDate = now

        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(runningApps.compactMap { $0.bundleIdentifier })
        let audioBundles = activeAudioBundleIDs()

        // Sort candidate running browsers so browsers currently outputting audio are checked first!
        let candidates = Self.supportedBrowsers
            .filter { runningBundleIDs.contains($0.bundleID) && !deniedBundleIDs.contains($0.bundleID) }
            .sorted { a, b in
                let aAudio = isBrowserOutputtingAudio(a, activeBundles: audioBundles)
                let bAudio = isBrowserOutputtingAudio(b, activeBundles: audioBundles)
                if aAudio != bAudio { return aAudio }
                return false
            }

        var bestState: YouTubePlaybackState?

        for spec in candidates {
            let browserHasAudio = isBrowserOutputtingAudio(spec, activeBundles: audioBundles)
            // Only query browsers that either are actively outputting audio OR already gave us a YouTube tab recently
            let wasActiveBrowser = (lastReported?.browserBundleID == spec.bundleID)
            guard browserHasAudio || wasActiveBrowser else { continue }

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

    private func queryBrowserForYouTube(spec: BrowserSpec, browserHasAudio: Bool, dt: TimeInterval) -> YouTubePlaybackState? {
        let scriptSource = spec.isChromium
            ? chromiumScript(appName: spec.name)
            : safariScript(appName: spec.name)

        var errDict: NSDictionary?
        guard let script = NSAppleScript(source: scriptSource) else { return nil }
        let desc = script.executeAndReturnError(&errDict)

        if let errDict {
            // -1743 = Automation permission denied by user; don't re-prompt repeatedly
            if let code = errDict[NSAppleScript.errorNumber] as? Int, code == -1743 {
                deniedBundleIDs.insert(spec.bundleID)
            }
            return nil
        }

        guard let raw = desc.stringValue, !raw.isEmpty else { return nil }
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
            // JS-from-Apple-Events not enabled: trust CoreAudio real-time browser output!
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

    // MARK: - Browser AppleScripts (fast, safe, JS read is strictly optional inside try/on error)

    private func chromiumScript(appName: String) -> String {
        """
        tell application "\(appName)"
            if (count of windows) is 0 then return ""
            set chosenTab to missing value
            -- First prefer the active tab of the front window if it's a YouTube video
            try
                set t to active tab of front window
                set u to URL of t
                if u contains "youtube.com/watch" or u contains "youtube.com/shorts/" or u contains "youtube.com/live/" or u contains "music.youtube.com/watch" then
                    set chosenTab to t
                end if
            end try
            -- Otherwise scan all open tabs for a YouTube video tab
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
            set jsState to "?"
            set jsElapsed to "-1"
            set jsDur to "0"
            set jsChan to ""
            try
                set jsRes to execute chosenTab javascript "(function(){var v=document.querySelector('video');if(!v)return '';var c=(document.querySelector('#channel-name a, ytd-channel-name a, .ytp-title-channel-logo, .byline.ytmusic-player-bar')||{}).textContent||'';return (v.paused?'0':'1')+'\\t'+(v.currentTime||0)+'\\t'+(isFinite(v.duration)?v.duration:0)+'\\t'+c.trim();})()"
                if jsRes is not missing value and jsRes is not "" then
                    return u & tab & nm & tab & jsRes
                end if
            end try
            return u & tab & nm & tab & jsState & tab & jsElapsed & tab & jsDur & tab & jsChan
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
        // Strip leading unread notification count like "(3) Video Title - YouTube"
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

    /// Crops YouTube's 4:3 letterboxed `hqdefault.jpg` (480x360) to crisp edge-to-edge 16:9 (480x270).
    static func cropToWidescreenIfLetterboxed(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }
        let w = cg.width
        let h = cg.height
        // hqdefault.jpg is 480x360 (aspect 1.333) with 45px black bars top & bottom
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
