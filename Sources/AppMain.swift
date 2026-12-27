import AppKit

final class AirIslandAppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: IslandWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Accessory app: no Dock icon, lives seamlessly in the notch + subtle menu bar icon
        NSApp.setActivationPolicy(.accessory)
        windowController = IslandWindowController()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct AirIslandMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AirIslandAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
