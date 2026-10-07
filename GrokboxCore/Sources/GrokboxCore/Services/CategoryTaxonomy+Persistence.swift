import Foundation

/// The taxonomy lives in `UserDefaults` on this Mac as JSON, like `JevSettings`.
/// It holds no secret and is never sent anywhere (ADR-0025).
extension CategoryTaxonomy {
    static let defaultsKey = "grokbox.categoryTaxonomy"

    /// The taxonomy in force. Empty for anyone who never defined a category.
    /// Read-only: writing goes through `save`, which can refuse.
    public static var current: CategoryTaxonomy { load() }

    /// Unreadable or missing data loads as empty: no category applies, which is today's behaviour.
    public static func load(from defaults: UserDefaults = .standard) -> CategoryTaxonomy {
        guard let data = defaults.data(forKey: defaultsKey),
              let taxonomy = try? JSONDecoder().decode(CategoryTaxonomy.self, from: data) else { return .empty }
        return taxonomy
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
