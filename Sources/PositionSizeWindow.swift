import AppKit
import SwiftUI

/// Native dark floating panel for customizing AirIsland's screen location and scale,
/// with a one-click Reset to Default button.
struct PositionSizePanelView: View {
    @ObservedObject var vm: IslandViewModel
    var onClose: () -> Void

    private var horizontalRange: ClosedRange<Double> {
        let halfW = max(400, Double(vm.geometry.screenFrame.width) / 2.0 - 120.0)
        return -halfW...halfW
    }

    private var verticalRange: ClosedRange<Double> {
        let maxDrop = max(300, Double(vm.geometry.screenFrame.height) - 180.0)
        return -maxDrop...0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                Image(systemName: "capsule.tophalf.filled")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Text("Position & Size")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Text(vm.isFloatingDetached ? "Floating Pill" : "Notch Locked")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(vm.isFloatingDetached ? .cyan : .white.opacity(0.55))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.09), in: Capsule())
            }

            // Size / Scale Section
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Size")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                    Spacer()
                    Text("\(Int(round(vm.islandScale * 100)))%")
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(.white)
                }

                Slider(
                    value: Binding(
                        get: { Double(vm.islandScale) },
                        set: { vm.islandScale = CGFloat($0) }
                    ),
                    in: 0.75...1.40,
                    step: 0.01
                )
                .tint(.white)

                HStack(spacing: 6) {
                    sizePreset("Small", scale: 0.85)
                    sizePreset("Default", scale: 1.00)
                    sizePreset("Large", scale: 1.20)
                    Spacer()
                }
            }

            Divider().background(Color.white.opacity(0.12))

            // Position Section
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Drag Island Anywhere")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                        Text("Turn on to click and drag the island on screen")
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.48))
                    }
                    Spacer()
                    Toggle("", isOn: $vm.isRepositionMode)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                // Horizontal offset slider
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Horizontal (X)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.7))
                        Spacer()
                        Text("\(Int(round(vm.offsetX))) pt")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    Slider(
                        value: Binding(
                            get: { Double(vm.offsetX) },
                            set: { vm.offsetX = CGFloat($0) }
                        ),
                        in: horizontalRange
                    )
                    .tint(.white)
                }

                // Vertical offset slider (0 = flush at top bezel, negative = lower on screen)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Vertical (Y)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.7))
                        Spacer()
                        Text("\(Int(round(-vm.offsetY))) pt from top")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    Slider(
                        value: Binding(
                            get: { Double(-vm.offsetY) },
                            set: { vm.offsetY = CGFloat(-$0) }
                        ),
                        in: 0...(-verticalRange.lowerBound)
                    )
                    .tint(.white)
                }
            }

            Divider().background(Color.white.opacity(0.12))

            // Footer Actions: Reset to Default + Done
            HStack {
                Button {
                    vm.triggerHaptic(.alignment)
                    vm.resetPositionAndSize()
                } label: {
                    Label("Reset to Default", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.12), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    vm.isRepositionMode = false
                    onClose()
                } label: {
                    Text("Done")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(Color.white, in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .frame(width: 316)
        .background(Color(nsColor: NSColor(white: 0.11, alpha: 0.96)))
    }

    private func sizePreset(_ label: String, scale: CGFloat) -> some View {
        let isActive = abs(vm.islandScale - scale) < 0.015
        return Button {
            vm.triggerHaptic(.generic)
            withAnimation(CenterHUDSpring.hover) {
                vm.islandScale = scale
            }
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(isActive ? .black : .white.opacity(0.78))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isActive ? Color.white : Color.white.opacity(0.10), in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

final class PositionSizeWindowController: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    private weak var viewModel: IslandViewModel?

    init(viewModel: IslandViewModel) {
        self.viewModel = viewModel
    }

    func show() {
        guard let vm = viewModel else { return }

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let content = PositionSizePanelView(vm: vm) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingView(rootView: content)
        let fitting = hosting.fittingSize

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: fitting),
            styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = NSColor(white: 0.11, alpha: 1.0)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = hosting
        panel.delegate = self
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()

        self.window = panel
    }

    func close() {
        viewModel?.isRepositionMode = false
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        viewModel?.isRepositionMode = false
        window = nil
    }
}
