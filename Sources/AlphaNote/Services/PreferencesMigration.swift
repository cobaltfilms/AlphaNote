import Foundation

enum PreferencesMigration {
    private static let migrationFlagKey = "preferencesMigratedFromLegacyDomainsV1"

    private static let trackedKeys: Set<String> = [
        "hotkeyEnabled",
        "hotkeyKeyCode",
        "hotkeyModifiers",
        "alwaysOnTop",
        "showInDock",
        "showInMenuBar",
        "autoCleanup",
        "theme",
        "fontSize",
        "keywordMath",
        "keywordList",
        "keywordCode",
        "keywordTimer",
        "listCheckTrigger",
        "listModeShortcutKey",
        "listModeShortcutModifiers",
        "archivedNoteIDs",
        "archivedIDsMigratedToDatabase",
        DatabaseManager.databaseLocationUserDefaultsKey,
        "syncEnabled",
        "syncIntervalMinutes",
        "nextcloudServerURL",
        "nextcloudUsername",
        AISettingsKeys.enabled,
        AISettingsKeys.jevURL,
        AISettingsKeys.jevDelaiMs
    ]

    private static let legacyDomainCandidates = [
        "AlphaNote",
        "com.cobaltfilms.alphanote",
        "be.cobaltfilms.alphanote"
    ]

    /// `defaults`, `currentDomain` et `legacyDomains` ne changent que pour les
    /// tests (domaines temporaires, jamais ceux de l'app).
    static func migrateLegacyDefaultsIfNeeded(
        defaults: UserDefaults = .standard,
        // Sans paquet (`swift run`), le domaine de l'app porte le nom du programme.
        currentDomain: String = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName,
        legacyDomains: [String] = legacyDomainCandidates
    ) {
        if defaults.bool(forKey: migrationFlagKey) {
            return
        }
        defer {
            defaults.set(true, forKey: migrationFlagKey)
        }

        guard let source = bestLegacyDomain(defaults, currentDomain: currentDomain, candidates: legacyDomains) else {
            return
        }
        // Ce qui est vraiment enregistré dans le domaine de l'app : les valeurs
        // par défaut (`register(defaults:)`, fait avant) ne sont pas des
        // réglages, et `object(forKey:)` les rend aussi.
        let stored = defaults.persistentDomain(forName: currentDomain) ?? [:]
        let currentScore = trackedKeys.filter { stored[$0] != nil }.count
        guard source.score > currentScore else { return }

        for (key, value) in source.values where stored[key] == nil {
            defaults.set(value, forKey: key)
        }
    }

    private static func bestLegacyDomain(_ defaults: UserDefaults, currentDomain: String,
                                         candidates: [String]) -> (name: String, values: [String: Any], score: Int)? {
        var best: (name: String, values: [String: Any], score: Int)?

        for domain in candidates where domain != currentDomain {
            guard let values = defaults.persistentDomain(forName: domain), !values.isEmpty else {
                continue
            }

            let matchedKeys = trackedKeys.intersection(values.keys)
            let score = matchedKeys.count + (values[DatabaseManager.databaseLocationUserDefaultsKey] != nil ? 2 : 0)
            guard score > 0 else { continue }

            if let currentBest = best {
                if score > currentBest.score {
                    best = (domain, values, score)
                }
            } else {
                best = (domain, values, score)
            }
        }

        return best
    }
}
