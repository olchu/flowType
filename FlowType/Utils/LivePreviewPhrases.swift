import Foundation

/// The live words of a model that doesn't stream, kept across pauses. The
/// phrase being spoken is decoded again and again; a pause keeps its words,
/// and the next phrase is decoded on its own, from the pause on. A phrase
/// longer than the window is decoded from its end, so a decode takes the
/// same time however long the dictation runs.
nonisolated struct LivePreviewPhrases {
    enum Step: Equatable {
        /// Nothing new to hear.
        case wait
        /// Decode the audio, without its first word when the window was cut
        /// out of a longer phrase and may start mid-word.
        case decode(dropsFirstWord: Bool)
    }

    /// A decode covers at most this much of the end of a phrase.
    static let window: TimeInterval = 8
    /// Silence this long ends a phrase.
    private static let pause: TimeInterval = 0.7
    /// Kept words beyond these are past the line's start; dropping them
    /// keeps the joins short however long the dictation runs.
    private static let keptWords = 40

    /// Where the audio to look at starts, in seconds of the recording.
    private(set) var phraseStart: TimeInterval = 0
    /// Words of the phrases before the last pause.
    private var kept = ""
    /// Words of the phrase being spoken, as last decoded.
    private var phrase = ""
    /// Whether there's speech the last decode hasn't heard.
    private var hasNewSpeech = false

    /// What to do with `audio`, the recording from `phraseStart` on, or its
    /// last `window` seconds, which ends `end` seconds into the recording.
    mutating func step(for audio: RecordedAudio, endingAt end: TimeInterval) -> Step {
        // Too little audio to hold speech counts as silence.
        let isPaused = !audio.suffix(from: audio.duration - Self.pause).containsLikelySpeech
        if isPaused, !hasNewSpeech {
            // Silence since the last decode: the phrase is done.
            if !phrase.isEmpty {
                kept = TranscriptText.words(in: TranscriptText.joined(prefix: kept, continuation: phrase))
                    .suffix(Self.keptWords)
                    .joined(separator: " ")
                phrase = ""
            }
            // The next phrase starts after the silence, but a pause's worth
            // stays in view, so there is always enough audio to hear speech in.
            phraseStart = max(phraseStart, end - Self.pause)
            return .wait
        }
        // A pause that follows speech gets one more decode, for its last words.
        hasNewSpeech = !isPaused
        return .decode(dropsFirstWord: end - audio.duration > phraseStart + 0.05)
    }

    /// Takes the words the last decode heard in the phrase, and returns the
    /// whole line.
    mutating func heard(_ text: String) -> String {
        phrase = text
        return TranscriptText.joined(prefix: kept, continuation: phrase)
    }
}
