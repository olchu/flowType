import AppKit

/// Learns the dictionary from the user's own corrections: after a dictation
/// goes into a field that tells its text, it watches how the user edits it,
/// and a misheard word or two corrected into ones that sound alike, such as
/// "клод" into "Claude", becomes a dictionary entry.
///
/// The dictation is read again on every key press, which costs only its own
/// length, but the edit is taken once it's done, not while it's typed,
/// which could learn a word half written: when the field is left or sent,
/// at the next dictation, or after a while without typing.
@MainActor
final class CorrectionLearner {
    struct Correction {
        /// As it was heard, in small letters.
        let heard: String
        let written: String
    }

    /// A dictation in a field: where it is, and a little of the text around
    /// it, to tell it's still there. In UTF-16 units, as Accessibility
    /// counts.
    private struct Watch {
        let element: AXUIElement
        let dictated: String
        let location: Int
        /// The length of the text after it.
        let afterLength: Int
        let beforeContext: String
        let afterContext: String
        /// The dictation as last read, edited or not.
        var edited: String
        var correction: Correction?
    }

    /// How long without typing before an edit counts as done.
    private static let idleTime: Duration = .seconds(8)
    /// A correction comes soon after the dictation, if at all.
    private static let lifetime: Duration = .seconds(120)
    /// How much of the text on each side tells the dictation is in place.
    private static let contextLength = 64

    var onLearn: ((Correction) -> Void)?

    private var watch: Watch?
    private var check: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    /// Starts watching `dictated`, just pasted at `location` (in UTF-16
    /// units) of `element`. Ends the watch of the dictation before.
    func watch(_ dictated: String, at location: Int, in element: AXUIElement) {
        finish()
        expiry = Task { [weak self] in
            // The paste lands in the field a moment after ⌘V.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, let field = FieldText(element) else { return }
            let length = dictated.utf16.count
            let afterLength = field.count - location - length
            guard
                afterLength >= 0,
                field.text(in: NSRange(location: location, length: length)) == dictated,
                let beforeContext = field.text(in: Self.range(endingAt: location)),
                let afterContext = field.text(in: NSRange(location: location + length, length: min(Self.contextLength, afterLength)))
            else {
                return
            }
            watch = Watch(
                element: element, dictated: dictated, location: location, afterLength: afterLength,
                beforeContext: beforeContext, afterContext: afterContext, edited: dictated
            )
            try? await Task.sleep(for: Self.lifetime)
            guard !Task.isCancelled else { return }
            finish()
        }
    }

    /// A key or a click: reads the dictation as it is now, and takes the
    /// edit as done if nothing more comes. The key event reaches Flow Type
    /// about when it reaches the app, so this read may still miss it; the
    /// next one, or the one in `finish`, doesn't.
    func userTyped() {
        guard watch != nil else { return }
        guard readEdit() else {
            finish()
            return
        }
        check?.cancel()
        check = Task { [weak self] in
            try? await Task.sleep(for: Self.idleTime)
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    /// Learns the correction in the field as it is now, or as last seen if
    /// the field has moved on, and stops watching. Call it before anything
    /// else goes into the field.
    func finish() {
        readEdit()
        let correction = watch?.correction
        stop()
        correction.map { onLearn?($0) }
    }

    /// Stops watching without learning, as when the dictation was taken
    /// back.
    func stop() {
        check?.cancel()
        expiry?.cancel()
        check = nil
        expiry = nil
        watch = nil
    }

    /// Reads the dictation as the field has it now, with a little of the
    /// text around it. False when that text changed: the field was sent,
    /// cleared or left for other work, and what was seen before stands.
    @discardableResult
    private func readEdit() -> Bool {
        guard let watch, let field = FieldText(watch.element) else { return false }
        let length = field.count - watch.location - watch.afterLength
        guard
            length >= 0,
            field.text(in: Self.range(endingAt: watch.location)) == watch.beforeContext,
            field.text(in: NSRange(location: watch.location + length, length: watch.afterContext.utf16.count)) == watch.afterContext,
            let edited = field.text(in: NSRange(location: watch.location, length: length))
        else {
            return false
        }
        if edited != watch.edited {
            self.watch?.edited = edited
            self.watch?.correction = Self.correction(of: watch.dictated, into: edited)
        }
        return true
    }

    /// The context before a dictation at `location`.
    private static func range(endingAt location: Int) -> NSRange {
        let start = max(0, location - contextLength)
        return NSRange(location: start, length: location - start)
    }

    /// A field's text, read by range where the field allows it, so a long
    /// document isn't copied whole; otherwise cut from its whole text.
    private final class FieldText {
        /// Longer fields that only tell their whole text aren't read over
        /// and over.
        private static let maximumWholeLength = 100_000

        let count: Int
        private let element: AXUIElement
        private var whole: NSString?

        init?(_ element: AXUIElement) {
            self.element = element
            if let count = element.characterCount {
                self.count = count
            } else if let value = element.string(kAXValueAttribute) as NSString?, value.length <= Self.maximumWholeLength {
                whole = value
                count = value.length
            } else {
                return nil
            }
        }

        func text(in range: NSRange) -> String? {
            guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= count else { return nil }
            if whole == nil, let text = element.string(in: CFRange(location: range.location, length: range.length)) {
                return text
            }
            if whole == nil, count <= Self.maximumWholeLength {
                whole = element.string(kAXValueAttribute) as NSString?
            }
            guard let whole, NSMaxRange(range) <= whole.length else { return nil }
            return whole.substring(with: range)
        }
    }

    // MARK: Telling a correction

    /// One to three words of `dictated` replaced in `edited` by one to three
    /// that sound alike, and aren't just another word spelled right, which
    /// is the user changing their mind rather than the recogniser mishearing.
    static func correction(of dictated: String, into edited: String) -> Correction? {
        let old = words(in: dictated)
        let new = words(in: edited)
        let start = zip(old, new).prefix { $0 == $1 }.count
        let end = zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count
        let oldEnd = max(start, old.count - end)
        let newEnd = max(start, new.count - end)
        let heard = old[start..<oldEnd]
        let written = new[start..<newEnd]
        guard (1...3).contains(heard.count), (1...3).contains(written.count) else { return nil }

        let heardText = heard.joined(separator: " ")
        let writtenText = written.joined(separator: " ")
        if heardText.lowercased() == writtenText.lowercased() {
            // Only capitals inside a word are a spelling worth keeping, as
            // in "GitHub"; a capital at a word's start is a sentence's.
            guard written.contains(where: { $0.dropFirst().contains(where: \.isUppercase) }) else { return nil }
        } else {
            // A word spelled right put for another one spelled right is the
            // user changing their mind, unless the alphabet changes: "курсор"
            // into "Cursor" is how a name is written.
            guard
                soundsAlike(heardText, writtenText),
                isCyrillic(heardText) != isCyrillic(writtenText) || !(isSpelledRight(heard) && isSpelledRight(written))
            else {
                return nil
            }
        }
        return Correction(heard: heardText.lowercased(), written: writtenText)
    }

    /// The words without the punctuation around them, which a correction
    /// may add or drop.
    private nonisolated static func words(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
    }

    /// Whether the consonants of both, written in Latin letters, are nearly
    /// the same: "клод" and "Claude" are both "kld", "флоу тайп" and
    /// "Flow Type" "fltp" and "flvtp".
    private nonisolated static func soundsAlike(_ lhs: String, _ rhs: String) -> Bool {
        let a = consonants(of: lhs)
        let b = consonants(of: rhs)
        guard a.count >= 2, b.count >= 2 else { return false }
        // A third differing is already another word: "kld" and "kl".
        let longest = max(a.count, b.count)
        return Double(TranscriptText.editDistance(a, b, limit: longest)) / Double(longest) < 0.3
    }

    private nonisolated static func consonants(of text: String) -> String {
        let latin = text.applyingTransform(StringTransform("Any-Latin; Latin-ASCII; Lower"), reverse: false) ?? text.lowercased()
        var result = ""
        for character in latin where character.isLetter {
            let sound: Character = switch character {
            case "c", "q": "k"
            case "w": "v"
            case "z": "s"
            default: character
            }
            // Vowels and the letters that only soften or lengthen them are
            // what recognisers and spellings differ on most.
            guard !"aeiouyhj".contains(sound), sound != result.last else { continue }
            result.append(sound)
        }
        return result
    }

    private nonisolated static func isCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    /// Whether every word is in the system's dictionary of its alphabet's
    /// language. Without that dictionary it can't tell, and says no.
    private static func isSpelledRight(_ words: ArraySlice<String>) -> Bool {
        let checker = NSSpellChecker.shared
        return words.allSatisfy { word in
            let language = isCyrillic(word) ? "ru" : "en"
            guard checker.availableLanguages.contains(where: { $0.hasPrefix(language) }) else { return false }
            let range = checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            return range.location == NSNotFound
        }
    }
}
