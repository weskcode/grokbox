import Foundation

/// The taxonomy lives in `UserDefaults` on this device as JSON, like `JevSettings`.
/// It holds no secret and is never sent anywhere (ADR-0025).
extension CategoryTaxonomy {
    static let defaultsKey = "grokbox.categoryTaxonomy"

    /// The taxonomy in force. Empty for anyone who never defined a category.
    /// Read-only: writing goes through `save`, which can refuse.
    public static var current: CategoryTaxonomy { load() }

    /// What `load` found, and whether it had to leave saved categories out.
    public struct Loaded: Sendable, Equatable {
        public var taxonomy: CategoryTaxonomy
        /// True when stored categories could not be read or would not pass
        /// `validate`, so they are not in `taxonomy`.
        public var leftOutCategories: Bool
    }

    /// Unreadable or missing data loads as empty: no category applies, which is today's behaviour.
    public static func load(from defaults: UserDefaults = .standard) -> CategoryTaxonomy {
        loadReporting(from: defaults).taxonomy
    }

    /// Stored data that `save` would refuse (edited by hand, or written by
    /// another build) loads as the closest valid taxonomy. Each category is
    /// checked on its own: one that cannot be read or would not pass
    /// `validate` is left out, and so is a later one reusing a key or name, so
    /// one bad entry never costs the others. Thresholds that would not pass
    /// fall back to the standard ones: the two action cut points together, and
    /// the category confidence on its own. Loading never writes; the stored data
    /// stays as it was until the next `save`.
    public static func loadReporting(from defaults: UserDefaults = .standard) -> Loaded {
        guard let data = defaults.data(forKey: defaultsKey) else { return Loaded(taxonomy: .empty, leftOutCategories: false) }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            return Loaded(taxonomy: .empty, leftOutCategories: true)
        }
        var kept: [UserCategory] = []
        for case let category? in stored.categories
        where (try? CategoryTaxonomy(categories: kept + [category]).validate()) != nil {
            kept.append(category)
        }
        var thresholds = stored.thresholds ?? .standard
        let standard = TriageThresholds.standard
        // The two action cut points stand or fall together; the category
        // confidence is checked alone, so a valid one survives a bad pair.
        let pair = TriageThresholds(actionRequired: thresholds.actionRequired, actionNotRequired: thresholds.actionNotRequired,
                                    categoryConfidence: standard.categoryConfidence)
        if (try? CategoryTaxonomy(thresholds: pair).validate()) == nil {
            thresholds.actionRequired = standard.actionRequired
            thresholds.actionNotRequired = standard.actionNotRequired
        }
        if (try? CategoryTaxonomy(thresholds: TriageThresholds(categoryConfidence: thresholds.categoryConfidence)).validate()) == nil {
            thresholds.categoryConfidence = standard.categoryConfidence
        }
        return Loaded(taxonomy: CategoryTaxonomy(categories: kept, thresholds: thresholds),
                      leftOutCategories: stored.categoriesUnreadable || kept.count < stored.categories.count)
    }

    /// Validates first, so an invalid taxonomy can never reach disk.
    public static func save(_ taxonomy: CategoryTaxonomy, to defaults: UserDefaults = .standard) throws {
        try taxonomy.validate()
        defaults.set(try JSONEncoder().encode(taxonomy), forKey: defaultsKey)
    }
}

extension CategoryTaxonomy {
    /// Forgets the taxonomy, for "Erase everything Grokbox knows".
    public static func erase(from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}
