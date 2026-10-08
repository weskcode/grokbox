import Foundation

/// How a folder group in Sweep is titled. A group made of the user's own
/// category says so, instead of borrowing the icon and name of whichever
/// built-in category its largest sender happens to have.
public struct SweepGroupHeader: Equatable, Sendable {
    public var title: String
    public var systemImage: String
    /// True for a category the user defined: the header shows a "yours" tag.
    public var isUserCategory: Bool
    public var folder: String

    public static func make(folder: String, representative: SenderCategory, taxonomy: CategoryTaxonomy) -> SweepGroupHeader {
        if let own = taxonomy.categories.first(where: { CleanupPlan.folder(for: $0) == folder }) {
            return SweepGroupHeader(title: own.label, systemImage: "folder", isUserCategory: true, folder: folder)
        }
        return SweepGroupHeader(title: representative.label, systemImage: representative.icon, isUserCategory: false, folder: folder)
    }
}

/// What the Senders strip and list can be narrowed to. Not sure comes first in the strip,
/// then the user's categories, then the built-in kinds.
public enum SenderFilter: Hashable, Sendable {
    /// The model was asked which of the user's categories fits and was not sure.
    case notSureWhichCategory
    case userCategory(key: String)
    case builtIn(SenderCategory)

    public func matches(_ profile: SenderProfile, taxonomy: CategoryTaxonomy) -> Bool {
        switch self {
        case .notSureWhichCategory: profile.isUnsureWhichCategory(taxonomy: taxonomy)
        case .userCategory(let key): profile.userCategoryKey == key && taxonomy.category(for: key) != nil
        case .builtIn(let category): profile.category == category
        }
    }

    /// The chips for the strip, in order, each with its sender and message counts. Empty chips are left out.
    public static func chips(for profiles: [SenderProfile], taxonomy: CategoryTaxonomy) -> [(filter: SenderFilter, senders: Int, messages: Int)] {
        var candidates: [SenderFilter] = []
        if !taxonomy.isEmpty { candidates.append(.notSureWhichCategory) }
        candidates += taxonomy.categories.map { .userCategory(key: $0.key) }
        candidates += SenderCategory.allCases.map { .builtIn($0) }
        return candidates.compactMap { filter in
            let matching = profiles.filter { filter.matches($0, taxonomy: taxonomy) }
            guard !matching.isEmpty else { return nil }
            return (filter, matching.count, matching.reduce(0) { $0 + $1.messageCount })
        }
    }
}
