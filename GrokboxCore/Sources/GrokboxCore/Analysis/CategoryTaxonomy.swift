import Foundation

/// A sender category the user defined, on top of the built-in six.
///
/// The local model reads `description` and `examples` to decide whether a
/// sender belongs here. Nothing here is sent anywhere (ADR-0025).
public struct UserCategory: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// Stable machine name the model answers with, e.g. `"finance"`.
    public var key: String
    /// What the user sees, and the name of the folder: `Grokbox/<label>`.
    public var label: String
    /// One or two sentences saying what belongs here.
    public var description: String
    public var examples: [String]
    /// True: senders in this category are recommended "File automatically".
    /// False: they are only tagged and stay in the inbox.
    public var fileOutOfInbox: Bool

    public var id: String { key }

    public init(key: String, label: String, description: String, examples: [String] = [], fileOutOfInbox: Bool = false) {
        self.key = key
        self.label = label
        self.description = description
        self.examples = examples
        self.fileOutOfInbox = fileOutOfInbox
    }

    /// Missing fields take their defaults; a category missing its key or
    /// label then fails validation instead of failing the whole decode.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(key: try container.decodeIfPresent(String.self, forKey: .key) ?? "",
                  label: try container.decodeIfPresent(String.self, forKey: .label) ?? "",
                  description: try container.decodeIfPresent(String.self, forKey: .description) ?? "",
                  examples: try container.decodeIfPresent([String].self, forKey: .examples) ?? [],
                  fileOutOfInbox: try container.decodeIfPresent(Bool.self, forKey: .fileOutOfInbox) ?? false)
    }
}

/// The user's categories and the triage cut points, as one value the UI edits
/// and `UserDefaults` stores. Empty by default: nothing changes for anyone who
/// never defines a category.
public struct CategoryTaxonomy: Codable, Sendable, Equatable {
    public var categories: [UserCategory]
    public var thresholds: TriageThresholds

    public init(categories: [UserCategory] = [], thresholds: TriageThresholds = .standard) {
        self.categories = categories
        self.thresholds = thresholds
    }

    public static let empty = CategoryTaxonomy()

    /// Missing fields take their defaults, so data written by an older build
    /// (or one with fields added since) still decodes. A category that cannot
    /// be read is left out and the rest are kept. Nothing here validates;
    /// `load` does.
    public init(from decoder: any Decoder) throws {
        let stored = try Stored(from: decoder)
        self.init(categories: stored.categories.compactMap(\.self), thresholds: stored.thresholds ?? .standard)
    }

    /// The stored shape, read field by field and category by category, so
    /// `load` can tell when something was left out.
    struct Stored: Decodable {
        /// One entry per stored category; nil where it could not be read.
        var categories: [UserCategory?]
        /// True when `categories` held something other than a list.
        var categoriesUnreadable: Bool
        var thresholds: TriageThresholds?

        private struct Entry: Decodable {
            var category: UserCategory?
            init(from decoder: any Decoder) throws { category = try? UserCategory(from: decoder) }
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.categories), (try? container.decodeNil(forKey: .categories)) != true {
                let entries = try? container.decode([Entry].self, forKey: .categories)
                categories = entries?.map(\.category) ?? []
                categoriesUnreadable = entries == nil
            } else {
                categories = []
                categoriesUnreadable = false
            }
            thresholds = try? container.decodeIfPresent(TriageThresholds.self, forKey: .thresholds)
        }
    }

    public var isEmpty: Bool { categories.isEmpty }

    /// Whether moving from `other` to this taxonomy can change a sender's
    /// recommendation. `Recommender` reads only a category's key, label and
    /// `fileOutOfInbox`. Descriptions, examples and thresholds matter only the
    /// next time the model is asked; a stored answer is not re-judged.
    public func recommendationsDiffer(from other: CategoryTaxonomy) -> Bool {
        func basis(_ taxonomy: CategoryTaxonomy) -> [String: [String]] {
            Dictionary(taxonomy.categories.map { ($0.key, [$0.label, $0.fileOutOfInbox ? "out" : "in"]) },
                       uniquingKeysWith: { first, _ in first })
        }
        return basis(self) != basis(other)
    }

    /// The category a model answer or a stored key refers to. Nil for a nil or
    /// unknown key, so a category deleted later quietly stops applying.
    public func category(for key: String?) -> UserCategory? {
        guard let key else { return nil }
        return categories.first { $0.key == key }
    }

    public enum Limits {
        public static let maxCategories = 12
        public static let maxKeyLength = 32
        public static let maxLabelLength = 40
        public static let maxDescriptionLength = 200
        public static let maxExamples = 5
        public static let maxExampleLength = 120
    }

    /// Names a category may not take: the built-in labels, their folder names,
    /// the legacy `Grokbox/Swept` folder, and the two the UI uses for "no answer".
    static let reservedLabels: [String] = {
        var names: [String] = []
        for category in SenderCategory.allCases {
            names.append(category.label)
            if let folder = category.folderName.split(separator: "/").last { names.append(String(folder)) }
        }
        return names + ["Swept", "Review", "Not sure"]
    }()

    /// Throws the first rule broken, as a sentence a person can act on.
    public func validate() throws {
        guard categories.count <= Limits.maxCategories else { throw TaxonomyError.tooManyCategories(max: Limits.maxCategories) }

        var seenKeys = Set<String>()
        var seenLabels = Set<String>()
        let reserved = Set(Self.reservedLabels.map { $0.lowercased() })

        for category in categories {
            let key = category.key
            guard Self.isValidKey(key) else { throw TaxonomyError.invalidKey(key) }
            guard key.count <= Limits.maxKeyLength else { throw TaxonomyError.keyTooLong(key, max: Limits.maxKeyLength) }
            guard seenKeys.insert(key).inserted else { throw TaxonomyError.duplicateKey(key) }

            let label = category.label
            guard label == label.trimmingCharacters(in: .whitespaces), (1...Limits.maxLabelLength).contains(label.count) else {
                throw TaxonomyError.invalidLabelLength(label, max: Limits.maxLabelLength)
            }
            guard !label.contains("/"), label != ".", label != "..",
                  !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw TaxonomyError.invalidLabelCharacters(label)
            }
            let folded = label.lowercased()
            guard !reserved.contains(folded) else { throw TaxonomyError.reservedLabel(label) }
            guard seenLabels.insert(folded).inserted else { throw TaxonomyError.duplicateLabel(label) }

            let description = category.description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !description.isEmpty else { throw TaxonomyError.emptyDescription(label) }
            guard category.description.count <= Limits.maxDescriptionLength else {
                throw TaxonomyError.descriptionTooLong(label, max: Limits.maxDescriptionLength)
            }

            guard category.examples.count <= Limits.maxExamples else { throw TaxonomyError.tooManyExamples(label, max: Limits.maxExamples) }
            guard category.examples.allSatisfy({ $0.count <= Limits.maxExampleLength }) else {
                throw TaxonomyError.exampleTooLong(label, max: Limits.maxExampleLength)
            }
        }

        let t = thresholds
        for (name, value) in [("action needed", t.actionRequired), ("no action", t.actionNotRequired), ("category confidence", t.categoryConfidence)] {
            guard (0...1).contains(value) else { throw TaxonomyError.thresholdOutOfRange(name) }
        }
        guard t.actionRequired > t.actionNotRequired else { throw TaxonomyError.thresholdsOutOfOrder }
    }

    /// `^[a-z0-9][a-z0-9_-]*$`, spelled out: the regex `$` also matches before a trailing newline.
    static func isValidKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first else { return false }
        func lowerOrDigit(_ s: Unicode.Scalar) -> Bool { ("a"..."z").contains(s) || ("0"..."9").contains(s) }
        return lowerOrDigit(first) && key.unicodeScalars.allSatisfy { lowerOrDigit($0) || $0 == "_" || $0 == "-" }
    }
}

/// Why a taxonomy cannot be saved. `sentence` is written for the person editing it.
public enum TaxonomyError: Error, Equatable, LocalizedError, Sendable {
    case tooManyCategories(max: Int)
    case invalidKey(String)
    case keyTooLong(String, max: Int)
    case duplicateKey(String)
    case invalidLabelLength(String, max: Int)
    case invalidLabelCharacters(String)
    case reservedLabel(String)
    case duplicateLabel(String)
    case emptyDescription(String)
    case descriptionTooLong(String, max: Int)
    case tooManyExamples(String, max: Int)
    case exampleTooLong(String, max: Int)
    case thresholdOutOfRange(String)
    case thresholdsOutOfOrder

    public var sentence: String {
        switch self {
        case .tooManyCategories(let max): "Use at most \(max) categories."
        case .invalidKey(let key): "The key “\(key)” can only use lowercase letters, digits, hyphens and underscores, and must start with a letter or digit."
        case .keyTooLong(let key, let max): "The key “\(key)” is longer than \(max) characters."
        case .duplicateKey(let key): "Two categories use the key “\(key)”."
        case .invalidLabelLength(let label, let max): "The name “\(label)” must be 1 to \(max) characters, with no spaces at either end."
        case .invalidLabelCharacters(let label) where label == "." || label == "..": "The name “\(label)” cannot be used as a folder name."
        case .invalidLabelCharacters(let label): "The name “\(label)” cannot contain “/” or control characters, because it becomes a folder name."
        case .reservedLabel(let label): "“\(label)” is already used by a built-in category. Pick another name."
        case .duplicateLabel(let label): "Two categories are named “\(label)”, ignoring capitals."
        case .emptyDescription(let label): "“\(label)” needs a description so the model knows what belongs in it."
        case .descriptionTooLong(let label, let max): "The description of “\(label)” is longer than \(max) characters."
        case .tooManyExamples(let label, let max): "“\(label)” has more than \(max) examples."
        case .exampleTooLong(let label, let max): "An example in “\(label)” is longer than \(max) characters."
        case .thresholdOutOfRange(let name): "The \(name) threshold must be between 0 and 1."
        case .thresholdsOutOfOrder: "The “action needed” threshold must be higher than the “no action” threshold."
        }
    }

    public var errorDescription: String? { sentence }
}
