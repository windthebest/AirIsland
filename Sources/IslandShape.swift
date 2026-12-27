import SwiftUI

/// Apple CenterHUD hardware-fused Dynamic Island silhouette.
/// Uses cubic Bezier concave top shoulders (smooth C2-like bezel fusion) and
/// superellipse-weighted continuous bottom corners matching CALayer.cornerCurve = .continuous.
struct NotchIslandShape: Shape {
    var topShoulderRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topShoulderRadius, bottomCornerRadius) }
        set {
            topShoulderRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let tr = min(topShoulderRadius, h * 0.44, w * 0.14)
        let br = min(bottomCornerRadius, h * 0.62, (w - 2 * tr) * 0.46)

        // Apple continuous corner kappa (~0.62 for superellipse softness vs 0.55228 circular arc)
        let kTop: CGFloat = 0.60
        let kBot: CGFloat = 0.62

        var p = Path()

        // Top-left bezel anchor
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))

        // Smooth concave left shoulder curving tangentially from top bezel into vertical edge
        p.addCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY + tr),
            control1: CGPoint(x: rect.minX + tr * kTop, y: rect.minY),
            control2: CGPoint(x: rect.minX + tr, y: rect.minY + tr * (1 - kTop))
        )

        // Left vertical edge
        p.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))

        // Continuous bottom-left corner
        p.addCurve(
            to: CGPoint(x: rect.minX + tr + br, y: rect.maxY),
            control1: CGPoint(x: rect.minX + tr, y: rect.maxY - br * (1 - kBot)),
            control2: CGPoint(x: rect.minX + tr + br * (1 - kBot), y: rect.maxY)
        )

        // Bottom edge
        p.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))

        // Continuous bottom-right corner
        p.addCurve(
            to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br),
            control1: CGPoint(x: rect.maxX - tr - br * (1 - kBot), y: rect.maxY),
            control2: CGPoint(x: rect.maxX - tr, y: rect.maxY - br * (1 - kBot))
        )

        // Right vertical edge
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))

        // Smooth concave right shoulder curving back out to the top bezel
        p.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control1: CGPoint(x: rect.maxX - tr, y: rect.minY + tr * (1 - kTop)),
            control2: CGPoint(x: rect.maxX - tr * kTop, y: rect.minY)
        )

        p.closeSubpath()
        return p
    }
}

/// Replicates Apple's CenterHUDCrossBlurFadeTransitionBuilder (blur + opacity + subtle scale).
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
            active: CenterHUDBlurModifier(blurRadius: 9, opacity: 0, scale: 0.93),
            identity: CenterHUDBlurModifier(blurRadius: 0, opacity: 1, scale: 1.0)
        )
    }
}
