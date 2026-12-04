import AppKit
import SwiftUI

/// Small floating capsule near the bottom of the screen that shows what the app is doing.
/// It never takes focus, so the text still goes to the app you were typing in.
@MainActor
final class OverlayModel: ObservableObject {
    enum Phase: Equatable {
        case listening
        case transcribing
        case message(String, isError: Bool)
    }

    @Published var phase: Phase = .listening
    @Published var level: Float = 0
    /// Live preview text while listening; kept on screen while the final text is computed.
    @Published var text = ""
}

@MainActor
final class OverlayController {
    let model = OverlayModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 140),
                        styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: OverlayView(model: model))
    }

    func show(_ phase: OverlayModel.Phase, autoHideAfter seconds: Double? = nil) {
        hideWork?.cancel()
        model.phase = phase
        if !panel.isVisible { position() }
        panel.orderFrontRegardless()
        if let seconds {
            let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    func hide() {
        hideWork?.cancel()
        panel.orderOut(nil)
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 60))
    }
}

private struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 10) {
                icon
                Text(label)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isPlaceholder ? .secondary : .primary)
                    .lineLimit(3)
                    .truncationMode(.head)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: 600)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.15)))
            .animation(.easeOut(duration: 0.15), value: model.text)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var isPlaceholder: Bool {
        switch model.phase {
        case .listening, .transcribing: return model.text.isEmpty
        case .message: return false
        }
    }

    @ViewBuilder private var icon: some View {
        switch model.phase {
        case .listening:
            LevelBars(level: model.level)
        case .transcribing:
            ProgressView().controlSize(.small)
        case .message(_, let isError):
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
        }
    }

    private var label: String {
        switch model.phase {
        case .listening: return model.text.isEmpty ? tr("正在听…", "Listening…") : model.text
        case .transcribing: return model.text.isEmpty ? tr("识别中…", "Transcribing…") : model.text
        case .message(let text, _): return text
        }
    }
}

private struct LevelBars: View {
    var level: Float
    private let weights: [Float] = [0.5, 0.8, 1.0, 0.8, 0.5]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.red)
                    .frame(width: 3, height: CGFloat(4 + 16 * min(1, level * 12 * weights[i])))
            }
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}
