import Foundation
import Testing
@testable import GrokboxCore

private func category(_ key: String = "finance", label: String = "Finance", description: String = "Banks, cards and tax.",
                      examples: [String] = [], fileOutOfInbox: Bool = true) -> UserCategory {
    UserCategory(key: key, label: label, description: description, examples: examples, fileOutOfInbox: fileOutOfInbox)
}

struct TaxonomyValidationTests {
    private func taxonomy(_ categories: [UserCategory], thresholds: TriageThresholds = .standard) -> CategoryTaxonomy {
        CategoryTaxonomy(categories: categories, thresholds: thresholds)
    }

    private func rejects(_ taxonomy: CategoryTaxonomy, _ expected: TaxonomyError, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: expected, sourceLocation: sourceLocation) { try taxonomy.validate() }
    }

    @Test func emptyAndTypicalTaxonomiesAreValid() throws {
        try CategoryTaxonomy.empty.validate()
        try taxonomy([category(), category("kids-school_2", label: "Kids' school", examples: ["Permission slip"], fileOutOfInbox: false)]).validate()
    }

    @Test func keyMustBeLowercaseSlugStartingWithLetterOrDigit() {
        for bad in ["", "Finance", "-finance", "_finance", "__review__", "fin ance", "fin/ance", "finance\n", "finanç"] {
            rejects(taxonomy([category(bad)]), .invalidKey(bad))
        }
    }

    @Test func keyIsAtMost32Characters() throws {
        try taxonomy([category(String(repeating: "a", count: 32))]).validate()
        let long = String(repeating: "a", count: 33)
        rejects(taxonomy([category(long)]), .keyTooLong(long, max: 32))
    }

    @Test func keysAreUnique() {
        rejects(taxonomy([category("a", label: "One"), category("a", label: "Two")]), .duplicateKey("a"))
    }

    @Test func labelsAreUniqueIgnoringCase() {
        rejects(taxonomy([category("a", label: "Finance"), category("b", label: "fINANCE")]), .duplicateLabel("fINANCE"))
    }

    @Test(arguments: ["People", "receipts", "NOTIFICATIONS", "Newsletters", "Promotions", "Unsorted", "Review", "not sure", "Person"])
    func labelsMayNotTakeABuiltInName(_ label: String) {
        rejects(taxonomy([category(label: label)]), .reservedLabel(label))
    }

    @Test func labelLengthIsOneToForty() throws {
        try taxonomy([category(label: String(repeating: "x", count: 40))]).validate()
        for bad in ["", String(repeating: "x", count: 41), " Finance", "Finance "] {
            rejects(taxonomy([category(label: bad)]), .invalidLabelLength(bad, max: 40))
        }
    }

    @Test func labelHasNoSlashOrControlCharacters() {
        for bad in ["Home/Bills", "Bi\u{7}lls", "Bi\nlls", "Bi\tlls"] {
            rejects(taxonomy([category(label: bad)]), .invalidLabelCharacters(bad))
        }
    }

    @Test func descriptionIsRequiredAndAtMost200Characters() throws {
        rejects(taxonomy([category(description: "")]), .emptyDescription("Finance"))
        rejects(taxonomy([category(description: "  \n ")]), .emptyDescription("Finance"))
        try taxonomy([category(description: String(repeating: "d", count: 200))]).validate()
        rejects(taxonomy([category(description: String(repeating: "d", count: 201))]), .descriptionTooLong("Finance", max: 200))
    }

    @Test func atMostFiveExamplesOfAtMost120Characters() throws {
        try taxonomy([category(examples: Array(repeating: String(repeating: "e", count: 120), count: 5))]).validate()
        rejects(taxonomy([category(examples: Array(repeating: "e", count: 6))]), .tooManyExamples("Finance", max: 5))
        rejects(taxonomy([category(examples: [String(repeating: "e", count: 121)])]), .exampleTooLong("Finance", max: 120))
    }

    @Test func atMostTwelveCategories() throws {
        let twelve = (0..<12).map { category("k\($0)", label: "Label \($0)") }
        try taxonomy(twelve).validate()
        rejects(taxonomy(twelve + [category("k12", label: "Label 12")]), .tooManyCategories(max: 12))
    }

    @Test func thresholdsStayInUnitRangeAndInOrder() throws {
        try taxonomy([], thresholds: TriageThresholds(actionRequired: 1, actionNotRequired: 0, categoryConfidence: 0)).validate()
        rejects(taxonomy([], thresholds: TriageThresholds(actionRequired: 1.1)), .thresholdOutOfRange("action needed"))
        rejects(taxonomy([], thresholds: TriageThresholds(actionNotRequired: -0.1)), .thresholdOutOfRange("no action"))
        rejects(taxonomy([], thresholds: TriageThresholds(categoryConfidence: 1.5)), .thresholdOutOfRange("category confidence"))
        rejects(taxonomy([], thresholds: TriageThresholds(actionRequired: .nan)), .thresholdOutOfRange("action needed"))
        rejects(taxonomy([], thresholds: TriageThresholds(actionRequired: 0.3, actionNotRequired: 0.3)), .thresholdsOutOfOrder)
        rejects(taxonomy([], thresholds: TriageThresholds(actionRequired: 0.2, actionNotRequired: 0.5)), .thresholdsOutOfOrder)
    }

    @Test func everyErrorCarriesASentence() {
        let errors: [TaxonomyError] = [.tooManyCategories(max: 12), .invalidKey("X"), .keyTooLong("x", max: 32), .duplicateKey("x"),
                                       .invalidLabelLength("x", max: 40), .invalidLabelCharacters("x/"), .reservedLabel("People"),
                                       .duplicateLabel("x"), .emptyDescription("x"), .descriptionTooLong("x", max: 200),
                                       .tooManyExamples("x", max: 5), .exampleTooLong("x", max: 120),
                                       .thresholdOutOfRange("action needed"), .thresholdsOutOfOrder]
        for error in errors {
            #expect(error.sentence.hasSuffix("."))
            #expect(error.errorDescription == error.sentence)
        }
    }
}

struct TaxonomyPersistenceTests {
    private func isolatedDefaults() throws -> (UserDefaults, () -> Void) {
        let name = "grokbox-taxonomy-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    @Test func emptyByDefault() throws {
        let (defaults, cleanup) = try isolatedDefaults(); defer { cleanup() }
        #expect(CategoryTaxonomy.load(from: defaults) == .empty)
        #expect(CategoryTaxonomy.load(from: defaults).isEmpty)
    }

    @Test func roundTripsThroughUserDefaultsAsJSON() throws {
        let (defaults, cleanup) = try isolatedDefaults(); defer { cleanup() }
        let saved = CategoryTaxonomy(
            categories: [category(examples: ["Your statement is ready"]), category("kids", label: "Kids", description: "School.", fileOutOfInbox: false)],
            thresholds: TriageThresholds(actionRequired: 0.7, actionNotRequired: 0.3, categoryConfidence: 0.5))
        try CategoryTaxonomy.save(saved, to: defaults)
        #expect(CategoryTaxonomy.load(from: defaults) == saved)
        #expect(defaults.data(forKey: "grokbox.categoryTaxonomy") != nil, "stored under the documented key")
    }

    @Test func anInvalidTaxonomyIsRefusedAndNothingIsWritten() throws {
        let (defaults, cleanup) = try isolatedDefaults(); defer { cleanup() }
        let good = CategoryTaxonomy(categories: [category()])
        try CategoryTaxonomy.save(good, to: defaults)
        #expect(throws: TaxonomyError.reservedLabel("People")) {
            try CategoryTaxonomy.save(CategoryTaxonomy(categories: [category(label: "People")]), to: defaults)
        }
        #expect(CategoryTaxonomy.load(from: defaults) == good, "the last valid taxonomy is kept")
    }

    @Test func corruptDataLoadsAsEmpty() throws {
        let (defaults, cleanup) = try isolatedDefaults(); defer { cleanup() }
        defaults.set(Data("not json".utf8), forKey: "grokbox.categoryTaxonomy")
        #expect(CategoryTaxonomy.load(from: defaults) == .empty)
    }

    @Test func lookupByKey() {
        let taxonomy = CategoryTaxonomy(categories: [category()])
        #expect(taxonomy.category(for: "finance")?.label == "Finance")
        #expect(taxonomy.category(for: "gone") == nil)
        #expect(taxonomy.category(for: nil) == nil)
    }
}

struct TaxonomyDecisionTests {
    private let taxonomy = CategoryTaxonomy(categories: [category(), category("kids", label: "Kids", description: "School.")])

    private func resolve(_ key: String?, _ confidence: Double, in taxonomy: CategoryTaxonomy? = nil) -> UserCategory? {
        TaxonomyDecision.resolve(ClassifyResult(categoryKey: key, confidence: confidence, reason: "r"), in: taxonomy ?? self.taxonomy)
    }

    @Test func aKnownKeyAtOrAboveTheThresholdWins() {
        #expect(resolve("finance", 0.82)?.label == "Finance")
        #expect(resolve("kids", 0.60)?.label == "Kids", "exactly the threshold passes")
        #expect(resolve("kids", 1.0)?.label == "Kids")
    }

    @Test func lowConfidenceMeansNoCategory() {
        #expect(resolve("finance", 0.59) == nil)
        #expect(resolve("finance", 0) == nil)
        #expect(resolve("finance", .nan) == nil)
    }

    @Test func anUnknownKeyMeansNoCategory() {
        #expect(resolve("travel", 0.99) == nil)
        #expect(resolve("Finance", 0.99) == nil, "matching is exact; providers normalise case first")
    }

    @Test func theReviewKeyMeansNoCategory() {
        #expect(resolve("__review__", 0.99) == nil)
        let trapped = CategoryTaxonomy(categories: [category("__review__", label: "Sneaky")])
        #expect(resolve("__review__", 0.99, in: trapped) == nil, "even if a taxonomy somehow held the reserved key")
    }

    @Test func noKeyMeansNoCategory() {
        #expect(resolve(nil, 0.99) == nil)
        #expect(resolve("finance", 0.9, in: .empty) == nil)
    }

    @Test func theThresholdComesFromTheTaxonomy() {
        let lenient = CategoryTaxonomy(categories: taxonomy.categories, thresholds: TriageThresholds(categoryConfidence: 0.3))
        #expect(resolve("finance", 0.4, in: lenient)?.key == "finance")
    }

    @Test func keysAreNormalisedBeforeLookup() {
        #expect(TaxonomyDecision.normalizedKey("  Finance\n") == "finance")
        #expect(TaxonomyDecision.normalizedKey("key: finance") == "finance", "echoed from the prompt")
        #expect(TaxonomyDecision.normalizedKey("\"finance\"") == "finance")
        #expect(TaxonomyDecision.normalizedKey("key:") == nil)
        #expect(TaxonomyDecision.normalizedKey("") == nil)
        #expect(TaxonomyDecision.normalizedKey(nil) == nil)
        #expect(TaxonomyDecision.normalizedKey("__REVIEW__") == TaxonomyDecision.reviewKey)
    }
}
