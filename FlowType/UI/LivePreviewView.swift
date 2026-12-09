import AppKit
import Combine
import SwiftUI

/// The words heard so far, shown next to the indicator while recording.
@MainActor
final class LivePreviewModel: ObservableObject {
    @Published var text = ""
}

/// One line of the last words on a dark glass capsule. The capsule widens
/// smoothly as the words grow and never narrows while it is up, so it keeps
/// still through pauses; once full, the line keeps its end in view and the
/// oldest words fade out at the left.
struct LivePreviewView: View {
    /// The panel's fixed frame; the capsule sits in its middle.
    static let size = CGSize(width: 480, height: 44)
    private static let maxTextWidth: CGFloat = 420

    @ObservedObject var model: LivePreviewModel
    /// The words' natural width.
    @State private var textWidth: CGFloat = 0
    /// The line's width: the widest the words have been, up to the maximum.
    @State private var lineWidth: CGFloat = 0

    private var overflows: Bool {
        textWidth > Self.maxTextWidth
    }

    var body: some View {
        ZStack {
            if !model.text.isEmpty {
                line
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background {
                        ZStack {
                            GlassBackground()
                            // Dark enough to read over a white page too.
                            Color.black.opacity(0.4)
                        }
                        .clipShape(Capsule())
                    }
                    .overlay {
                        Capsule()
                            .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                    }
                    .transition(.opacity)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(.easeOut(duration: 0.2), value: model.text.isEmpty)
        .onChange(of: model.text.isEmpty) { _, isEmpty in
            // The next dictation starts narrow again.
            if isEmpty {
                lineWidth = 0
                textWidth = 0
            }
        }
    }

    /// The words at their natural width, from the left while they fit, so a
    /// new word shows as the capsule widens; past the maximum the line
    /// scrolls left to keep its end in view. At the maximum both alignments
    /// put the words in the same place, so nothing jumps.
    private var line: some View {
        Text(model.text)
            .lineLimit(1)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                let scrolls = width > Self.maxTextWidth && textWidth > Self.maxTextWidth
                withAnimation(scrolls ? .smooth(duration: 0.3) : nil) {
                    textWidth = width
                }
                let target = min(max(lineWidth, width), Self.maxTextWidth)
                guard target != lineWidth else { return }
                // The first words open the capsule at their size; it fades in.
                withAnimation(lineWidth == 0 ? nil : .smooth(duration: 0.35)) {
                    lineWidth = target
                }
            }
            // Moved by the animated width rather than aligned to the
            // trailing edge, so the scroll animates.
            .offset(x: overflows ? lineWidth - textWidth : 0)
            .frame(width: lineWidth, alignment: .leading)
            .clipped()
            .mask {
                LinearGradient(
                    stops: [.init(color: overflows ? .clear : .black, location: 0), .init(color: .black, location: 0.16)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
    }
}

/// Blurs whatever is behind the panel, as HUD windows do.
private struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

#Preview {
    let model = LivePreviewModel()
    model.text = "давай встретимся в среду после обеда и всё обсудим, а потом решим, что делать дальше"
    return LivePreviewView(model: model)
        .padding()
        .background(.gray)
}
