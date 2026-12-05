import Foundation

/// Shared capture settings for the app and a future Share Extension.
/// The extension should read this suite as read-only when it is added.
///
/// The App Group entitlement is not on the current personal-team signing,
/// so the suite is used only when its container actually exists. Otherwise
/// the same key lives in standard UserDefaults. When the App Group later
/// becomes available, the value is migrated once from standard defaults
/// if the suite does not already have the key.
enum CaptureSettings {
    static let suiteName = "group.com.xingjie.knowledgeapp"
    static let autoSaveKey = "capture.autoSaveOnPaste"
    private static let legacyStandardKey = "autoSaveOnPaste"

    static var appGroupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName) != nil
    }

    static let store: UserDefaults = {
        if appGroupAvailable, let suite = UserDefaults(suiteName: suiteName) {
            if suite.object(forKey: autoSaveKey) == nil {
                if let current = UserDefaults.standard.object(forKey: autoSaveKey) as? Bool {
                    suite.set(current, forKey: autoSaveKey)
                } else if let legacy = UserDefaults.standard.object(forKey: legacyStandardKey) as? Bool {
                    suite.set(legacy, forKey: autoSaveKey)
                }
            }
            return suite
        }
        return .standard
    }()

    static func registerDefaults() {
        if store.object(forKey: autoSaveKey) == nil,
           let legacy = UserDefaults.standard.object(forKey: legacyStandardKey) as? Bool {
            store.set(legacy, forKey: autoSaveKey)
        }
        store.register(defaults: [autoSaveKey: true])
    }

    static var autoSaveOnPaste: Bool {
        get { store.object(forKey: autoSaveKey) as? Bool ?? true }
        set { store.set(newValue, forKey: autoSaveKey) }
    }
}
