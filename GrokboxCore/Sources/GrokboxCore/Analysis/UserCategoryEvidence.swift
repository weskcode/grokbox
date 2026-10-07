import Foundation

/// Reads back what `SyncEngine` wrote into `SenderProfile.userCategoryEvidence`:
/// `Matched “Finance” (82%): reason`. Kept beside the writer's format so the
/// views never parse a string themselves.
public enum UserCategoryEvidence {
    private static var pattern: Regex<(Substring, Substring, Substring?)> { /^Matched “.*?” \((\d{1,3})%\)(?:: (.*))?$/.dotMatchesNewlines() }

    /// The whole-number percent the model gave, or nil for an abstain or any other text.
    public static func percent(in evidence: String?) -> Int? {
        guard let evidence, let match = evidence.wholeMatch(of: pattern),
              let value = Int(match.output.1), (0...100).contains(value) else { return nil }
        return value
    }

    /// The model's one-line reason after the percent, if it gave one.
    public static func reason(in evidence: String?) -> String? {
        guard let evidence, let match = evidence.wholeMatch(of: pattern), let text = match.output.2 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension SenderProfile {
    /// "82" for "Matched “Finance” (82%): ..."; nil when no user category was matched.
    public var userCategoryPercent: Int? { UserCategoryEvidence.percent(in: userCategoryEvidence) }

    /// The model was asked about this sender and did not file it, and the
    /// taxonomy still has categories: the Senders list says "Not sure which category".
    public func isUnsureWhichCategory(taxonomy: CategoryTaxonomy) -> Bool {
        !taxonomy.isEmpty && userCategoryKey == nil && userCategoryEvidence != nil
    }
}
