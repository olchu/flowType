import AppKit
import Combine
import SwiftUI

/// The words heard so far, shown next to the indicator while recording.
@MainActor
final class LivePreviewModel: ObservableObject {
    @Published var text = ""
    /// The Aurora palette's colours while the Aurora is up: the words then
    /// gather out of smoke and dissolve into it, as the bubble does. Nil for
    /// the other styles, whose words simply fade.
    @Published var smokeColors: [Color]?
}

/// One line of the last words on a dark glass capsule. The capsule widens
/// smoothly as the words grow and never narrows while it is up, so it keeps
/// still through pauses. Once full, the line holds only the last whole words
/// that fit: the oldest goes before it could be cut by the edge, and the
/// line slides left as one into its room. With the Aurora there is no
/// capsule: the words hang in the air over a soft shadow, each new word
/// gathers out of a puff of smoke, the oldest slides on left past the line's
/// start and dissolves into smoke, and when the recording stops the whole
/// line rises off as smoke, which shows against any background.
struct LivePreviewView: View {
    /// The panel's fixed frame: the line along its bottom, room above it for
    /// the smoke to rise into, on its right for the newest word, which
    /// slides in from past the line's end, and on its left for the oldest,
    /// which slides on past the line's start as it dissolves.
    static let size = CGSize(width: 760, height: lineAreaHeight + 48)
    /// The strip at the bottom of the panel the capsule sits in.
    static let lineAreaHeight: CGFloat = 44
    private static let maxTextWidth: CGFloat = 420
    /// The widest the capsule gets; the rest of the panel's width is room
    /// for words coming and going, which may hang off the screen.
    static let widestLine = maxTextWidth + 32
    private static let capsuleHeight: CGFloat = 33
    private static let fontSize: CGFloat = 14
    private static let font = Font.system(size: fontSize, weight: .medium)
    /// The same font for measuring the words before they're laid out; it
    /// measures within a point of SwiftUI's layout.
    private static let measuringFont = NSFont.systemFont(ofSize: fontSize, weight: .medium)
    /// Room around the words for their shadow.
    private static let edge: CGFloat = 10
    private static let maximumGhosts = 4

    /// The leaving line is gone by then, and the next one starts narrow.
    private static let resetDelay: Duration = .milliseconds(1100)
    /// The line sliding left into the room of the words that went: a
    /// critically damped spring, which starts gently, and which a slide
    /// coming before the last is done adds to without a jolt, keeping its
    /// speed, so quick words make one glide rather than a run of steps.
    private static let slide = Animation.spring(response: 0.45, dampingFraction: 1)

    @ObservedObject var model: LivePreviewModel
    /// The line's width: the widest the words have been, up to the maximum.
    @State private var lineWidth: CGFloat = 0
    /// The last dictation's line is on its way out; the next one starts over.
    @State private var hasLeft = false
    /// The words on the line.
    @State private var shown: [String] = []
    /// The newest words, each still gathering into its place; the line
    /// draws them apart until they have.
    @State private var arrivals: [Arrival] = []
    /// The width of every word that has left the start of the line in this
    /// dictation. The words are drawn this far right, at once, so they stay
    /// where they were when some leave ...
    @State private var droppedWidth: CGFloat = 0
    /// ... and the line slides this far left, following it with the spring.
    /// While it catches up, the words glide into the room.
    @State private var scrolled: CGFloat = 0
    /// Words that left the start of the line, going on left as they dissolve.
    @State private var ghosts: [Ghost] = []
    /// Numbers the ghosts and the arrivals.
    @State private var nextID = 0

    var body: some View {
        ZStack {
            if !model.text.isEmpty {
                if model.smokeColors == nil {
                    capsule
                        .transition(.opacity)
                }
                line
                    .transition(model.smokeColors.map { .smoke(colors: $0) } ?? .opacity)
            }
        }
        .font(Self.font)
        .foregroundStyle(.white.opacity(0.95))
        .frame(width: Self.size.width, height: Self.lineAreaHeight)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .bottom)
        // The first words come quickly, so the line keeps up with the voice;
        // the smoke takes its time only on the way out, after the dictation.
        .animation(.easeOut(duration: model.text.isEmpty && model.smokeColors != nil ? 1.0 : 0.2), value: model.text.isEmpty)
        .onChange(of: model.text, initial: true) { _, text in
            show(text)
        }
        .onChange(of: model.text.isEmpty) { _, isEmpty in
            // The next dictation starts narrow. Reset once the leaving words
            // are gone, so they keep their place on the way out, or as soon
            // as the next dictation's words come.
            guard isEmpty else { return }
            hasLeft = true
            Task {
                try? await Task.sleep(for: Self.resetDelay)
                guard model.text.isEmpty else { return }
                reset()
            }
        }
    }

    private func reset() {
        hasLeft = false
        lineWidth = 0
        shown = []
        arrivals = []
        droppedWidth = 0
        scrolled = 0
        ghosts = []
    }

    /// Dark glass behind the words, apart from them: the smoke can't be
    /// drawn from a view the window server blurs.
    private var capsule: some View {
        ZStack {
            GlassBackground()
            // Dark enough to read over a white page too.
            Color.black.opacity(0.4)
        }
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
        }
        .frame(width: lineWidth + Self.widestLine - Self.maxTextWidth, height: Self.capsuleHeight)
    }

    /// The words from the left, so a new one shows as the capsule widens:
    /// the settled ones in one piece, and each newest one over its place
    /// until it has gathered into it. The words that left go on along with
    /// the slide, from where they were.
    private var line: some View {
        let settled = arrivals.map(\.index).min() ?? shown.count
        return ZStack(alignment: .leading) {
            ZStack(alignment: .leading) {
                LineText(shown.prefix(settled).joined(separator: " "), floats: model.smokeColors != nil)
                ForEach(arrivals) { arrival in
                    ArrivingWordView(text: shown[arrival.index], seed: Float(arrival.id % 97), colors: model.smokeColors)
                        .offset(x: Self.position(of: arrival.index, in: shown))
                }
            }
            .offset(x: droppedWidth)
            ForEach(ghosts) { ghost in
                GhostView(ghost: ghost, colors: model.smokeColors)
            }
        }
        .padding(Self.edge)
        .offset(x: -scrolled)
        .frame(width: lineWidth + 2 * Self.edge, alignment: .leading)
    }

    /// Puts the last whole words of `text` that fit on the line. When some
    /// left its start, they rise off it as a ghost, and the rest are drawn
    /// where they were and slide left into the room.
    private func show(_ text: String) {
        // The leaving line keeps its words on the way out.
        guard !text.isEmpty else { return }
        if hasLeft {
            reset()
        }
        let (fitting, isCut) = Self.fittingEnd(of: text)
        let previous = shown
        shown = fitting

        // How many words went from the line's start: the first place the
        // new words go on from, checked over two words so a word that
        // repeats doesn't fool it. Only a full line loses words; one that
        // doesn't go on from anywhere was rewritten by the recogniser.
        let dropped = isCut
            ? previous.indices.first { start in
                fitting.starts(with: previous[start..<min(previous.count, start + 2)])
            } ?? 0
            : 0
        // Words past the ones already on the line gather into their places;
        // a word the recogniser only rewrote changes where it is.
        let staying = previous.count - dropped
        arrivals = arrivals.compactMap { arrival in
            let index = arrival.index - dropped
            return index >= 0 && index < fitting.count ? Arrival(id: arrival.id, index: index) : nil
        }
        if !previous.isEmpty, staying < fitting.count {
            for index in staying..<fitting.count where !arrivals.contains(where: { $0.index == index }) {
                welcome(at: index)
            }
        }

        if dropped > 0 {
            let distance = Self.position(of: dropped, in: previous)
            releaseGhost(of: previous.prefix(dropped).joined(separator: " "), at: droppedWidth)
            // Without an animation, so the words that stay are drawn where
            // they were; the slide follows.
            droppedWidth += distance
            withAnimation(Self.slide) {
                scrolled += distance
            }
        }

        let width = min(Self.measuredWidth(of: shown.joined(separator: " ")), Self.maxTextWidth)
        let target = max(lineWidth, width)
        guard target != lineWidth else { return }
        // The first words open the capsule at their size; it fades in.
        withAnimation(lineWidth == 0 ? nil : .smooth(duration: 0.2)) {
            lineWidth = target
        }
    }

    /// The word at `index` gathers into its place, then joins the line.
    private func welcome(at index: Int) {
        let id = nextID
        nextID += 1
        arrivals.append(Arrival(id: id, index: index))
        Task {
            try? await Task.sleep(for: .seconds(ArrivingWordView.duration + 0.02))
            arrivals.removeAll { $0.id == id }
        }
    }

    /// Where the word at `index` starts on the line.
    private static func position(of index: Int, in words: [String]) -> CGFloat {
        guard index > 0, index < words.count else { return 0 }
        let word = words[index]
        return measuredWidth(of: words.prefix(index + 1).joined(separator: " ")) - measuredWidth(of: word)
    }

    /// The words that left the start of the line take off from where they
    /// were, in the same update that takes them off it.
    private func releaseGhost(of text: String, at origin: CGFloat) {
        let id = nextID
        nextID += 1
        // A few at a time are plenty to look at, and each one is shaded.
        ghosts = ghosts.suffix(Self.maximumGhosts - 1) + [Ghost(id: id, text: text, origin: origin)]
        Task {
            try? await Task.sleep(for: .seconds(GhostView.duration + 0.05))
            ghosts.removeAll { $0.id == id }
        }
    }

    /// The last whole words of `text` that fit on the line, and whether any
    /// were left out; a single word too long for it is shown whole anyway.
    private static func fittingEnd(of text: String) -> (words: [String], isCut: Bool) {
        let all = TranscriptText.words(in: text)
        // A little short of the maximum, as SwiftUI may lay the words out a
        // hair wider than they measure.
        let limit = maxTextWidth - 4
        var count = min(all.count, 1)
        while count < all.count, measuredWidth(of: all.suffix(count + 1).joined(separator: " ")) <= limit {
            count += 1
        }
        return (Array(all.suffix(count)), count < all.count)
    }

    private static func measuredWidth(of text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: measuringFont]).width
    }
}

/// A word still gathering into its place at the end of the line.
private struct Arrival: Identifiable {
    let id: Int
    /// Its place among the words on the line.
    let index: Int
}

/// A new word gathering out of a puff of the palette's smoke and settling
/// down into its place, or fading up into it without the Aurora.
private struct ArrivingWordView: View {
    /// In seconds.
    static let duration = 0.3

    let text: String
    let seed: Float
    let colors: [Color]?
    @State private var progress: Double = 1

    var body: some View {
        LineText(text, floats: colors != nil)
            .modifier(SmokeOrFade(progress: progress, colors: colors, seed: seed, rise: 10))
            .offset(y: colors == nil ? 4 * progress : 0)
            .onAppear {
                withAnimation(.easeOut(duration: Self.duration)) {
                    progress = 0
                }
            }
    }
}

/// Words that left the start of the full line.
private struct Ghost: Identifiable {
    let id: Int
    let text: String
    /// Where they were on the line, in the coordinates the line slides in.
    let origin: CGFloat
}

/// A ghost going on left past the start of the line with the line's slide,
/// a little further as it drifts, and dissolving into smoke on the way, or
/// fading without the Aurora. It keeps level with the line: the new words
/// gather from above, the old ones leave along it.
private struct GhostView: View {
    /// In seconds.
    static let duration = 1.1
    /// How much further left it drifts as it dissolves.
    private static let drift: CGFloat = 16

    let ghost: Ghost
    let colors: [Color]?
    @State private var progress: Double = 0

    var body: some View {
        LineText(ghost.text, floats: colors != nil)
            .modifier(SmokeOrFade(progress: progress, colors: colors, seed: Float(ghost.id % 97), rise: 0))
            .offset(x: ghost.origin - Self.drift * progress)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.easeOut(duration: colors == nil ? 0.3 : Self.duration)) {
                    progress = 1
                }
            }
    }
}

/// Words on the line at their natural width, floating with the Aurora.
private struct LineText: View {
    let text: String
    let floats: Bool

    init(_ text: String, floats: Bool) {
        self.text = text
        self.floats = floats
    }

    var body: some View {
        Text(text)
            .lineLimit(1)
            .fixedSize()
            .modifier(FloatingWords(isOn: floats))
    }
}

/// Smoke in the palette's `colors` with the Aurora, a plain fade without.
private struct SmokeOrFade: ViewModifier {
    let progress: Double
    let colors: [Color]?
    let seed: Float
    let rise: CGFloat

    func body(content: Content) -> some View {
        if let colors {
            content.modifier(SmokeDissolve(progress: progress, colors: colors, seed: seed, rise: rise))
        } else {
            content.opacity(1 - progress)
        }
    }
}

/// White words that read over any background without a capsule, like
/// subtitles: a tight dark shadow for the letters and a soft one around them.
/// Dissolving, the shadow takes the palette's colours and glows.
private struct FloatingWords: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content
                .shadow(color: .black.opacity(0.75), radius: 1.5, y: 1)
                .shadow(color: .black.opacity(0.5), radius: 7)
        } else {
            content
        }
    }
}

/// Dissolves the view into rising smoke as `progress` goes from 0 to 1;
/// run backwards, it gathers out of smoke and settles into place.
private struct SmokeDissolve: ViewModifier, Animatable {
    var progress: Double
    var colors: [Color]
    var seed: Float
    /// How far it rises on the way out.
    var rise: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let tints = colors.count == 3 ? colors : [.white, .white, .white]
        let progress = Float(progress)
        let seed = seed
        return content
            // Room for the drift and the blur.
            .padding(16)
            .visualEffect { content, _ in
                content.layerEffect(
                    ShaderLibrary.smokeDissolve(
                        .boundingRect, .float(progress), .float(seed),
                        .color(tints[0]), .color(tints[1]), .color(tints[2])
                    ),
                    maxSampleOffset: CGSize(width: 26, height: 26),
                    isEnabled: progress > 0
                )
            }
            .padding(-16)
            // Smoke spreads as it rises, or every way where it doesn't.
            .scaleEffect(1 + 0.15 * CGFloat(progress), anchor: rise > 0 ? .bottom : .center)
            .offset(y: -rise * CGFloat(progress))
    }
}

extension AnyTransition {
    /// Leaves as smoke rising off the line, and arrives the opposite way.
    fileprivate static func smoke(colors: [Color]) -> AnyTransition {
        .modifier(
            active: SmokeDissolve(progress: 1, colors: colors, seed: 11, rise: 30),
            identity: SmokeDissolve(progress: 0, colors: colors, seed: 11, rise: 30)
        )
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
