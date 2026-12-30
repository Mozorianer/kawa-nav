import AVFoundation
import KawaNavCore

/// The voice of the directions: the best one on this iPhone in the app's language, or the one the rider chose.
/// iOS starts with a simple one; better ones ("Enhanced", "Premium") are loaded in its own settings.
enum Voices {
    private static let key = "voice"

    /// nil: the best one there is.
    static var chosen: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            found = nil
        }
    }

    private static var language: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// The voices in the language of the sentences, the best first.
    static var all: [AVSpeechSynthesisVoice] {
        let code = language.prefix(2), home = AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first { $0.hasPrefix(code) } ?? language)
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(code) && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
                // the rider's own country, then the one iOS takes by itself
                if (a.language == home?.language) != (b.language == home?.language) { return a.language == home?.language }
                if (a.identifier == home?.identifier) != (b.identifier == home?.identifier) { return a.identifier == home?.identifier }
                return a.name < b.name
            }
    }

    private static var found: AVSpeechSynthesisVoice?

    /// Looked up once: the list takes a moment.
    static var current: AVSpeechSynthesisVoice? {
        if let found { return found }
        found = chosen.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? all.first ?? AVSpeechSynthesisVoice(language: language)
        return found
    }

    /// One may have been loaded or removed since.
    static func lookAgain() { found = nil }
}
