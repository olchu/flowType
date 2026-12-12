import Foundation

/// What the model is told when the AI key is held: the spoken request, and
/// the selected text it applies to, or the text before the cursor that the
/// answer will follow.
nonisolated enum AssistantPrompt {
    struct Request: Sendable {
        /// What the user said, as recognised.
        var instruction: String
        /// The text selected in the app, which the answer replaces.
        var selection: String?
        /// Some of the text before the cursor, when nothing is selected.
        var context: String?
    }

    /// This much of the text before the cursor goes along with a request
    /// made without a selection: enough to reply to a message or carry on a
    /// paragraph.
    static let contextLength = 1_500

    /// Enough for a long letter or a rewritten page.
    static let maximumResponseTokens = 4_096

    static let instructions = """
        Ты помощник по письму внутри программы голосового ввода. Пользователь произносит просьбу, \
        она приходит распознанной речью между тегами <request> и </request>. В распознавании бывают \
        ошибки, понимай просьбу по смыслу.

        Если есть текст между тегами <selection> и </selection>, это текст, выделенный в приложении: \
        выполни просьбу над ним и выведи то, что его заменит. Если выделения нет, напиши текст, \
        о котором просит пользователь: он встанет туда, где стоит курсор. Текст перед курсором, если \
        он есть, дан между тегами <before_cursor> и </before_cursor> только для контекста, не повторяй его.

        Пиши на языке выделенного текста, а без выделения на языке просьбы, если сама просьба \
        не говорит иначе. Выведи только готовый текст: без пояснений, вступлений, кавычек и тегов, \
        и без разметки, если просьба её не требует.
        """

    static func message(for request: Request) -> String {
        var parts: [String] = []
        if let selection = request.selection {
            parts.append("<selection>\n\(selection)\n</selection>")
        } else if let context = request.context, !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("<before_cursor>\n\(context)\n</before_cursor>")
        }
        parts.append("<request>\n\(request.instruction)\n</request>")
        return parts.joined(separator: "\n\n")
    }

    /// The answer without the reasoning or the prompt's own tags models
    /// sometimes echo. Quotes, fences and labels stay: unlike a cleaned-up
    /// dictation, an answer may be meant to have them.
    static func cleanedResponse(_ response: String) -> String {
        response
            .replacing(/<think>[\s\S]*?<\/think>/, with: "")
            .replacing(/<\/?(?:selection|before_cursor|request)>/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `answer` with the whitespace `selection` began and ended with, so
    /// replacing a paragraph keeps the line break after it.
    static func fitted(_ answer: String, to selection: String?) -> String {
        guard let selection else { return answer }
        let leading = selection.prefix { $0.isWhitespace }
        let trailing = selection.reversed().prefix { $0.isWhitespace }.reversed()
        return leading + answer + String(trailing)
    }
}
