import AppKit
import CoreGraphics

/// Computes the exact physical notch geometry on Apple Silicon MacBooks
/// using public NSScreen auxiliary top-left/top-right areas (no private APIs required).
struct NotchGeometry: Equatable {
    let screenFrame: CGRect
    let notchRect: CGRect       // In AppKit global screen coordinates (origin bottom-left)
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasPhysicalNotch: Bool

    static let fallbackNotchWidth: CGFloat = 185.0
    static let fallbackNotchHeight: CGFloat = 33.5

    /// Finds the built-in notched screen (or falls back to NSScreen.main).
    static func detect() -> NotchGeometry {
        let screens = NSScreen.screens
        // Prefer the built-in display that has a physical notch (safeAreaInsets.top > 0)
        let targetScreen = screens.first(where: { screen in
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
                return CGDisplayIsBuiltin(num) != 0
            }
            return false
        }) ?? screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? screens.first

        guard let screen = targetScreen else {
            let fallbackScreen = CGRect(x: 0, y: 0, width: 1710, height: 1107)
            let rect = CGRect(
                x: (fallbackScreen.width - fallbackNotchWidth) / 2,
                y: fallbackScreen.height - fallbackNotchHeight,
                width: fallbackNotchWidth,
                height: fallbackNotchHeight
            )
            return NotchGeometry(
                screenFrame: fallbackScreen,
                notchRect: rect,
                notchWidth: fallbackNotchWidth,
                notchHeight: fallbackNotchHeight,
                hasPhysicalNotch: false
            )
        }

        let frame = screen.frame
        let topInset = screen.safeAreaInsets.top

        if topInset > 0,
           let leftArea = screen.auxiliaryTopLeftArea,
           let rightArea = screen.auxiliaryTopRightArea {
            let notchMinX = leftArea.maxX
            let notchMaxX = rightArea.minX
            let width = max(140, notchMaxX - notchMinX)
            let height = topInset
            let notchRect = CGRect(
                x: notchMinX,
                y: frame.maxY - height,
                width: width,
                height: height
            )
            return NotchGeometry(
                screenFrame: frame,
                notchRect: notchRect,
                notchWidth: width,
                notchHeight: height,
                hasPhysicalNotch: true
            )
        }

        // Fallback if display has no physical notch (e.g., external monitor or clamshell)
        let menuBarHeight = max(28, frame.maxY - screen.visibleFrame.maxY)
        let width = fallbackNotchWidth
        let height = min(34, max(28, menuBarHeight))
        let notchRect = CGRect(
            x: frame.midX - width / 2,
            y: frame.maxY - height,
            width: width,
            height: height
        )
        return NotchGeometry(
            screenFrame: frame,
            notchRect: notchRect,
            notchWidth: width,
            notchHeight: height,
            hasPhysicalNotch: false
        )
    }
}
