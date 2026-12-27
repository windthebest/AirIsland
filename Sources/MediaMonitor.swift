import AppKit
import Combine
import Foundation

struct NowPlayingTrack: Equatable {
    var title: String
    var artist: String
    var album: String
    var appName: String
    var trackID: String
    var isPlaying: Bool
    var duration: Double
    var elapsed: Double
    var artwork: NSImage?

    var isEmpty: Bool { title.isEmpty && artist.isEmpty }
    var cacheKey: String {
        if !trackID.isEmpty { return trackID }
        return "\(appName)|\(artist)|\(title)|\(album)"
    }

    static func == (lhs: NowPlayingTrack, rhs: NowPlayingTrack) -> Bool {
        lhs.title == rhs.title &&
        lhs.artist == rhs.artist &&
        lhs.album == rhs.album &&
        lhs.appName == rhs.appName &&
        lhs.trackID == rhs.trackID &&
        lhs.isPlaying == rhs.isPlaying &&
        Int(lhs.duration) == Int(rhs.duration) &&
        lhs.artwork === rhs.artwork
    }
}

/// Bridges Apple Music & Spotify DistributedNotifications plus MediaRemote universal media commands,
/// with automatic album-cover resolution via Spotify oEmbed and iTunes Search API fallback.
final class MediaMonitor: ObservableObject {
    @Published var track = NowPlayingTrack(
        title: "",
        artist: "",
        album: "",
        appName: "",
        trackID: "",
        isPlaying: false,
        duration: 0,
        elapsed: 0,
        artwork: nil
    )

    // MediaRemote dynamic function pointers (universal Play/Pause/Next/Prev)
    private var mrHandle: UnsafeMutableRawPointer?
    private typealias MRSendCommandFunc = @convention(c) (UInt32, CFDictionary?) -> Bool
    private typealias MRGetNowPlayingInfoFunc = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private typealias MRRegisterNotifFunc = @convention(c) (DispatchQueue) -> Void

    private var sendCommandFn: MRSendCommandFunc?
    private var getNowPlayingFn: MRGetNowPlayingInfoFunc?
    private var registerNotifFn: MRRegisterNotifFunc?

    // MRCommand constants
    private let kMRTogglePlayPause: UInt32 = 2
    private let kMRNextTrack: UInt32 = 4
    private let kMRPreviousTrack: UInt32 = 5

    private var observers: [NSObjectProtocol] = []
    private var mrPollTimer: Timer?

    // Artwork cache & in-flight deduplication
    private let artworkCache = NSCache<NSString, NSImage>()
    private var inFlightKeys = Set<String>()
    private var activeTrackKey: String = ""

    private lazy var urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration: cfg)
    }()

    init() {
        artworkCache.countLimit = 80
        loadMediaRemote()
        registerDistributedNotifications()
        fetchMediaRemoteInfo()

        // Smooth elapsed-time ticker & periodic MediaRemote sync
        mrPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.track.isPlaying && self.track.duration > 0 {
                self.track.elapsed = min(self.track.duration, self.track.elapsed + 1.0)
            }
            self.fetchMediaRemoteInfo()
        }
    }

    deinit {
        mrPollTimer?.invalidate()
        for obs in observers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        if let h = mrHandle {
            dlclose(h)
        }
    }

    private func loadMediaRemote() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        mrHandle = handle

        if let sym = dlsym(handle, "MRMediaRemoteSendCommand") {
            sendCommandFn = unsafeBitCast(sym, to: MRSendCommandFunc.self)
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
            self?.handleDistributedPlayerInfo(note.userInfo, appName: "Music")
        }
        observers.append(musicObs)

        let spotifyObs = dnc.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleDistributedPlayerInfo(note.userInfo, appName: "Spotify")
        }
        observers.append(spotifyObs)
    }

    private func handleDistributedPlayerInfo(_ info: [AnyHashable: Any]?, appName: String) {
        guard let info else { return }
        let state = (info["Player State"] as? String ?? "").lowercased()
        if state == "stopped" {
            self.track.isPlaying = false
            return
        }

        let title = info["Name"] as? String ?? ""
        let artist = info["Artist"] as? String ?? ""
        let album = info["Album"] as? String ?? ""
        let trackID = info["Track ID"] as? String ?? ""
        let isPlaying = (state == "playing")

        // Normalize duration to seconds (both Music "Total Time" and Spotify "Duration" are in ms)
        var duration: Double = 0
        if let totalMs = info["Total Time"] as? NSNumber {
            let v = totalMs.doubleValue
            duration = v > 10000 ? v / 1000.0 : v
        } else if let durNum = info["Duration"] as? NSNumber {
            let v = durNum.doubleValue
            duration = v > 10000 ? v / 1000.0 : v
        }
        let elapsed = (info["Playback Position"] as? NSNumber)?.doubleValue ?? 0

        let newTrackKey = !trackID.isEmpty ? trackID : "\(appName)|\(artist)|\(title)|\(album)"
        let changedTrack = (newTrackKey != activeTrackKey) || (title != track.title || artist != track.artist)
        activeTrackKey = newTrackKey

        // Reuse cached cover immediately if we already fetched it for this track
        var resolvedArtwork: NSImage? = changedTrack ? nil : track.artwork
        if let cached = artworkCache.object(forKey: newTrackKey as NSString) {
            resolvedArtwork = cached
        }

        self.track = NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            appName: appName,
            trackID: trackID,
            isPlaying: isPlaying,
            duration: duration,
            elapsed: elapsed,
            artwork: resolvedArtwork
        )

        // Fetch artwork whenever we don't have one yet (not only on track change)
        if resolvedArtwork == nil && (!trackID.isEmpty || !title.isEmpty) {
            let directURL = (info["Artwork URL"] as? String).flatMap(URL.init(string:))
            resolveArtwork(
                forKey: newTrackKey,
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
        guard !inFlightKeys.contains(key) else { return }
        inFlightKeys.insert(key)

        // 1. Direct artwork URL if provided by notification
        if let directURL {
            downloadImage(from: directURL, forKey: key) { [weak self] success in
                if !success {
                    self?.resolveViaSpotifyOrITunes(forKey: key, spotifyURI: spotifyURI, title: title, artist: artist, album: album)
                }
            }
            return
        }

        // 2. Spotify oEmbed (using Track ID URI) -> iTunes Search fallback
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

    /// Converts "spotify:track:<id>" / "spotify:episode:<id>" / "https://open.spotify.com/..." into a clean open.spotify.com URL.
    private func spotifyWebURL(from uri: String) -> String? {
        if uri.hasPrefix("https://open.spotify.com/") {
            return uri
        }
        // Format: spotify:track:6rqhFgbbKwnb9MLmUQDhG6 (or spotify:local:... which has no oEmbed)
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
            self.downloadImage(from: thumbURL, forKey: key, completion: completion)
        }.resume()
    }

    private func fetchITunesArtwork(title: String, artist: String, album: String, forKey key: String) {
        let query = [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
        guard !query.isEmpty else {
            finishInFlight(key: key)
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
            finishInFlight(key: key)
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
                self?.finishInFlight(key: key)
                return
            }
            let artHiRes = art100.replacingOccurrences(of: "100x100bb", with: "600x600bb")
            guard let imgURL = URL(string: artHiRes) ?? URL(string: art100) else {
                self.finishInFlight(key: key)
                return
            }
            self.downloadImage(from: imgURL, forKey: key) { _ in }
        }.resume()
    }

    private func downloadImage(from url: URL, forKey key: String, completion: @escaping (Bool) -> Void) {
        urlSession.dataTask(with: url) { [weak self] data, _, error in
            guard let self, error == nil, let data, let image = NSImage(data: data) else {
                DispatchQueue.main.async {
                    self?.finishInFlight(key: key)
                    completion(false)
                }
                return
            }
            DispatchQueue.main.async {
                self.artworkCache.setObject(image, forKey: key as NSString)
                self.finishInFlight(key: key)
                self.applyArtwork(image, forKey: key)
                completion(true)
            }
        }.resume()
    }

    private func applyArtwork(_ image: NSImage, forKey key: String) {
        guard activeTrackKey == key || track.cacheKey == key else { return }
        var updated = track
        updated.artwork = image
        track = updated
    }

    private func finishInFlight(key: String) {
        DispatchQueue.main.async { [weak self] in
            self?.inFlightKeys.remove(key)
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

            let sameSong = (title == self.track.title && artist == self.track.artist)
            let key = sameSong && !self.activeTrackKey.isEmpty
                ? self.activeTrackKey
                : "MR|\(artist)|\(title)|\(album)"
            self.activeTrackKey = key

            var artwork: NSImage? = sameSong ? self.track.artwork : self.artworkCache.object(forKey: key as NSString)
            if let artData = dict["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data,
               let img = NSImage(data: artData) {
                artwork = img
                self.artworkCache.setObject(img, forKey: key as NSString)
            }

            self.track = NowPlayingTrack(
                title: title,
                artist: artist,
                album: album,
                appName: self.track.appName.isEmpty ? "Now Playing" : self.track.appName,
                trackID: sameSong ? self.track.trackID : "",
                isPlaying: rate > 0.01,
                duration: duration,
                elapsed: elapsed,
                artwork: artwork
            )

            if artwork == nil {
                self.resolveArtwork(
                    forKey: key,
                    directURL: nil,
                    spotifyURI: nil,
                    title: title,
                    artist: artist,
                    album: album
                )
            }
        }
    }

    func togglePlayPause() {
        if let fn = sendCommandFn {
            _ = fn(kMRTogglePlayPause, nil)
        }
        track.isPlaying.toggle()
    }

    func nextTrack() {
        if let fn = sendCommandFn {
            _ = fn(kMRNextTrack, nil)
        }
    }

    func previousTrack() {
        if let fn = sendCommandFn {
            _ = fn(kMRPreviousTrack, nil)
        }
    }
}
