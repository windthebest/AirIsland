import AppKit
import Combine
import Foundation

struct NowPlayingTrack: Equatable {
    var title: String
    var artist: String
    var album: String
    var appName: String
    var isPlaying: Bool
    var duration: Double
    var elapsed: Double
    var artwork: NSImage?

    var isEmpty: Bool { title.isEmpty && artist.isEmpty }

    static func == (lhs: NowPlayingTrack, rhs: NowPlayingTrack) -> Bool {
        lhs.title == rhs.title &&
        lhs.artist == rhs.artist &&
        lhs.album == rhs.album &&
        lhs.appName == rhs.appName &&
        lhs.isPlaying == rhs.isPlaying &&
        Int(lhs.duration) == Int(rhs.duration)
    }
}

/// Bridges Apple Music & Spotify DistributedNotifications plus MediaRemote universal media commands.
final class MediaMonitor: ObservableObject {
    @Published var track = NowPlayingTrack(
        title: "",
        artist: "",
        album: "",
        appName: "",
        isPlaying: false,
        duration: 0,
        elapsed: 0,
        artwork: nil
    )

    // MediaRemote dynamic function pointers (for universal Play/Pause/Next/Prev across Safari, Music, Spotify, Chrome, etc.)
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

    init() {
        loadMediaRemote()
        registerDistributedNotifications()
        fetchMediaRemoteInfo()

        // Gentle periodic sync for MediaRemote / elapsed time when playing
        mrPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.track.isPlaying && self.track.duration > 0 {
                self.track.elapsed = min(self.track.duration, self.track.elapsed + 1.5)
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

        // Listen for MediaRemote info-changed notification too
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

        // Apple Music
        let musicObs = dnc.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleDistributedPlayerInfo(note.userInfo, appName: "Music")
        }
        observers.append(musicObs)

        // Spotify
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
        let isPlaying = (state == "playing")

        // Music sends Total Time in ms; Spotify sends Duration in seconds
        var duration: Double = 0
        if let totalMs = info["Total Time"] as? Double {
            duration = totalMs > 10000 ? totalMs / 1000.0 : totalMs
        } else if let dur = info["Duration"] as? Double {
            duration = dur
        }
        let elapsed = (info["Playback Position"] as? Double) ?? 0

        let changedTrack = (title != track.title || artist != track.artist)
        var newArtwork = changedTrack ? nil : track.artwork

        // Spotify sometimes includes an Artwork URL string
        if changedTrack, let artURLStr = info["Artwork URL"] as? String, let url = URL(string: artURLStr) {
            fetchArtworkAsync(from: url)
        } else if changedTrack && appName == "Music" {
            newArtwork = NSWorkspace.shared.icon(forFile: "/System/Applications/Music.app")
        }

        self.track = NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            appName: appName,
            isPlaying: isPlaying,
            duration: duration,
            elapsed: elapsed,
            artwork: newArtwork
        )
    }

    private func fetchArtworkAsync(from url: URL) {
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                self?.track.artwork = image
            }
        }.resume()
    }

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

            var artwork: NSImage? = self.track.artwork
            if let artData = dict["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data,
               let img = NSImage(data: artData) {
                artwork = img
            } else if title != self.track.title {
                artwork = nil
            }

            self.track = NowPlayingTrack(
                title: title,
                artist: artist,
                album: album,
                appName: self.track.appName.isEmpty ? "Now Playing" : self.track.appName,
                isPlaying: rate > 0.01,
                duration: duration,
                elapsed: elapsed,
                artwork: artwork
            )
        }
    }

    func togglePlayPause() {
        if let fn = sendCommandFn {
            _ = fn(kMRTogglePlayPause, nil)
        }
        // Optimistic visual flip; real state syncs immediately via notifications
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
