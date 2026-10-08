import Foundation

/// A model's answer to "which of the user's categories fits this sender?".
public struct ClassifyResult: Sendable, Equatable {
    /// One of the taxonomy's keys, `TaxonomyDecision.reviewKey`, or nil.
    public var categoryKey: String?
    /// 0...1. Not a calibrated probability (ADR-0025).
    public var confidence: Double
    public var reason: String
    /// False only for `notSupported`. A flag rather than a value to compare,
    /// so no real answer can be mistaken for it.
    public var isSupported: Bool

    public init(categoryKey: String?, confidence: Double, reason: String) {
        self.init(categoryKey: categoryKey, confidence: confidence, reason: reason, isSupported: true)
    }

    private init(categoryKey: String?, confidence: Double, reason: String, isSupported: Bool) {
        self.categoryKey = categoryKey
        self.confidence = confidence
        self.reason = reason
        self.isSupported = isSupported
    }

    /// What a `TextModel` that cannot classify returns. The engine stops asking
    /// that model rather than recording every sender as "not sure".
    public static let notSupported = ClassifyResult(categoryKey: nil, confidence: 0, reason: "not supported", isSupported: false)
}

/// The rule that turns a `ClassifyResult` into a category or into nothing.
/// Pure on purpose: the model call stays outside it.
public enum TaxonomyDecision {
    /// The answer a model gives when no category fits. Reserved: no user key can
    /// be this, because keys must start with a letter or digit.
    public static let reviewKey = "__review__"

    /// Nil (the sender stays unsorted) for: no key, the review key, a key the
    /// taxonomy does not have, or a confidence below `categoryConfidence`.
    public static func resolve(_ result: ClassifyResult, in taxonomy: CategoryTaxonomy) -> UserCategory? {
        guard let key = result.categoryKey, key != reviewKey,
              let category = taxonomy.category(for: key) else { return nil }
        // Written so a NaN confidence fails the test instead of passing it. An
        // infinite one, from a third-party `TextModel`, fails too.
        guard result.confidence.isFinite, result.confidence >= taxonomy.thresholds.categoryConfidence else { return nil }
        return category
    }

    /// A confidence for display, in 0...1. Third-party `TextModel`s are not
    /// held to 0...1, and `Int(x * 100)` traps on a value too large for `Int`.
    public static func clamped(_ confidence: Double) -> Double {
        guard confidence.isFinite else { return 0 }
        return min(max(confidence, 0), 1)
    }

    /// Models answer "Finance", " finance " or "key: finance" for `finance`. Keys
    /// are lowercase by validation, so folding case loses nothing.
    public static func normalizedKey(_ raw: String?) -> String? {
        guard var key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        if key.hasPrefix("key:") { key = String(key.dropFirst(4)) }
        key = key.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`")))
        return key.isEmpty ? nil : key
    }
}
