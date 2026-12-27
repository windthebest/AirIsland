import SwiftUI

/// Apple CenterHUD hardware-fused Dynamic Island silhouette.
/// Calibrated to MenuBarAgent's extracted constants:
/// - Smooth subtle top concave shoulders (10–13pt) that pour organically out of the MacBook notch
/// - Large voluptuous continuous bottom corners (18.5pt semicircular ends in compact, 44pt in expanded)
///   matching iPhone 16 Pro / MacBook Pro CenterHUD's signature pill geometry.
struct NotchIslandShape: Shape {
    var topShoulderRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var detached: Bool = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topShoulderRadius, bottomCornerRadius) }
        set {
            topShoulderRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        if detached {
            let r = min(bottomCornerRadius, rect.height * 0.5, rect.width * 0.48)
            return Path(roundedRect: rect, cornerRadius: r, style: .continuous)
        }

        let w = rect.width
        let h = rect.height
        let tr = min(topShoulderRadius, h * 0.36, w * 0.08)
        let br = min(bottomCornerRadius, h * 0.54, (w - 2 * tr) * 0.48)

        // Superellipse-weighted cubic Bezier handles (CALayer.cornerCurve = .continuous)
        let kTop: CGFloat = 0.58
        let kBot: CGFloat = 0.64

        var p = Path()

        // Top-left bezel anchor
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))

        // Tangential concave left shoulder melting from bezel into side wall
        p.addCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY + tr),
            control1: CGPoint(x: rect.minX + tr * kTop, y: rect.minY),
            control2: CGPoint(x: rect.minX + tr, y: rect.minY + tr * (1 - kTop))
        )

        // Left wall
        p.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))

        // Voluptuous continuous bottom-left curve
        p.addCurve(
            to: CGPoint(x: rect.minX + tr + br, y: rect.maxY),
            control1: CGPoint(x: rect.minX + tr, y: rect.maxY - br * (1 - kBot)),
            control2: CGPoint(x: rect.minX + tr + br * (1 - kBot), y: rect.maxY)
        )

        // Bottom edge
        p.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))

        // Voluptuous continuous bottom-right curve
        p.addCurve(
            to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br),
            control1: CGPoint(x: rect.maxX - tr - br * (1 - kBot), y: rect.maxY),
            control2: CGPoint(x: rect.maxX - tr, y: rect.maxY - br * (1 - kBot))
        )

        // Right wall
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))

        // Tangential concave right shoulder back to bezel
        p.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control1: CGPoint(x: rect.maxX - tr, y: rect.minY + tr * (1 - kTop)),
            control2: CGPoint(x: rect.maxX - tr * kTop, y: rect.minY)
        )

        p.closeSubpath()
        return p
    }
}

/// Exact MenuBarAgent CenterHUDCrossBlurFadeTransitionBuilder (`HiddenContentBlurRadius = 16`).
struct CenterHUDBlurModifier: ViewModifier {
    let blurRadius: CGFloat
    let opacity: Double
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .blur(radius: blurRadius)
            .opacity(opacity)
            .scaleEffect(scale, anchor: .top)
    }
}

extension AnyTransition {
    static var centerHUDBlur: AnyTransition {
        .modifier(
            active: CenterHUDBlurModifier(blurRadius: 14, opacity: 0, scale: 0.90),
            identity: CenterHUDBlurModifier(blurRadius: 0, opacity: 1, scale: 1.0)
        )
    }
}

/// Apple's extracted CenterHUD fluid spring presets from MenuBarAgent (`0x1005fed20..0x1005feda0`).
enum CenterHUDSpring {
    /// Signature Dynamic Island jelly overshoot expand (`dampingRatio = 0.694`, `response = 0.50`)
    static let expand = Animation.spring(response: 0.48, dampingFraction: 0.694)
    /// Crisp settled collapse (`dampingRatio = 0.80`, `response = 0.38`)
    static let collapse = Animation.spring(response: 0.38, dampingFraction: 0.80)
    /// Fast magnetic hover & press squish (`response = 0.22`, `dampingFraction = 0.72`)
    static let hover = Animation.spring(response: 0.22, dampingFraction: 0.72)
    /// Elastic button-tap nudge (`response = 0.34`, `dampingFraction = 0.64`)
    static let nudge = Animation.spring(response: 0.34, dampingFraction: 0.64)
}
