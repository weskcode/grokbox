import Foundation

/// A category as the editor holds it while the person types: not yet valid,
/// not yet saved. `key` is nil until it is first saved, and never changes after.
public struct CategoryDraft: Equatable, Sendable, Identifiable {
    public var key: String?
    public var label: String
    public var description: String
    /// May hold empty strings while the person is adding one; `normalized` drops them.
    public var examples: [String]
    public var fileOutOfInbox: Bool

    public var id: String { key ?? "new" }

    public init(key: String? = nil, label: String = "", description: String = "", examples: [String] = [], fileOutOfInbox: Bool = false) {
        self.key = key
        self.label = label
        self.description = description
        self.examples = examples
        self.fileOutOfInbox = fileOutOfInbox
    }

    public init(_ category: UserCategory) {
        self.init(key: category.key, label: category.label, description: category.description,
                  examples: category.examples, fileOutOfInbox: category.fileOutOfInbox)
    }

    /// Spaces trimmed, blank examples dropped.
    public var normalized: CategoryDraft {
        var copy = self
        copy.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.examples = examples.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return copy
    }

    /// The saved form, with `key` kept or made unique among `existing`.
    public func category(avoiding existing: [UserCategory]) -> UserCategory {
        let clean = normalized
        let key = clean.key ?? Self.makeKey(from: clean.label, avoiding: Set(existing.map(\.key)))
        return UserCategory(key: key, label: clean.label, description: clean.description,
                            examples: clean.examples, fileOutOfInbox: clean.fileOutOfInbox)
    }

    /// `Work trips` becomes `work-trips`; a name with no letters or digits becomes
    /// `category`. A taken key gets `-2`, `-3`, and so on, inside the length limit.
    static func makeKey(from label: String, avoiding taken: Set<String>) -> String {
        let folded = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        var slug = ""
        var lastWasDash = true
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                slug += "-"
                lastWasDash = true
            }
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { slug = "category" }
        let limit = CategoryTaxonomy.Limits.maxKeyLength
        let base = String(slug.prefix(limit)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        var candidate = base
        var n = 2
        while taken.contains(candidate) {
            let suffix = "-\(n)"
            candidate = String(base.prefix(limit - suffix.count)) + suffix
            n += 1
        }
        return candidate
    }

    /// Three starters offered while there are no categories. Nothing is added until the person adds it.
    public static let starters: [CategoryDraft] = [
        CategoryDraft(label: "Finance", description: "Invoices, payment confirmations, and accounting notices"),
        CategoryDraft(label: "Travel", description: "Flights, hotel stays, and rental bookings"),
        CategoryDraft(label: "Work", description: "Project tools and team updates from my job"),
    ]
}

/// Which field of the editor a problem belongs to, so the message sits under it.
public enum CategoryField: Sendable, Equatable {
    case name, covers, examples
    /// Not about one field: the 12-category limit, or a threshold.
    case form
}

/// A reason a draft cannot be saved, written for the person editing it.
public struct CategoryProblem: Equatable, Sendable {
    public var field: CategoryField
    public var message: String

    public init(field: CategoryField, message: String) {
        self.field = field
        self.message = message
    }
}
