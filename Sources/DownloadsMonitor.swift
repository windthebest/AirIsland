import AppKit
import Combine
import Foundation

struct ActiveDownload: Equatable {
    let url: URL
    let displayName: String
    let bytesDownloaded: Int64
    let isComplete: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: max(0, bytesDownloaded), countStyle: .file)
    }
}

/// Event-driven `~/Downloads` watcher using `DispatchSourceFileSystemObject` (0% CPU when idle).
/// Detects active browser downloads (`.crdownload`, `.download`, `.part`) and shows a live
/// Dynamic Island activity pill + completion alert that reveals the file in Finder on tap.
final class DownloadsMonitor: ObservableObject {
    @Published private(set) var activeDownload: ActiveDownload?

    var onDownloadCompleted: ((ActiveDownload) -> Void)?

    private let downloadsURL: URL
    private let queue = DispatchQueue(label: "local.airisland.downloads", qos: .utility)
    private var dirFD: Int32 = -1
    private var dirSource: DispatchSourceFileSystemObject?
    private var sizePollTimer: DispatchSourceTimer?
    private var knownPartialNames = Set<String>()
    private var knownCompleteFiles = Set<String>()

    private static let partialExtensions: Set<String> = ["crdownload", "download", "part", "opdownload"]

    init() {
        downloadsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        seedInitialSnapshot()
        startWatching()
    }

    deinit {
        sizePollTimer?.cancel()
        dirSource?.cancel()
    }

    private func seedInitialSnapshot() {
        guard let items = try? FileManager.default.contentsOfDirectory(at: downloadsURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return
        }
        for url in items {
            let ext = url.pathExtension.lowercased()
            if Self.partialExtensions.contains(ext) {
                knownPartialNames.insert(url.lastPathComponent)
            } else {
                knownCompleteFiles.insert(url.lastPathComponent)
            }
        }
    }

    private func startWatching() {
        dirFD = open(downloadsURL.path, O_EVTONLY)
        guard dirFD >= 0 else { return }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFD,
            eventMask: [.write, .rename, .extend],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            self?.scanDownloads()
        }
        src.setCancelHandler { [weak self] in
            if let fd = self?.dirFD, fd >= 0 {
                close(fd)
                self?.dirFD = -1
            }
        }
        dirSource = src
        src.resume()
    }

    private func scanDownloads() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: downloadsURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var currentPartials: [(URL, Int64, Date)] = []
        var currentCompletes = Set<String>()
        var newestComplete: (URL, Int64, Date)?

        for url in items {
            let ext = url.pathExtension.lowercased()
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let modDate = vals?.contentModificationDate ?? .distantPast

            if Self.partialExtensions.contains(ext) {
                // Only treat recently touched partial files (< 2 minutes old) as live downloads
                if Date().timeIntervalSince(modDate) < 120 {
                    currentPartials.append((url, size, modDate))
                }
            } else {
                currentCompletes.insert(url.lastPathComponent)
                if !knownCompleteFiles.contains(url.lastPathComponent) && Date().timeIntervalSince(modDate) < 15 {
                    if newestComplete == nil || modDate > newestComplete!.2 {
                        newestComplete = (url, size, modDate)
                    }
                }
            }
        }

        let prevPartials = knownPartialNames
        knownPartialNames = Set(currentPartials.map { $0.0.lastPathComponent })
        knownCompleteFiles = currentCompletes

        if let newest = currentPartials.max(by: { $0.2 < $1.2 }) {
            let cleanName = newest.0.deletingPathExtension().lastPathComponent
            let dl = ActiveDownload(
                url: newest.0,
                displayName: cleanName.isEmpty ? newest.0.lastPathComponent : cleanName,
                bytesDownloaded: newest.1,
                isComplete: false
            )
            ensureSizePollerRunning()
            DispatchQueue.main.async { [weak self] in
                self?.activeDownload = dl
            }
        } else {
            stopSizePoller()
            DispatchQueue.main.async { [weak self] in
                if self?.activeDownload != nil {
                    self?.activeDownload = nil
                }
            }

            // If a partial download just disappeared and a new final file appeared, celebrate completion!
            if !prevPartials.isEmpty, let done = newestComplete {
                let completed = ActiveDownload(
                    url: done.0,
                    displayName: done.0.lastPathComponent,
                    bytesDownloaded: done.1,
                    isComplete: true
                )
                DispatchQueue.main.async { [weak self] in
                    self?.onDownloadCompleted?(completed)
                }
            }
        }
    }

    private func ensureSizePollerRunning() {
        guard sizePollTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.8, repeating: 0.8, leeway: .milliseconds(150))
        t.setEventHandler { [weak self] in
            self?.scanDownloads()
        }
        sizePollTimer = t
        t.resume()
    }

    private func stopSizePoller() {
        sizePollTimer?.cancel()
        sizePollTimer = nil
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
