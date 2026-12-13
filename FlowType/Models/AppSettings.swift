import Foundation

enum TranscriptionFinalizationMode: String, Codable, CaseIterable, Identifiable {
    case streamTail = "Stream + tail"
    case fullRecording = "Full recording"
    case streamOnly = "Stream only"

    var id: Self { self }

    var detail: String {
        switch self {
        case .streamTail:
            "Current mode. Keeps confirmed streaming text and re-decodes only the unconfirmed ending."
        case .fullRecording:
            "Baseline mode. Transcribes the whole recording after you release the hotkey."
        case .streamOnly:
            "Fastest mode. Uses only streaming text, so the final words may be less reliable."
        }
    }
}

enum TranscriptCleanupMode: String, Codable, CaseIterable, Identifiable {
    case localRules = "Local rules"
    case localLLM = "Local LLM"
    case externalLLM = "External LLM"
    case off = "Off"

    var id: Self { self }

    var detail: String {
        switch self {
        case .localRules:
            "Fast built-in cleanup for duplicate fragments and Whisper artifacts."
        case .localLLM:
            "Local rules plus an on-device model for punctuation and obvious recognition errors. Edits that add or drop words are rejected."
        case .externalLLM:
            "Local rules plus a model you connect, in the cloud or on this Mac, that also takes out repeats, false starts and slips you corrected. Edits that rewrite the dictation are rejected."
        case .off:
            "Keeps only the basic WhisperKit text cleanup. Text rules still apply."
        }
    }
}

enum CleanupLLMModel: String, Codable, CaseIterable, Identifiable {
    case qwen25_1_5B = "Qwen2.5 1.5B"
    case qwen35_2B = "Qwen3.5 2B"
    case qwen3_4B = "Qwen3 4B"
    case gemma4E2B = "Gemma 4 E2B"

    var id: Self { self }

    var detail: String {
        switch self {
        case .qwen25_1_5B:
            "0.9 GB. Fastest, weakest Russian; best for short phrases."
        case .qwen35_2B:
            "1.7 GB. Newer small model, noticeably better Russian."
        case .qwen3_4B:
            "2.3 GB. Most careful edits, about twice as slow as 1.5B."
        case .gemma4E2B:
            "3.6 GB. Strong multilingual model from Google."
        }
    }
}

/// Where an external cleanup model runs. All but Anthropic speak the
/// OpenAI chat completions API.
nonisolated enum ExternalLLMProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI = "OpenAI"
    case anthropic = "Anthropic"
    case gemini = "Google Gemini"
    case groq = "Groq"
    case openRouter = "OpenRouter"
    case ollama = "Ollama"
    case lmStudio = "LM Studio"
    case custom = "Custom"

    var id: Self { self }

    var defaultBaseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .groq: "https://api.groq.com/openai/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .ollama: "http://localhost:11434/v1"
        case .lmStudio: "http://localhost:1234/v1"
        case .custom: ""
        }
    }

    /// A fast, cheap model that handles Russian well; empty where the
    /// models are the user's own, to be picked from the server's list.
    var defaultModel: String {
        switch self {
        case .openAI: "gpt-5.4-mini"
        case .anthropic: "claude-haiku-5-5"
        case .gemini: "gemini-3.1-flash-lite"
        case .groq: "openai/gpt-oss-20b"
        case .openRouter: "google/gemini-3.1-flash-lite"
        case .ollama, .lmStudio, .custom: ""
        }
    }

    /// Cloud services refuse requests without one.
    var requiresAPIKey: Bool {
        switch self {
        case .ollama, .lmStudio, .custom: false
        default: true
        }
    }

    /// Local servers run without one; a custom server may want one.
    var takesAPIKey: Bool {
        switch self {
        case .ollama, .lmStudio: false
        default: true
        }
    }

    var usesAnthropicAPI: Bool { self == .anthropic }
}

/// The external cleanup model. The API key is kept in the Keychain, per
/// provider.
nonisolated struct ExternalLLMSettings: Codable, Equatable, Sendable {
    var provider: ExternalLLMProvider = .openAI
    var baseURL = ExternalLLMProvider.openAI.defaultBaseURL
    var model = ExternalLLMProvider.openAI.defaultModel
    /// Added to the built-in prompt: "Keep English terms in Latin script".
    var instructions = ""

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ExternalLLMSettings()
        provider = (try? container.decodeIfPresent(ExternalLLMProvider.self, forKey: .provider)) ?? defaults.provider
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? provider.defaultBaseURL
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? provider.defaultModel
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? defaults.instructions
    }

    /// The server's host, nil while the address isn't a URL.
    var host: String? {
        URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host()?.lowercased()
    }

    /// Whether the server is this Mac, so the text never leaves it.
    var isLocal: Bool {
        guard let host else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".localhost")
    }

    /// Switches to `provider` with its own server and model.
    mutating func select(_ provider: ExternalLLMProvider) {
        guard provider != self.provider else { return }
        self.provider = provider
        baseURL = provider.defaultBaseURL
        model = provider.defaultModel
    }
}

/// The floating indicator's look. Aurora is the default and comes first in
/// the pickers.
enum IndicatorStyle: String, Codable, CaseIterable, Identifiable {
    case aurora = "Aurora"
    case bars = "Bars"
    case waves = "Waves"
    case dots = "Dots"
    case particles = "Particles"

    var id: Self { self }
}

/// What happens to the Mac's other sound while recording.
enum OtherAudioWhileRecording: String, Codable, CaseIterable, Identifiable {
    case keep = "Keep"
    case lower = "Lower"
    case mute = "Mute"

    var id: Self { self }

    /// The part of the volume left; nil leaves it alone.
    var volumeFraction: Double? {
        switch self {
        case .keep: nil
        case .lower: 0.25
        case .mute: 0
        }
    }
}

/// The key held to dictate. Modifiers only: they can be held like Fn, and
/// typing never presses one alone. The right-hand ones are rarely used for
/// shortcuts.
enum DictationKey: String, Codable, CaseIterable, Identifiable {
    case fn = "Fn"
    case rightOption = "Right Option"
    case rightCommand = "Right Command"
    case rightControl = "Right Control"

    var id: Self { self }
}

/// Colours of the aurora indicator's smoke and glass; the colours live in
/// AuroraIndicatorView.
enum AuroraPalette: String, Codable, CaseIterable, Identifiable {
    case nebula = "Nebula"
    case ocean = "Ocean"
    case ember = "Ember"
    case borealis = "Borealis"

    var id: Self { self }
}

/// What the floating indicator looks like: its style, and the colours of
/// the styles that have them.
struct IndicatorAppearance: Equatable {
    var style: IndicatorStyle = .aurora
    var waveColor: WaveColor = .blue
    var auroraPalette: AuroraPalette = .nebula
}

/// Colour theme of the waves indicator; palettes live in WaveIndicatorView.
enum WaveColor: String, Codable, CaseIterable, Identifiable {
    case blue = "Blue"
    case red = "Red"
    case yellow = "Yellow"
    case green = "Green"
    case violet = "Violet"

    var id: Self { self }
}

struct AppSettings: Codable, Equatable {
    var profile: TranscriptionProfile = .balanced
    var language: TranscriptionLanguage = .auto
    var finalizationMode: TranscriptionFinalizationMode = .streamTail
    var cleanupMode: TranscriptCleanupMode = .localRules
    var cleanupModel: CleanupLLMModel = .qwen25_1_5B
    var externalLLM = ExternalLLMSettings()
    var removesFillerWords = true
    var fillerWords = FillerWords.defaults
    var writesNumbersAsDigits = true
    var keepsSmallNumbersAsWords = true
    var writesSpokenPunctuation = true
    var endsWithoutFullStop = true
    var wordReplacements: [WordReplacement] = []
    /// A misheard word the user corrects right after a dictation goes into
    /// the dictionary.
    var learnsFromCorrections = true
    /// Starts with a small letter after a word, adds the space between, and
    /// so on, from the text around the cursor.
    var fitsTextAroundCursor = true
    /// Saying "отмени" right after a dictation takes it back.
    var undoesByVoice = true
    var keepsHistory = true
    var dictationKey: DictationKey = .fn
    /// Held to have the AI rewrite the selection, or write what's asked;
    /// nil when it's off. Never the dictation key: AppState turns it off
    /// when the dictation key becomes the same.
    var aiKey: DictationKey?
    /// Double-pressing the key keeps recording until it is pressed again.
    var handsFreeByDoublePress = true
    /// A forgotten hands-free recording finishes by itself after this long.
    var handsFreeLimitMinutes = 10
    var autoPaste = true
    /// Return pressed during a dictation pastes it and presses Return, as
    /// when sending a message.
    var returnSends = true
    var restoreClipboard = true
    /// The chosen microphone's `AudioInputDevice.uid`; nil follows the
    /// system's. Kept while the microphone is unplugged, so it is used again
    /// when it comes back.
    var microphoneUID: String?
    var microphoneSensitivity = 0.5
    var indicatorStyle: IndicatorStyle = .aurora
    var waveColor: WaveColor = .blue
    var auroraPalette: AuroraPalette = .nebula
    /// The last words show next to the indicator while recording.
    var showsLivePreview = true
    /// The indicator's centre where the user placed it, in global screen
    /// coordinates, so it fits every style whatever its size; nil above the
    /// Dock.
    var indicatorPosition: CGPoint?
    var playsSounds = true
    /// Scales every feedback cue; 0.5 is the recommended level.
    var soundVolume = 0.5
    var otherAudioWhileRecording: OtherAudioWhileRecording = .lower

    init() {}

    func textRules(snippets: [Snippet]) -> TextRules {
        TextRules(
            removesFillerWords: removesFillerWords,
            fillerWords: fillerWords,
            writesNumbersAsDigits: writesNumbersAsDigits,
            keepsSmallNumbersAsWords: keepsSmallNumbersAsWords,
            writesSpokenPunctuation: writesSpokenPunctuation,
            endsWithoutFullStop: endsWithoutFullStop,
            wordReplacements: wordReplacements,
            snippets: snippets
        )
    }

    var indicatorAppearance: IndicatorAppearance {
        IndicatorAppearance(style: indicatorStyle, waveColor: waveColor, auroraPalette: auroraPalette)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        profile = try container.decodeIfPresent(TranscriptionProfile.self, forKey: .profile) ?? defaults.profile
        language = try container.decodeIfPresent(TranscriptionLanguage.self, forKey: .language) ?? defaults.language
        finalizationMode = try container.decodeIfPresent(TranscriptionFinalizationMode.self, forKey: .finalizationMode) ?? defaults.finalizationMode
        cleanupMode = try container.decodeIfPresent(TranscriptCleanupMode.self, forKey: .cleanupMode) ?? defaults.cleanupMode
        cleanupModel = (try? container.decodeIfPresent(CleanupLLMModel.self, forKey: .cleanupModel)) ?? defaults.cleanupModel
        externalLLM = (try? container.decodeIfPresent(ExternalLLMSettings.self, forKey: .externalLLM)) ?? defaults.externalLLM
        removesFillerWords = try container.decodeIfPresent(Bool.self, forKey: .removesFillerWords) ?? defaults.removesFillerWords
        fillerWords = try container.decodeIfPresent([String].self, forKey: .fillerWords) ?? defaults.fillerWords
        writesNumbersAsDigits = try container.decodeIfPresent(Bool.self, forKey: .writesNumbersAsDigits) ?? defaults.writesNumbersAsDigits
        keepsSmallNumbersAsWords = try container.decodeIfPresent(Bool.self, forKey: .keepsSmallNumbersAsWords) ?? defaults.keepsSmallNumbersAsWords
        writesSpokenPunctuation = try container.decodeIfPresent(Bool.self, forKey: .writesSpokenPunctuation) ?? defaults.writesSpokenPunctuation
        endsWithoutFullStop = try container.decodeIfPresent(Bool.self, forKey: .endsWithoutFullStop) ?? defaults.endsWithoutFullStop
        wordReplacements = (try? container.decodeIfPresent([WordReplacement].self, forKey: .wordReplacements)) ?? defaults.wordReplacements
        learnsFromCorrections = try container.decodeIfPresent(Bool.self, forKey: .learnsFromCorrections) ?? defaults.learnsFromCorrections
        fitsTextAroundCursor = try container.decodeIfPresent(Bool.self, forKey: .fitsTextAroundCursor) ?? defaults.fitsTextAroundCursor
        undoesByVoice = try container.decodeIfPresent(Bool.self, forKey: .undoesByVoice) ?? defaults.undoesByVoice
        keepsHistory = try container.decodeIfPresent(Bool.self, forKey: .keepsHistory) ?? defaults.keepsHistory
        dictationKey = (try? container.decodeIfPresent(DictationKey.self, forKey: .dictationKey)) ?? defaults.dictationKey
        aiKey = try? container.decodeIfPresent(DictationKey.self, forKey: .aiKey)
        if aiKey == dictationKey {
            aiKey = nil
        }
        handsFreeByDoublePress = try container.decodeIfPresent(Bool.self, forKey: .handsFreeByDoublePress) ?? defaults.handsFreeByDoublePress
        handsFreeLimitMinutes = try container.decodeIfPresent(Int.self, forKey: .handsFreeLimitMinutes) ?? defaults.handsFreeLimitMinutes
        autoPaste = try container.decodeIfPresent(Bool.self, forKey: .autoPaste) ?? defaults.autoPaste
        returnSends = try container.decodeIfPresent(Bool.self, forKey: .returnSends) ?? defaults.returnSends
        restoreClipboard = try container.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? defaults.restoreClipboard
        microphoneUID = try container.decodeIfPresent(String.self, forKey: .microphoneUID)
        microphoneSensitivity = try container.decodeIfPresent(Double.self, forKey: .microphoneSensitivity) ?? defaults.microphoneSensitivity
        indicatorStyle = (try? container.decodeIfPresent(IndicatorStyle.self, forKey: .indicatorStyle)) ?? defaults.indicatorStyle
        waveColor = (try? container.decodeIfPresent(WaveColor.self, forKey: .waveColor)) ?? defaults.waveColor
        auroraPalette = (try? container.decodeIfPresent(AuroraPalette.self, forKey: .auroraPalette)) ?? defaults.auroraPalette
        showsLivePreview = try container.decodeIfPresent(Bool.self, forKey: .showsLivePreview) ?? defaults.showsLivePreview
        indicatorPosition = try? container.decodeIfPresent(CGPoint.self, forKey: .indicatorPosition)
        playsSounds = try container.decodeIfPresent(Bool.self, forKey: .playsSounds) ?? defaults.playsSounds
        soundVolume = try container.decodeIfPresent(Double.self, forKey: .soundVolume) ?? defaults.soundVolume
        otherAudioWhileRecording = (try? container.decodeIfPresent(OtherAudioWhileRecording.self, forKey: .otherAudioWhileRecording)) ?? defaults.otherAudioWhileRecording
    }
}
