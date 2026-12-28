import AppKit
import Combine
import Foundation

struct NowPlayingTrack: Equatable {
    var title: String
    var artist: String
    var album: String
    var appName: String
    var trackID: String
    var sourceBundleID: String
    var isVideo: Bool
    var isPlaying: Bool
    var duration: Double
    var elapsed: Double
    var elapsedTimestamp: Date = Date()
    var artwork: NSImage?

    var isEmpty: Bool { title.isEmpty && artist.isEmpty }
    var cacheKey: String {
        if !trackID.isEmpty { return trackID }
        return "\(appName)|\(artist)|\(title)|\(album)"
    }

    /// Computes live elapsed position mathematically without needing a 1Hz `@Published` timer!
    func currentElapsed(at now: Date = Date()) -> Double {
        guard isPlaying else { return max(0, elapsed) }
        let live = elapsed + max(0, now.timeIntervalSince(elapsedTimestamp))
        return duration > 0 ? min(duration, live) : live
    }

    static func == (lhs: NowPlayingTrack, rhs: NowPlayingTrack) -> Bool {
        lhs.title == rhs.title &&
        lhs.artist == rhs.artist &&
        lhs.album == rhs.album &&
        lhs.appName == rhs.appName &&
        lhs.trackID == rhs.trackID &&
        lhs.sourceBundleID == rhs.sourceBundleID &&
        lhs.isVideo == rhs.isVideo &&
        lhs.isPlaying == rhs.isPlaying &&
        Int(lhs.duration) == Int(rhs.duration) &&
        lhs.artwork === rhs.artwork
    }
}

/// Bridges Apple Music, Spotify, YouTube (Safari/Chrome/Arc/Brave/Edge/etc.), and MediaRemote
/// universal media commands, with automatic cover/thumbnail resolution via:
/// - Spotify oEmbed
/// - YouTube oEmbed + 16:9 `i.ytimg.com` thumbnails
/// - iTunes Search API fallback
final class MediaMonitor: ObservableObject {
    @Published var track = NowPlayingTrack(
        title: "",
        artist: "",
        album: "",
        appName: "",
        trackID: "",
        sourceBundleID: "",
        isVideo: false,
        isPlaying: false,
        duration: 0,
        elapsed: 0,
        artwork: nil
    )

    // Independent source slots so Spotify/Music and YouTube arbitrate cleanly
    private var primaryAppTrack: NowPlayingTrack?
    private var youtubeTrack: NowPlayingTrack?
    private var lastActiveSource: SourceKind = .primaryApp
    private var lastDedicatedAppActivityDate: Date = .distantPast
    private var lastTransportCommandDate: Date = .distantPast
    private var spotifySyncWork: DispatchWorkItem?
    private var spotifyAutomationDenied = false

    private enum SourceKind {
        case primaryApp
        case youtube
    }

    // MediaRemote dynamic function pointers (universal Play/Pause/Next/Prev/Seek)
    private var mrHandle: UnsafeMutableRawPointer?
    private typealias MRSendCommandFunc = @convention(c) (UInt32, CFDictionary?) -> Bool
    private typealias MRSetElapsedTimeFunc = @convention(c) (Double) -> Void
    private typealias MRGetNowPlayingInfoFunc = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private typealias MRRegisterNotifFunc = @convention(c) (DispatchQueue) -> Void

    private var sendCommandFn: MRSendCommandFunc?
    private var setElapsedTimeFn: MRSetElapsedTimeFunc?
    private var getNowPlayingFn: MRGetNowPlayingInfoFunc?
    private var registerNotifFn: MRRegisterNotifFunc?
    private var playbackPositionOptionKey: String = "kMRMediaRemoteOptionPlaybackPosition"

    private let kMRTogglePlayPause: UInt32 = 2
    private let kMRNextTrack: UInt32 = 4
    private let kMRPreviousTrack: UInt32 = 5
    private let kMRChangePlaybackPosition: UInt32 = 24

    private var observers: [NSObjectProtocol] = []
    private let youtubeMonitor = YouTubeMonitor()

    // Bounded Retina-downscaled artwork & YouTube metadata caches
    private let artworkCache = NSCache<NSString, NSImage>()
    private var ytMetaCache: [String: (title: String, author: String)] = [:]
    private var inFlightArtworkKeys = Set<String>()
    private var inFlightYTMetaIDs = Set<String>()

    private lazy var urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.urlCache = URLCache(memoryCapacity: 2 * 1024 * 1024, diskCapacity: 8 * 1024 * 1024)
        return URLSession(configuration: cfg)
    }()

    init() {
        artworkCache.countLimit = 30
        artworkCache.totalCostLimit = 4 * 1024 * 1024
        loadMediaRemote()
        registerDistributedNotifications()
        startYouTubeMonitor()
        fetchMediaRemoteInfo()
    }

    deinit {
        youtubeMonitor.stop()
        for obs in observers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        if let h = mrHandle {
            dlclose(h)
        }
    }

    // MARK: - Source Arbitration

    private func publishBestTrack() {
        let chosen: NowPlayingTrack?
        let ytPlaying = youtubeTrack?.isPlaying == true
        let appPlaying = primaryAppTrack?.isPlaying == true

        if appPlaying && !ytPlaying {
            chosen = primaryAppTrack
        } else if ytPlaying && !appPlaying {
            chosen = youtubeTrack
        } else if appPlaying && ytPlaying {
            chosen = (lastActiveSource == .youtube) ? youtubeTrack : primaryAppTrack
        } else {
            chosen = (lastActiveSource == .youtube) ? (youtubeTrack ?? primaryAppTrack) : (primaryAppTrack ?? youtubeTrack)
        }

        if let chosen {
            let now = Date()
            if chosen != track || abs(chosen.currentElapsed(at: now) - track.currentElapsed(at: now)) >= 2.5 {
                track = chosen
            }
        } else if !track.isEmpty {
            track = NowPlayingTrack(
                title: "",
                artist: "",
                album: "",
                appName: "",
                trackID: "",
                sourceBundleID: "",
                isVideo: false,
                isPlaying: false,
                duration: 0,
                elapsed: 0,
                artwork: nil
            )
        }
    }

    // MARK: - YouTube Browser Integration

    private func startYouTubeMonitor() {
        let isPlayingNow = primaryAppTrack?.isPlaying == true
        // Treat Spotify/Music as recently active for 3.5s after any notification or skip command
        // so brief pause/buffer transitions during rapid double-skips never trigger YouTube takeover!
        youtubeMonitor.isDedicatedMusicAppPlaying = { [weak self] in
            guard let self else { return false }
            if self.primaryAppTrack?.isPlaying == true { return true }
            let now = Date()
            if now.timeIntervalSince(self.lastDedicatedAppActivityDate) < 3.5 { return true }
            if now.timeIntervalSince(self.lastTransportCommandDate) < 3.5 && self.lastActiveSource == .primaryApp { return true }
            return false
        }
        _ = isPlayingNow
        youtubeMonitor.onUpdate = { [weak self] state in
            self?.handleYouTubeUpdate(state)
        }
        youtubeMonitor.start()
    }

    private func handleYouTubeUpdate(_ state: YouTubePlaybackState?) {
        guard let state else {
            if youtubeTrack != nil {
                youtubeTrack = nil
                publishBestTrack()
            }
            return
        }

        let key = "yt:\(state.videoID)"
        let cachedMeta = ytMetaCache[state.videoID]
        let displayTitle = cachedMeta?.title ?? state.title
        let displayChannel: String
        if !state.channel.isEmpty {
            displayChannel = state.channel
        } else if let author = cachedMeta?.author, !author.isEmpty {
            displayChannel = author
        } else {
            displayChannel = state.isMusic ? "YouTube Music" : "YouTube · \(state.browserName)"
        }

        let cachedImg = artworkCache.object(forKey: key as NSString)
        let prev = youtubeTrack
        let wasYTPlaying = prev?.isPlaying == true
        let changedYTVideo = prev?.trackID != key
        let resolvedArtwork = cachedImg ?? (prev?.trackID == key ? prev?.artwork : nil)

        youtubeTrack = NowPlayingTrack(
            title: displayTitle,
            artist: displayChannel,
            album: state.browserName,
            appName: state.isMusic ? "YouTube Music" : "YouTube",
            trackID: key,
            sourceBundleID: state.browserBundleID,
            isVideo: !state.isMusic,
            isPlaying: state.isPlaying,
            duration: state.duration,
            elapsed: state.elapsed,
            artwork: resolvedArtwork
        )

        // Only promote YouTube to active source when it genuinely starts playing or switches video
        // (and not while Spotify/Music is in a skip/buffer transition)
        let dedicatedBusy = (primaryAppTrack?.isPlaying == true) ||
            (Date().timeIntervalSince(lastDedicatedAppActivityDate) < 3.5) ||
            (Date().timeIntervalSince(lastTransportCommandDate) < 3.5 && lastActiveSource == .primaryApp)
        if state.isPlaying && !dedicatedBusy && (!wasYTPlaying || changedYTVideo || primaryAppTrack == nil) {
            lastActiveSource = .youtube
        }
        publishBestTrack()

        if cachedMeta == nil {
            fetchYouTubeOEmbed(videoID: state.videoID)
        }
        if resolvedArtwork == nil {
            fetchYouTubeThumbnail(videoID: state.videoID, key: key)
        }
    }

    private func fetchYouTubeOEmbed(videoID: String) {
        guard !inFlightYTMetaIDs.contains(videoID) else { return }
        inFlightYTMetaIDs.insert(videoID)

        var comps = URLComponents(string: "https://www.youtube.com/oembed")
        comps?.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoID)"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = comps?.url else {
            inFlightYTMetaIDs.remove(videoID)
            return
        }

        urlSession.dataTask(with: url) { [weak self] data, response, error in
            guard let self else { return }
            defer {
                DispatchQueue.main.async { self.inFlightYTMetaIDs.remove(videoID) }
            }
            guard error == nil,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }
            let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let author = (json["author_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty || !author.isEmpty else { return }

            DispatchQueue.main.async {
                if self.ytMetaCache.count >= 60 {
                    self.ytMetaCache.removeAll(keepingCapacity: true)
                }
                self.ytMetaCache[videoID] = (title: title, author: author)
                let key = "yt:\(videoID)"
                if var cur = self.youtubeTrack, cur.trackID == key {
                    if !title.isEmpty { cur.title = title }
                    if !author.isEmpty { cur.artist = author }
                    self.youtubeTrack = cur
                    self.publishBestTrack()
                }
            }
        }.resume()
    }

    private func fetchYouTubeThumbnail(videoID: String, key: String) {
        if let cached = artworkCache.object(forKey: key as NSString) {
            applyArtwork(cached, forKey: key)
            return
        }
        guard !inFlightArtworkKeys.contains(key) else { return }
        inFlightArtworkKeys.insert(key)

        // mqdefault.jpg is native 16:9 (320x180) with zero letterbox bars and guaranteed on all videos
        guard let mqURL = URL(string: "https://i.ytimg.com/vi/\(videoID)/mqdefault.jpg") else {
            finishInFlightArtwork(key: key)
            return
        }

        downloadImage(from: mqURL, forKey: key, cropYouTubeLetterbox: false) { [weak self] success in
            if !success, let hqURL = URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg") {
                self?.downloadImage(from: hqURL, forKey: key, cropYouTubeLetterbox: true) { _ in }
            }
        }
    }

    // MARK: - MediaRemote + Distributed Notifications (Apple Music & Spotify)

    private func loadMediaRemote() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        mrHandle = handle

        if let sym = dlsym(handle, "MRMediaRemoteSendCommand") {
            sendCommandFn = unsafeBitCast(sym, to: MRSendCommandFunc.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteSetElapsedTime") {
            setElapsedTimeFn = unsafeBitCast(sym, to: MRSetElapsedTimeFunc.self)
        }
        if let sym = dlsym(handle, "kMRMediaRemoteOptionPlaybackPosition") {
            let cfPtr = sym.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee
            if let key = cfPtr?.takeUnretainedValue() as String? {
                playbackPositionOptionKey = key
            }
        }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
            getNowPlayingFn = unsafeBitCast(sym, to: MRGetNowPlayingInfoFunc.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications") {
            registerNotifFn = unsafeBitCast(sym, to: MRRegisterNotifFunc.self)
            registerNotifFn?(DispatchQueue.main)
        }

        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("kMRMediaRemoteNowPlayingInfoDidChangeNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.fetchMediaRemoteInfo()
        }
    }

    private func registerDistributedNotifications() {
        let dnc = DistributedNotificationCenter.default()

        let musicObs = dnc.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleDistributedPlayerInfo(note.userInfo, appName: "Music", bundleID: "com.apple.Music")
        }
        observers.append(musicObs)

        let spotifyObs = dnc.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleDistributedPlayerInfo(note.userInfo, appName: "Spotify", bundleID: "com.spotify.client")
        }
        observers.append(spotifyObs)
    }

    private func handleDistributedPlayerInfo(_ info: [AnyHashable: Any]?, appName: String, bundleID: String) {
        guard let info else { return }
        lastDedicatedAppActivityDate = Date()

        let state = (info["Player State"] as? String ?? "").lowercased()
        if state == "stopped" {
            // Ignore transient "stopped" blips during rapid double-skipping
            if Date().timeIntervalSince(lastTransportCommandDate) < 2.0 {
                return
            }
            primaryAppTrack?.isPlaying = false
            publishBestTrack()
            return
        }

        let rawTitle = (info["Name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawArtist = (info["Artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawAlbum = (info["Album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTrackID = (info["Track ID"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isPlaying = (state == "playing")

        // Never overwrite valid track metadata with empty buffering payloads during rapid skips
        if rawTitle.isEmpty && rawArtist.isEmpty {
            if var cur = primaryAppTrack {
                cur.isPlaying = isPlaying
                primaryAppTrack = cur
                if isPlaying { lastActiveSource = .primaryApp }
                publishBestTrack()
            }
            return
        }

        let title = rawTitle
        let artist = rawArtist
        let album = rawAlbum
        let trackID = rawTrackID

        var duration: Double = 0
        if let totalMs = info["Total Time"] as? NSNumber {
            let v = totalMs.doubleValue
            duration = v > 10000 ? v / 1000.0 : v
        } else if let durNum = info["Duration"] as? NSNumber {
            let v = durNum.doubleValue
            duration = v > 10000 ? v / 1000.0 : v
        }
        let elapsed = (info["Playback Position"] as? NSNumber)?.doubleValue ?? 0

        let key = !trackID.isEmpty ? trackID : "\(appName)|\(artist)|\(title)|\(album)"
        let prev = primaryAppTrack
        let sameTrack = (prev?.cacheKey == key)

        var resolvedArtwork: NSImage? = sameTrack ? prev?.artwork : nil
        if let cached = artworkCache.object(forKey: key as NSString) {
            resolvedArtwork = cached
        }

        primaryAppTrack = NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            appName: appName,
            trackID: trackID,
            sourceBundleID: bundleID,
            isVideo: false,
            isPlaying: isPlaying,
            duration: duration,
            elapsed: elapsed,
            artwork: resolvedArtwork
        )

        if isPlaying || Date().timeIntervalSince(lastTransportCommandDate) < 3.0 {
            lastActiveSource = .primaryApp
        }
        publishBestTrack()

        if resolvedArtwork == nil && (!trackID.isEmpty || !title.isEmpty) {
            let directURL = (info["Artwork URL"] as? String).flatMap(URL.init(string:))
            resolveArtwork(
                forKey: key,
                directURL: directURL,
                spotifyURI: appName == "Spotify" ? trackID : nil,
                title: title,
                artist: artist,
                album: album
            )
        }
    }

    // MARK: - Artwork Resolution Pipeline (Direct URL -> Spotify oEmbed -> iTunes Search API)

    private func resolveArtwork(
        forKey key: String,
        directURL: URL?,
        spotifyURI: String?,
        title: String,
        artist: String,
        album: String
    ) {
        if let cached = artworkCache.object(forKey: key as NSString) {
            applyArtwork(cached, forKey: key)
            return
        }
        guard !inFlightArtworkKeys.contains(key) else { return }
        inFlightArtworkKeys.insert(key)

        if let directURL {
            downloadImage(from: directURL, forKey: key, cropYouTubeLetterbox: false) { [weak self] success in
                if !success {
                    self?.resolveViaSpotifyOrITunes(forKey: key, spotifyURI: spotifyURI, title: title, artist: artist, album: album)
                }
            }
            return
        }
        resolveViaSpotifyOrITunes(forKey: key, spotifyURI: spotifyURI, title: title, artist: artist, album: album)
    }

    private func resolveViaSpotifyOrITunes(
        forKey key: String,
        spotifyURI: String?,
        title: String,
        artist: String,
        album: String
    ) {
        if let uri = spotifyURI, let spotifyWebURL = spotifyWebURL(from: uri) {
            fetchSpotifyOEmbedArtwork(webURL: spotifyWebURL, forKey: key) { [weak self] success in
                if !success {
                    self?.fetchITunesArtwork(title: title, artist: artist, album: album, forKey: key)
                }
            }
        } else {
            fetchITunesArtwork(title: title, artist: artist, album: album, forKey: key)
        }
    }

    private func spotifyWebURL(from uri: String) -> String? {
        if uri.hasPrefix("https://open.spotify.com/") { return uri }
        let parts = uri.split(separator: ":")
        guard parts.count >= 3, parts[0] == "spotify" else { return nil }
        let kind = String(parts[1])
        let id = String(parts[2])
        guard kind == "track" || kind == "episode" || kind == "album" else { return nil }
        return "https://open.spotify.com/\(kind)/\(id)"
    }

    private func fetchSpotifyOEmbedArtwork(webURL: String, forKey key: String, completion: @escaping (Bool) -> Void) {
        var comps = URLComponents(string: "https://open.spotify.com/oembed")
        comps?.queryItems = [URLQueryItem(name: "url", value: webURL)]
        guard let endpoint = comps?.url else {
            completion(false)
            return
        }

        urlSession.dataTask(with: endpoint) { [weak self] data, response, error in
            guard let self,
                  error == nil,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let thumbStr = json["thumbnail_url"] as? String,
                  let thumbURL = URL(string: thumbStr) else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            self.downloadImage(from: thumbURL, forKey: key, cropYouTubeLetterbox: false, completion: completion)
        }.resume()
    }

    private func fetchITunesArtwork(title: String, artist: String, album: String, forKey key: String) {
        let query = [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty else {
            finishInFlightArtwork(key: key)
            return
        }

        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = comps?.url else {
            finishInFlightArtwork(key: key)
            return
        }

        urlSession.dataTask(with: url) { [weak self] data, response, error in
            guard let self,
                  error == nil,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]],
                  let first = results.first,
                  let art100 = first["artworkUrl100"] as? String else {
                self?.finishInFlightArtwork(key: key)
                return
            }
            let artHiRes = art100.replacingOccurrences(of: "100x100bb", with: "600x600bb")
            guard let imgURL = URL(string: artHiRes) ?? URL(string: art100) else {
                self.finishInFlightArtwork(key: key)
                return
            }
            self.downloadImage(from: imgURL, forKey: key, cropYouTubeLetterbox: false) { _ in }
        }.resume()
    }

    /// Downscales artwork on a background thread to Retina display size (~180px max edge)
    /// to cut memory footprint by >15x with zero visual loss inside the Dynamic Island.
    private static func downscaleForIsland(_ image: NSImage, maxPixelEdge: CGFloat = 180) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        let longest = max(w, h)
        guard longest > maxPixelEdge, w > 0, h > 0 else { return image }

        let scale = maxPixelEdge / longest
        let tw = max(1, Int(round(w * scale)))
        let th = max(1, Int(round(h * scale)))
        guard let ctx = CGContext(
            data: nil,
            width: tw,
            height: th,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let scaled = ctx.makeImage() else { return image }
        return NSImage(cgImage: scaled, size: NSSize(width: CGFloat(tw) / 2.0, height: CGFloat(th) / 2.0))
    }

    private func downloadImage(
        from url: URL,
        forKey key: String,
        cropYouTubeLetterbox: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        urlSession.dataTask(with: url) { [weak self] data, response, error in
            guard let self,
                  error == nil,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data,
                  var image = NSImage(data: data) else {
                DispatchQueue.main.async {
                    self?.finishInFlightArtwork(key: key)
                    completion(false)
                }
                return
            }
            if cropYouTubeLetterbox {
                image = YouTubeMonitor.cropToWidescreenIfLetterboxed(image)
            }
            image = Self.downscaleForIsland(image)
            let estBytes = Int(image.size.width * image.size.height * 16)
            DispatchQueue.main.async {
                self.artworkCache.setObject(image, forKey: key as NSString, cost: max(4096, estBytes))
                self.finishInFlightArtwork(key: key)
                self.applyArtwork(image, forKey: key)
                completion(true)
            }
        }.resume()
    }

    private func applyArtwork(_ image: NSImage, forKey key: String) {
        if var cur = primaryAppTrack, cur.cacheKey == key {
            cur.artwork = image
            primaryAppTrack = cur
        }
        if var cur = youtubeTrack, cur.cacheKey == key {
            cur.artwork = image
            youtubeTrack = cur
        }
        publishBestTrack()
    }

    private func finishInFlightArtwork(key: String) {
        DispatchQueue.main.async { [weak self] in
            self?.inFlightArtworkKeys.remove(key)
        }
    }

    // MARK: - MediaRemote Sync & Universal Transport Controls

    private func fetchMediaRemoteInfo() {
        guard let getNowPlayingFn else { return }
        getNowPlayingFn(DispatchQueue.main) { [weak self] cfDict in
            guard let self, let dict = cfDict as? [String: Any], !dict.isEmpty else { return }
            let title = dict["kMRMediaRemoteNowPlayingInfoTitle"] as? String ?? ""
            let artist = dict["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? ""
            let album = dict["kMRMediaRemoteNowPlayingInfoAlbum"] as? String ?? ""
            let rate = dict["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double ?? 0
            let duration = dict["kMRMediaRemoteNowPlayingInfoDuration"] as? Double ?? 0
            let elapsed = dict["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double ?? 0

            guard !title.isEmpty || !artist.isEmpty else { return }

            let sameAsApp = (primaryAppTrack?.title == title && primaryAppTrack?.artist == artist)
            let key = sameAsApp ? (primaryAppTrack?.cacheKey ?? "MR|\(artist)|\(title)") : "MR|\(artist)|\(title)|\(album)"

            var artwork: NSImage? = sameAsApp ? primaryAppTrack?.artwork : artworkCache.object(forKey: key as NSString)
            if let artData = dict["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data,
               let rawImg = NSImage(data: artData) {
                let img = Self.downscaleForIsland(rawImg)
                artwork = img
                let estBytes = Int(img.size.width * img.size.height * 16)
                artworkCache.setObject(img, forKey: key as NSString, cost: max(4096, estBytes))
            }

            let playing = rate > 0.01
            primaryAppTrack = NowPlayingTrack(
                title: title,
                artist: artist,
                album: album,
                appName: sameAsApp ? (primaryAppTrack?.appName ?? "Now Playing") : "Now Playing",
                trackID: sameAsApp ? (primaryAppTrack?.trackID ?? "") : "",
                sourceBundleID: sameAsApp ? (primaryAppTrack?.sourceBundleID ?? "") : "",
                isVideo: false,
                isPlaying: playing,
                duration: duration,
                elapsed: elapsed,
                artwork: artwork
            )
            if playing { lastActiveSource = .primaryApp }
            publishBestTrack()

            if artwork == nil {
                resolveArtwork(forKey: key, directURL: nil, spotifyURI: nil, title: title, artist: artist, album: album)
            }
        }
    }

    func togglePlayPause() {
        lastTransportCommandDate = Date()
        if let fn = sendCommandFn {
            _ = fn(kMRTogglePlayPause, nil)
        }
        if lastActiveSource == .youtube {
            if var yt = youtubeTrack {
                yt.elapsed = yt.currentElapsed()
                yt.elapsedTimestamp = Date()
                yt.isPlaying.toggle()
                youtubeTrack = yt
            }
        } else {
            if var app = primaryAppTrack {
                app.elapsed = app.currentElapsed()
                app.elapsedTimestamp = Date()
                app.isPlaying.toggle()
                primaryAppTrack = app
            }
        }
        publishBestTrack()
    }

    func nextTrack() {
        lastTransportCommandDate = Date()
        if lastActiveSource == .primaryApp {
            lastDedicatedAppActivityDate = Date()
        }
        if let fn = sendCommandFn {
            _ = fn(kMRNextTrack, nil)
        }
        scheduleSpotifyResyncIfNeeded()
    }

    func previousTrack() {
        lastTransportCommandDate = Date()
        if lastActiveSource == .primaryApp {
            lastDedicatedAppActivityDate = Date()
        }
        if let fn = sendCommandFn {
            _ = fn(kMRPreviousTrack, nil)
        }
        scheduleSpotifyResyncIfNeeded()
    }

    /// Seeks the currently playing track/video to `seconds` across Spotify, Apple Music, YouTube, and MediaRemote.
    func seek(to seconds: Double) {
        guard track.duration > 0 else { return }
        let clamped = min(max(0, seconds), track.duration)
        let now = Date()
        lastTransportCommandDate = now

        if track.trackID.hasPrefix("yt:") {
            if var yt = youtubeTrack {
                yt.elapsed = clamped
                yt.elapsedTimestamp = now
                youtubeTrack = yt
            }
            track.elapsed = clamped
            track.elapsedTimestamp = now

            youtubeMonitor.seek(to: clamped, bundleID: track.sourceBundleID)
            sendMediaRemoteSeek(clamped)
            return
        }

        if var app = primaryAppTrack {
            app.elapsed = clamped
            app.elapsedTimestamp = now
            primaryAppTrack = app
        }
        track.elapsed = clamped
        track.elapsedTimestamp = now
        lastDedicatedAppActivityDate = now

        let bundleID = track.sourceBundleID
        if bundleID == "com.spotify.client" {
            sendMediaRemoteSeek(clamped)
            runPlayerSeekAppleScript(appName: "Spotify", seconds: clamped)
        } else if bundleID == "com.apple.Music" {
            sendMediaRemoteSeek(clamped)
            runPlayerSeekAppleScript(appName: "Music", seconds: clamped)
        } else {
            sendMediaRemoteSeek(clamped)
        }
    }

    private func sendMediaRemoteSeek(_ seconds: Double) {
        if let setElapsedTimeFn {
            setElapsedTimeFn(seconds)
        }
        if let sendCommandFn {
            let opts: NSDictionary = [playbackPositionOptionKey: NSNumber(value: seconds)]
            _ = sendCommandFn(kMRChangePlaybackPosition, opts as CFDictionary)
        }
    }

    private func runPlayerSeekAppleScript(appName: String, seconds: Double) {
        let secStr = String(format: "%.3f", seconds)
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", "tell application \"\(appName)\" to set player position to \(secStr)"]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
        }
    }

    /// Re-verifies the exact current track from Spotify 0.7s after rapid skips so dropped/out-of-order
    /// distributed notifications never leave the island showing the previous song.
    private func scheduleSpotifyResyncIfNeeded() {
        guard track.sourceBundleID == "com.spotify.client", !spotifyAutomationDenied else { return }
        spotifySyncWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.fetchSpotifyGroundTruth()
        }
        spotifySyncWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func fetchSpotifyGroundTruth() {
        let script = """
        tell application "Spotify"
            if player state is stopped then return ""
            set st to (player state as string)
            set nm to name of current track
            set ar to artist of current track
            set al to album of current track
            set tid to id of current track
            set dur to duration of current track
            set pos to player position
            set art to artwork url of current track
            return st & "|||" & nm & "|||" & ar & "|||" & al & "|||" & tid & "|||" & dur & "|||" & pos & "|||" & art
        end tell
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do { try proc.run() } catch { return }
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if err.contains("-1743") { spotifyAutomationDenied = true }
            return
        }
        guard let raw = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return }
        let f = raw.components(separatedBy: "|||")
        guard f.count >= 7 else { return }
        let info: [AnyHashable: Any] = [
            "Player State": f[0],
            "Name": f[1],
            "Artist": f[2],
            "Album": f[3],
            "Track ID": f[4],
            "Duration": NSNumber(value: Double(f[5]) ?? 0),
            "Playback Position": NSNumber(value: Double(f[6]) ?? 0),
            "Artwork URL": f.count > 7 ? f[7] : ""
        ]
        DispatchQueue.main.async { [weak self] in
            self?.handleDistributedPlayerInfo(info, appName: "Spotify", bundleID: "com.spotify.client")
        }
    }

    /// Brings the currently playing source app/browser (e.g., Chrome, Safari, Spotify, Music) to the front.
    func openSourceApp() {
        guard !track.sourceBundleID.isEmpty,
              let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == track.sourceBundleID }) else {
            return
        }
        app.activate()
    }
}
