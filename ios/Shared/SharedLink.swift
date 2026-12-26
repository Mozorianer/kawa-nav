import Foundation

/// The link on its way from the share extension to the app, in the settings of their common app group.
enum SharedLink {
    private static let key = "sharedLink"

    /// The group is named in both Info.plists after the bundle identifier the app is built with.
    private static var store: UserDefaults? {
        (Bundle.main.object(forInfoDictionaryKey: "KawaNavAppGroup") as? String).flatMap { UserDefaults(suiteName: $0) }
    }

    static func keep(_ link: String) -> Bool {
        guard let store else { return false }
        store.set(link, forKey: key)
        return true
    }

    /// The link, once.
    static func take() -> String? {
        guard let store, let link = store.string(forKey: key) else { return nil }
        store.removeObject(forKey: key)
        return link
    }
}
