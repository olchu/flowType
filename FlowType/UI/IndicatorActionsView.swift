import Combine
import SwiftUI

/// Something to do instead of the dictation, picked from the bubbles round
/// the indicator: point at one while recording and let the key go.
enum IndicatorAction: Hashable {
    /// Pastes the last dictation again, as ⌃⌥V does.
    case pasteLast
    /// Takes the last dictation back out, as «отмени» does.
    case takeBack
    case history
    /// Recognises the last dictation again with another model and puts the
    /// new text in place of the old.
    case redo(TranscriptionProfile)

    var title: String {
        switch self {
        case .pasteLast: "Paste last"
        case .takeBack: "Take back last"
        case .history: "History"
        case .redo(let profile): "Redo with \(profile.modelName)"
        }
    }

    var symbol: String {
        switch self {
        case .pasteLast: "doc.on.clipboard"
        case .takeBack: "delete.backward"
        case .history: "clock.arrow.circlepath"
        case .redo: "waveform"
        }
    }

    /// Two letters on a model's bubble, to tell several apart.
    var badge: String? {
        guard case .redo(let profile) = self else { return nil }
        return switch profile {
        case .fast: "Ti"
        case .balanced: "Tu"
        case .accurate: "L3"
        case .parakeet: "Pk"
        case .gigaAM: "Gi"
        }
    }
}

@MainActor
final class IndicatorActionsModel: ObservableObject {
    @Published var actions: [IndicatorAction] = []
    /// Where each bubble sits from the indicator's centre, in screen
    /// orientation: y grows upward.
    @Published var offsets: [CGPoint] = []
    @Published var isOpen = false
    @Published var highlighted: IndicatorAction?
    /// The indicator's colours, one per bubble in turn: the Aurora's palette,
    /// or the waves' and dots' colour.
    @Published var colors: [Color] = [.blue]
}

/// The bubbles round the indicator, fanned out in a half circle on the side
/// away from the screen's edge. The one pointed at swells and says what it
/// does.
struct IndicatorActionsView: View {
    /// Room for up to eight bubbles and the label beside the outermost; the
    /// panel is transparent and lets clicks through.
    static let size = CGSize(width: 640, height: 640)
    static let bubbleSize: CGFloat = 34
    /// How near the pointer has to be to a bubble's centre to pick it.
    static let pickRadius: CGFloat = 24

    @ObservedObject var model: IndicatorActionsModel

    /// From one bubble's centre to the next: room for one swollen under
    /// the pointer and a gap.
    private static let spacing = bubbleSize * 1.22 + 6

    /// Where `count` bubbles sit from the indicator's centre, in screen
    /// orientation, fanned over the indicator, or under it unless `upward`;
    /// and how far out they are. Just clear of the drawing at its loudest,
    /// unless that half circle is too short for them kept apart; then as
    /// far out as it takes.
    static func layout(count: Int, reach: CGFloat, upward: Bool) -> (offsets: [CGPoint], radius: CGFloat) {
        let nearest = reach + bubbleSize / 2 + 6
        var radius = nearest
        var step = 2 * asin(min(1, Double(spacing / (2 * nearest))))
        if count > 1, step * Double(count - 1) > .pi {
            step = .pi / Double(count - 1)
            radius = spacing / (2 * CGFloat(sin(step / 2)))
        }
        let offsets = (0..<count).map { index in
            let angle = Double.pi / 2 + step * Double(count - 1) / 2 - step * Double(index)
            let y = radius * CGFloat(sin(angle))
            return CGPoint(x: radius * CGFloat(cos(angle)), y: upward ? y : -y)
        }
        return (offsets, radius)
    }

    var body: some View {
        ZStack {
            ForEach(Array(zip(model.actions, model.offsets).enumerated()), id: \.element.0) { index, item in
                let (action, offset) = item
                let isHighlighted = model.highlighted == action
                Bubble(action: action, tint: tint(at: index), palette: model.colors, isHighlighted: isHighlighted)
                    .scaleEffect(model.isOpen ? (isHighlighted ? 1.22 : 1) : 0.2)
                    .opacity(model.isOpen ? 1 : 0)
                    // Out of the big bubble, like drops; SwiftUI's y grows
                    // downward.
                    .offset(x: model.isOpen ? offset.x : 0, y: model.isOpen ? -offset.y : 0)
                    .animation(
                        model.isOpen
                            ? .spring(response: 0.34, dampingFraction: 0.62).delay(Double(index) * 0.03)
                            : .easeIn(duration: 0.14),
                        value: model.isOpen
                    )
                    .animation(.spring(response: 0.22, dampingFraction: 0.6), value: isHighlighted)
            }
            if model.isOpen, let action = model.highlighted, let index = model.actions.firstIndex(of: action), index < model.offsets.count {
                let offset = model.offsets[index]
                let length = max(hypot(offset.x, offset.y), 1)
                // Further out along the same line, past the bubble.
                let labelDistance = Self.bubbleSize / 2 + 20
                Text(action.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.97))
                    // As the live words: readable on any background without
                    // a plate.
                    .modifier(FloatingWords(isOn: true))
                    .fixedSize()
                    .offset(
                        x: offset.x + offset.x / length * labelDistance,
                        y: -(offset.y + offset.y / length * labelDistance)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(.easeOut(duration: 0.14), value: model.highlighted)
    }

    private func tint(at index: Int) -> Color {
        model.colors[index % model.colors.count]
    }
}

/// A small glass bubble like the Aurora's: dark glass round a glow in the
/// indicator's colours, lit from the upper left. Pointed at, it glows.
private struct Bubble: View {
    let action: IndicatorAction
    let tint: Color
    let palette: [Color]
    let isHighlighted: Bool

    private var size: CGFloat { IndicatorActionsView.bubbleSize }

    var body: some View {
        ZStack {
            // The glow round it, brighter when pointed at.
            Circle()
                .fill(tint)
                .blur(radius: isHighlighted ? 11 : 8)
                .opacity(isHighlighted ? 0.8 : 0.3)
                .scaleEffect(isHighlighted ? 1.35 : 1.1)

            // Dark glass with the colour glowing up from inside.
            Circle()
                .fill(RadialGradient(
                    colors: [tint.opacity(isHighlighted ? 0.85 : 0.55), Color(white: 0.05).opacity(0.9)],
                    center: UnitPoint(x: 0.55, y: 0.68),
                    startRadius: 0,
                    endRadius: size * 0.62
                ))
            // A faint swirl of the whole palette, as the Aurora's smoke.
            Circle()
                .fill(AngularGradient(colors: palette + palette.prefix(1), center: .center))
                .opacity(isHighlighted ? 0.4 : 0.22)
                .blur(radius: 5)
                .clipShape(Circle())

            // The rim: light at the upper left, the colour at the lower right.
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.8), .white.opacity(0.06), tint.opacity(0.7)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            // The highlight on the glass.
            Ellipse()
                .fill(.white.opacity(0.5))
                .frame(width: size * 0.34, height: size * 0.18)
                .rotationEffect(.degrees(-30))
                .blur(radius: 1.2)
                .offset(x: -size * 0.17, y: -size * 0.24)

            icon
                .foregroundStyle(.white.opacity(0.96))
                .shadow(color: .black.opacity(0.6), radius: 2, y: 0.5)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var icon: some View {
        if let badge = action.badge {
            VStack(spacing: -1) {
                Image(systemName: action.symbol)
                    .font(.system(size: 9, weight: .semibold))
                Text(badge)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
            }
        } else {
            Image(systemName: action.symbol)
                .font(.system(size: 14, weight: .semibold))
        }
    }
}
