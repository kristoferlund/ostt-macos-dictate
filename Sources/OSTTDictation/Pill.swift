import AppKit
import SwiftUI

/// The recording pill at the bottom of the screen: cancel on the left, a live
/// level meter, and a check on the right that stops recording and
/// transcribes. While OSTT transcribes, the meter becomes a travelling wave
/// and the check a spinner. It never takes focus, so the text lands in the
/// app being dictated into.
@MainActor
final class Pill {
    private let dictation: Dictation
    private var panel: NSPanel?

    init(dictation: Dictation) {
        self.dictation = dictation
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + 24))
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let view = FirstClickHostingView(rootView: PillView(dictation: dictation))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }
}

/// Buttons work on the first click, without the panel becoming key.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PillView: View {
    @ObservedObject var dictation: Dictation

    private var recording: Bool { dictation.phase == .recording }

    var body: some View {
        HStack(spacing: 9) {
            if dictation.phase == .copied {
                Label("Copied · ⌘V to paste", systemImage: "checkmark")
                    .font(.callout.weight(.medium))
                    .frame(height: 24)
                    .padding(.horizontal, 8)
            } else {
                RoundButton(symbol: "xmark", help: "Cancel") { dictation.cancel() }
                Meter(levels: dictation.levels, recording: recording)
                if recording {
                    RoundButton(symbol: "checkmark", help: "Stop and transcribe") { dictation.stop() }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 24, height: 24)
                }
            }
        }
        .padding(5)
        .background(VisualEffect().clipShape(Capsule()))
        .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        .padding(14)
    }
}

private struct RoundButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.primary.opacity(hover ? 0.2 : 0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

private struct Meter: View {
    let levels: [Float]
    let recording: Bool

    var body: some View {
        TimelineView(.animation(paused: recording)) { timeline in
            HStack(spacing: 3) {
                ForEach(0..<Dictation.meterBars, id: \.self) { index in
                    Capsule()
                        .fill(.primary)
                        .frame(width: 3, height: max(3, 17 * level(index, timeline.date)))
                        // Older bars fade a little, so the meter reads left to right.
                        .opacity(recording ? 0.35 + 0.65 * Double(index + 1) / Double(Dictation.meterBars) : 0.6)
                }
            }
            .frame(height: 17)
            .animation(recording ? .easeOut(duration: 0.08) : nil, value: levels)
        }
    }

    private func level(_ index: Int, _ date: Date) -> CGFloat {
        guard recording else {
            let phase = date.timeIntervalSinceReferenceDate / 1.4
            let x = 2 * Double.pi * (phase - Double(index) / Double(Dictation.meterBars))
            return CGFloat(0.15 + 0.3 * (0.5 + 0.5 * sin(x)))
        }
        // Empty on the left until there is enough history to fill the meter.
        let offset = Dictation.meterBars - levels.count
        return index < offset ? 0 : CGFloat(levels[index - offset])
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
