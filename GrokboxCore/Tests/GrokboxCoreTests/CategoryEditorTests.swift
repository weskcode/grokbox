import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

@MainActor
@Suite(.serialized)
struct CategoryEditorTests {
    private func defaults() -> UserDefaults { InMemoryDefaults() }

    private func draft(_ label: String, _ covers: String = "Things for this", examples: [String] = [], out: Bool = false) -> CategoryDraft {
        CategoryDraft(label: label, description: covers, examples: examples, fileOutOfInbox: out)
    }

    @Test func startsEmptyAndOffersTheThreeStarters() {
        let editor = CategoryEditor(defaults: defaults())
        #expect(editor.categories.isEmpty && editor.count == 0 && editor.limit == 12)
        #expect(editor.starters.map(\.label) == ["Finance", "Travel", "Work"])
    }

    @Test func addingSavesAndIsReadBackByTheEngineStore() throws {
        let store = defaults()
        let editor = CategoryEditor(defaults: store)
        #expect(editor.commit(draft("Work trips", "Flights and hotels for work", examples: ["Delta", "  ", "Hilton"], out: true)) == nil)
        let saved = try #require(CategoryTaxonomy.load(from: store).categories.first)
        #expect(saved.key == "work-trips" && saved.label == "Work trips")
        #expect(saved.examples == ["Delta", "Hilton"], "blank examples are dropped")
        #expect(saved.fileOutOfInbox)
        #expect(CategoryEditor(defaults: store).categories == [saved], "a new editor reads it back")
    }

    @Test func aSavedCategoryThatNoLongerPassesIsLeftOutAndTheNextSaveKeepsTheRest() throws {
        let store = defaults()
        let stored = #"{"categories":[{"key":"finance","label":"Finance","description":"Banks."},{"key":"swept","label":"Swept","description":"Old."}]}"#
        store.set(Data(stored.utf8), forKey: "grokbox.categoryTaxonomy")
        let editor = CategoryEditor(defaults: store)
        #expect(editor.categories.map(\.label) == ["Finance"])
        #expect(editor.leftOutSavedCategories)
        #expect(editor.starters.isEmpty, "a person who has categories is not offered starters")

        #expect(editor.commit(draft("Kids", "School and clubs")) == nil)
        #expect(CategoryTaxonomy.load(from: store).categories.map(\.label) == ["Finance", "Kids"], "the save keeps the categories that loaded")
        editor.reload()
        #expect(!editor.leftOutSavedCategories, "nothing is left out of what is stored now")
    }

    @Test func nothingIsReportedWhenEverythingLoads() {
        let store = defaults()
        let editor = CategoryEditor(defaults: store)
        #expect(!editor.leftOutSavedCategories)
        #expect(editor.commit(draft("Kids", "School and clubs")) == nil)
        #expect(!CategoryEditor(defaults: store).leftOutSavedCategories)
    }

    @Test func aNewKeyNeverClashesAndNeverChangesAfterARename() throws {
        let editor = CategoryEditor(defaults: defaults())
        #expect(editor.commit(draft("Home & Garden")) == nil)
        #expect(editor.commit(draft("Home - Garden!")) == nil)
        #expect(editor.categories.map(\.key) == ["home-garden", "home-garden-2"])
        var renamed = CategoryDraft(editor.categories[0])
        renamed.label = "House"
        #expect(editor.commit(renamed) == nil)
        #expect(editor.categories[0].key == "home-garden", "stored senders keep pointing at it")
        #expect(editor.categories[0].label == "House")
    }

    @Test func aLabelWithNoLettersStillGetsAValidKey() {
        #expect(CategoryDraft.makeKey(from: "日本", avoiding: []) == "category")
        #expect(CategoryDraft.makeKey(from: String(repeating: "a", count: 60), avoiding: []).count == 32)
        let taken = Set([String(repeating: "a", count: 32)])
        let next = CategoryDraft.makeKey(from: String(repeating: "a", count: 60), avoiding: taken)
        #expect(next.count <= 32 && !taken.contains(next))
        #expect(CategoryTaxonomy.isValidKey(next))
    }

    @Test func aDuplicateNameSaysSoInThePlainWordsOfTheDesign() {
        let editor = CategoryEditor(defaults: defaults())
        editor.commit(draft("Travel"))
        let problem = editor.commit(draft("travel"))
        #expect(problem == CategoryProblem(field: .name, message: "You already have “Travel”. Capital letters don't make a new name."))
        #expect(editor.count == 1, "nothing was saved")
    }

    @Test func aReservedNameIsRefusedWithASuggestion() {
        let editor = CategoryEditor(defaults: defaults())
        let problem = editor.commit(draft("Receipts"))
        #expect(problem?.field == .name)
        #expect(problem?.message == "“Receipts” is one of Grokbox's own folders. Pick another name, like “Receipts and bills”.")
        #expect(editor.commit(draft("Not sure"))?.message == "“Not sure” is a word Grokbox uses itself. Pick another name.")
        #expect(editor.commit(draft("Newsletters"))?.message.contains("Pick another name, like “My newsletters”") == true)
    }

    @Test func emptyNameDescriptionAndTooManyExamplesPointAtTheirField() {
        let editor = CategoryEditor(defaults: defaults())
        #expect(editor.problem(for: draft(""))?.field == .name)
        #expect(editor.problem(for: draft(""))?.message == "Give it a name.")
        #expect(editor.problem(for: draft("Pets", ""))?.field == .covers)
        let six = draft("Pets", "Vets and food", examples: (1...6).map { "Example \($0)" })
        let problem = editor.problem(for: six)
        #expect(problem == CategoryProblem(field: .examples, message: "5 is the most. Remove one to add another."))
        #expect(editor.problem(for: draft("Pets", "Vets and food", examples: (1...5).map { "Example \($0)" })) == nil, "five is allowed")
        #expect(editor.problem(for: draft(String(repeating: "x", count: 41)))?.field == .name)
        #expect(editor.problem(for: draft("A/B"))?.field == .name)
    }

    @Test func theTwelveCategoryLimitIsEnforced() {
        let editor = CategoryEditor(defaults: defaults())
        for n in 1...12 { #expect(editor.commit(draft("Cat \(n)")) == nil) }
        #expect(!editor.canAddMore && editor.starters.isEmpty)
        let problem = editor.commit(draft("One too many"))
        #expect(problem?.field == .form)
        #expect(problem?.message == "You can have up to 12 categories. Delete one to add another.")
        #expect(editor.count == 12)
    }

    @Test func editingInPlaceUpdatesOnlyThatCategory() {
        let editor = CategoryEditor(defaults: defaults())
        editor.commit(draft("Finance")); editor.commit(draft("Work"))
        var work = CategoryDraft(editor.categories[1])
        work.fileOutOfInbox = true
        work.examples = ["Linear", "Slack digests"]
        #expect(editor.commit(work) == nil)
        #expect(editor.categories[0].fileOutOfInbox == false)
        #expect(editor.categories[1].fileOutOfInbox && editor.categories[1].examples == ["Linear", "Slack digests"])
        var clash = work
        clash.label = "finance"
        #expect(editor.commit(clash)?.message == "You already have “Finance”. Capital letters don't make a new name.")
        #expect(editor.categories[1].label == "Work", "a refused edit leaves the saved one")
    }

    @Test func renamingToItsOwnNameInAnotherCaseIsFine() {
        let editor = CategoryEditor(defaults: defaults())
        editor.commit(draft("Travel"))
        var again = CategoryDraft(editor.categories[0])
        again.label = "TRAVEL"
        #expect(editor.commit(again) == nil)
        #expect(editor.categories[0].label == "TRAVEL")
    }

    @Test func deletingRemovesItAndLeavesStoredSendersUnresolved() throws {
        let store = defaults()
        let editor = CategoryEditor(defaults: store)
        editor.commit(draft("Finance")); editor.commit(draft("Work"))
        let key = editor.categories[0].key
        editor.delete(key: key)
        #expect(editor.categories.map(\.label) == ["Work"])
        #expect(CategoryTaxonomy.load(from: store).category(for: key) == nil, "a stored key now resolves to nothing")
    }

    @Test func startersCanBeAddedOrSkipped() {
        let editor = CategoryEditor(defaults: defaults())
        let starters = editor.starters
        editor.commit(starters[0])
        #expect(editor.starters.map(\.label) == ["Travel", "Work"], "adding one keeps the others on offer")
        editor.skipStarter(starters[1])
        #expect(editor.starters.map(\.label) == ["Work"])
        editor.skipStarter(starters[2])
        #expect(editor.starters.isEmpty)
        #expect(CategoryEditor(defaults: InMemoryDefaults()).starters.count == 3)
    }

    @Test func startersAreNotOfferedToSomeoneWhoAlreadyHasCategories() {
        let store = defaults()
        CategoryEditor(defaults: store).commit(draft("School"))
        #expect(CategoryEditor(defaults: store).starters.isEmpty)
    }

    @Test func sensitivityIsStoredAsThresholdsAndReadBackAsWords() {
        let store = defaults()
        let editor = CategoryEditor(defaults: store)
        #expect(editor.level(for: .needsYou) == .fairly)
        editor.setLevel(.little, for: .needsYou)
        editor.setLevel(.very, for: .categoryFit)
        #expect(CategoryTaxonomy.load(from: store).thresholds.actionRequired == 0.40)
        #expect(CategoryTaxonomy.load(from: store).thresholds.categoryConfidence == 0.75)
        #expect(CategoryTaxonomy.load(from: store).thresholds.actionNotRequired == 0.20, "untouched")
        let reopened = CategoryEditor(defaults: store)
        #expect(reopened.level(for: .needsYou) == .little && reopened.level(for: .categoryFit) == .very)
    }

    @Test func aSavedChangeTellsTheAppSoRecommendationsRefresh() {
        let editor = CategoryEditor(defaults: defaults())
        var calls = 0
        editor.onChange = { _ in calls += 1 }
        editor.commit(draft("Finance"))
        editor.commit(draft("finance"))        // refused: no call
        editor.setLevel(.very, for: .needsYou)
        editor.setLevel(.very, for: .needsYou) // same value: no call
        editor.delete(key: "finance")
        #expect(calls == 3)
    }

    @Test func onlyChangesThatCanMoveARecommendationAskForARefresh() throws {
        let editor = CategoryEditor(defaults: defaults())
        var flags: [Bool] = []
        editor.onChange = { flags.append($0) }
        editor.commit(draft("Finance", "Banks"))                       // added: true
        var edit = CategoryDraft(try #require(editor.categories.first))
        edit.description = "Banks and tax"; editor.commitEdit(edit)  // description: false
        edit.examples = ["Statement ready"]; editor.commitEdit(edit)  // examples: false
        editor.setLevel(.very, for: .categoryFit)                    // threshold: false
        edit.fileOutOfInbox = true; editor.commitEdit(edit)           // out of inbox: true
        edit.label = "Money"; editor.commitEdit(edit)                 // label: true
        editor.delete(key: "finance")                                // deleted: true
        #expect(flags == [true, false, false, false, true, true, true])
    }

    @Test func recommendationsDifferOnlyOnKeysLabelsAndOutOfInbox() {
        let base = CategoryTaxonomy(categories: [UserCategory(key: "a", label: "A", description: "d", fileOutOfInbox: true),
                                                 UserCategory(key: "b", label: "B", description: "d")])
        var same = base
        same.categories[0].description = "other"
        same.categories[0].examples = ["x"]
        same.thresholds = TriageThresholds(actionRequired: 0.8, actionNotRequired: 0.1, categoryConfidence: 0.9)
        same.categories.reverse()
        #expect(!same.recommendationsDiffer(from: base))
        var renamed = base; renamed.categories[1].label = "Bee"
        var flipped = base; flipped.categories[0].fileOutOfInbox = false
        var fewer = base; fewer.categories.removeLast()
        for changed in [renamed, flipped, fewer, .empty] { #expect(changed.recommendationsDiffer(from: base)) }
    }

    @Test func aLastEditIsSavedWhenValidAndNeverBringsADeletedCategoryBack() throws {
        let store = defaults()
        let editor = CategoryEditor(defaults: store)
        editor.commit(draft("Finance", "Banks"))
        var edit = CategoryDraft(try #require(editor.categories.first))
        edit.description = "Banks and tax"
        #expect(editor.commitEdit(edit) == nil)
        #expect(CategoryTaxonomy.load(from: store).categories.first?.description == "Banks and tax")

        var invalid = edit
        invalid.description = "  "
        #expect(editor.commitEdit(invalid)?.field == .covers)
        #expect(CategoryTaxonomy.load(from: store).categories.first?.description == "Banks and tax", "an invalid draft stays unsaved")

        editor.delete(key: "finance")
        #expect(editor.commitEdit(edit) == nil)
        #expect(editor.categories.isEmpty, "a save after Delete does not re-add it")
        #expect(CategoryTaxonomy.load(from: store).categories.isEmpty)

        #expect(editor.commitEdit(draft("Travel")) == nil)
        #expect(editor.categories.isEmpty, "a new draft needs Add")
    }

    @Test func eraseForgetsEverythingOnDiskAndInMemory() {
        let store = defaults()
        let editor = CategoryEditor(defaults: store)
        editor.commit(draft("Finance")); editor.setLevel(.very, for: .needsYou)
        editor.erase()
        #expect(editor.categories.isEmpty && editor.level(for: .needsYou) == .fairly)
        #expect(store.data(forKey: "grokbox.categoryTaxonomy") == nil)
        #expect(CategoryTaxonomy.load(from: store) == .empty)
    }

    @Test func thePrivacyNoteSaysWhatIsTrue() {
        let note = CategoryEditor.privacyNote
        #expect(note.hasPrefix("Your categories stay on this "))
        #expect(note.contains(" and in its backups, like the rest of Grokbox's data. "), "backups include UserDefaults")
        #expect(note.hasSuffix("The on-device model sorts your senders; the Jev fallback, if you turned it on, never sees them."))
        #expect(!note.localizedCaseInsensitiveContains("nothing is sent"))
    }
}
