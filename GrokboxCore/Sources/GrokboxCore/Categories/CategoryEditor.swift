import Foundation
import Observation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

/// The state behind both Categories screens, so a Mac and a phone edit the
/// same way and the rules are tested once.
///
/// It owns the saved `CategoryTaxonomy`. Every change is validated by the
/// engine (`CategoryTaxonomy.save` refuses an invalid taxonomy), so nothing
/// invalid can reach disk and a refused change leaves the saved one as it was.
@MainActor
@Observable
public final class CategoryEditor {
    public private(set) var taxonomy: CategoryTaxonomy
    /// Starters the person skipped on this screen. Not stored.
    public private(set) var skippedStarters: Set<String> = []
    /// True when this editor opened with no categories, so the starters are on offer.
    public private(set) var offersStarters: Bool
    /// True when the last load left saved categories out because they could
    /// not be read or used (`CategoryTaxonomy.loadReporting`).
    public private(set) var leftOutSavedCategories: Bool

    /// Where "Sort my senders again" stands. Not stored.
    public internal(set) var resortState: ResortState = .idle

    private let defaults: UserDefaults

    /// Called after a change was saved, with whether it can change a sender's
    /// recommendation (`CategoryTaxonomy.recommendationsDiffer`). The app
    /// refreshes sender recommendations here when it can.
    @ObservationIgnored public var onChange: (@MainActor (_ affectsRecommendations: Bool) -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = CategoryTaxonomy.loadReporting(from: defaults)
        taxonomy = loaded.taxonomy
        offersStarters = loaded.taxonomy.isEmpty
        leftOutSavedCategories = loaded.leftOutCategories
    }

    // MARK: - Reading

    public var categories: [UserCategory] { taxonomy.categories }
    public var count: Int { taxonomy.categories.count }
    public var limit: Int { CategoryTaxonomy.Limits.maxCategories }
    public var canAddMore: Bool { count < limit }

    /// Starters still worth offering: not added, not skipped, and room for them.
    public var starters: [CategoryDraft] {
        guard offersStarters, canAddMore else { return [] }
        let usedLabels = Set(taxonomy.categories.map { $0.label.lowercased() })
        return CategoryDraft.starters.filter { !usedLabels.contains($0.label.lowercased()) && !skippedStarters.contains($0.label) }
    }

    public func reload() {
        let loaded = CategoryTaxonomy.loadReporting(from: defaults)
        taxonomy = loaded.taxonomy
        leftOutSavedCategories = loaded.leftOutCategories
    }

    // MARK: - Sensitivity

    public func level(for setting: SensitivitySetting) -> Sensitivity {
        let levels = SensitivityTable.levels(of: taxonomy.thresholds)
        return switch setting {
        case .needsYou: levels.needsYou
        case .notAction: levels.notAction
        case .categoryFit: levels.categoryFit
        }
    }

    /// Saves the new word. The three words always map to ordered thresholds, so this does not fail on validation.
    public func setLevel(_ level: Sensitivity, for setting: SensitivitySetting) {
        var levels = SensitivityTable.levels(of: taxonomy.thresholds)
        switch setting {
        case .needsYou: levels.needsYou = level
        case .notAction: levels.notAction = level
        case .categoryFit: levels.categoryFit = level
        }
        var next = taxonomy
        next.thresholds = SensitivityTable.thresholds(needsYou: levels.needsYou, notAction: levels.notAction, categoryFit: levels.categoryFit)
        guard next != taxonomy else { return }
        _ = persist(next)
    }

    // MARK: - Editing

    /// What is wrong with `draft` if it were saved now, or nil. Saves nothing.
    public func problem(for draft: CategoryDraft) -> CategoryProblem? {
        let clean = draft.normalized
        var next = taxonomy
        let saved = clean.category(avoiding: taxonomy.categories.filter { $0.key != clean.key })
        if let index = next.categories.firstIndex(where: { $0.key == clean.key }) {
            next.categories[index] = saved
        } else {
            next.categories.append(saved)
        }
        do { try next.validate() } catch let error as TaxonomyError {
            return Self.problem(for: error, existing: taxonomy.categories, editingKey: clean.key)
        } catch {
            return CategoryProblem(field: .form, message: error.localizedDescription)
        }
        return nil
    }

    /// Adds a new category or updates the one with `draft.key`. Returns the problem
    /// that stopped it, or nil when it was saved.
    @discardableResult
    public func commit(_ draft: CategoryDraft) -> CategoryProblem? {
        if let problem = problem(for: draft) { return problem }
        let clean = draft.normalized
        var next = taxonomy
        let saved = clean.category(avoiding: taxonomy.categories.filter { $0.key != clean.key })
        if let index = next.categories.firstIndex(where: { $0.key == clean.key }) {
            guard next.categories[index] != saved else { return nil }
            next.categories[index] = saved
        } else {
            next.categories.append(saved)
        }
        return persist(next)
    }

    /// Saves an edit to a category that is already saved, when the draft is
    /// valid: the autosave, and the last save when the editor goes away before
    /// the autosave fired. A new draft needs Add, and a category deleted
    /// meanwhile stays deleted, so this does nothing for either.
    @discardableResult
    public func commitEdit(_ draft: CategoryDraft) -> CategoryProblem? {
        guard let key = draft.key, taxonomy.category(for: key) != nil else { return nil }
        return commit(draft)
    }

    /// Removes the category. Senders filed under it keep their stored key, which no
    /// longer resolves, so they read as unsorted until the next sort.
    public func delete(key: String) {
        var next = taxonomy
        next.categories.removeAll { $0.key == key }
        guard next != taxonomy else { return }
        _ = persist(next)
    }

    public func skipStarter(_ starter: CategoryDraft) {
        skippedStarters.insert(starter.label)
    }

    /// Forgets everything, in memory and on disk.
    public func erase() {
        CategoryTaxonomy.erase(from: defaults)
        taxonomy = .empty
        offersStarters = true
        skippedStarters = []
        leftOutSavedCategories = false
    }

    private func persist(_ next: CategoryTaxonomy) -> CategoryProblem? {
        do { try CategoryTaxonomy.save(next, to: defaults) } catch let error as TaxonomyError {
            return Self.problem(for: error, existing: taxonomy.categories, editingKey: nil)
        } catch {
            return CategoryProblem(field: .form, message: "Couldn't save your categories. \(error.localizedDescription)")
        }
        let affectsRecommendations = next.recommendationsDiffer(from: taxonomy)
        taxonomy = next
        onChange?(affectsRecommendations)
        return nil
    }

    // MARK: - Wording

    /// The engine's sentence, or the plainer one the design asks for where it has one.
    static func problem(for error: TaxonomyError, existing: [UserCategory], editingKey: String?) -> CategoryProblem {
        switch error {
        case .invalidLabelLength(let label, _):
            let empty = label.trimmingCharacters(in: .whitespaces).isEmpty
            return CategoryProblem(field: .name, message: empty ? "Give it a name." : error.sentence)
        case .invalidLabelCharacters:
            return CategoryProblem(field: .name, message: error.sentence)
        case .reservedLabel(let label):
            return CategoryProblem(field: .name, message: reservedMessage(label))
        case .duplicateLabel(let label):
            let other = existing.first { $0.label.lowercased() == label.lowercased() && $0.key != editingKey }?.label ?? label
            return CategoryProblem(field: .name, message: "You already have “\(other)”. Capital letters don't make a new name.")
        case .emptyDescription:
            return CategoryProblem(field: .covers, message: "Say in one sentence what belongs here. The model reads it.")
        case .descriptionTooLong:
            return CategoryProblem(field: .covers, message: error.sentence)
        case .tooManyExamples(_, let max):
            return CategoryProblem(field: .examples, message: "\(max) is the most. Remove one to add another.")
        case .exampleTooLong:
            return CategoryProblem(field: .examples, message: error.sentence)
        case .tooManyCategories(let max):
            return CategoryProblem(field: .form, message: "You can have up to \(max) categories. Delete one to add another.")
        case .invalidKey, .keyTooLong, .duplicateKey, .thresholdOutOfRange, .thresholdsOutOfOrder:
            return CategoryProblem(field: .form, message: error.sentence)
        }
    }

    private static func reservedMessage(_ label: String) -> String {
        switch label.lowercased() {
        case "review", "not sure":
            return "“\(label)” is a word Grokbox uses itself. Pick another name."
        case "receipts":
            return "“\(label)” is one of Grokbox's own folders. Pick another name, like “Receipts and bills”."
        default:
            return "“\(label)” is one of Grokbox's own folders. Pick another name, like “My \(label.lowercased())”."
        }
    }

    // MARK: - Words that depend on the device

    /// "Mac", "iPhone" or "iPad", for sentences about where the model runs.
    public static var deviceNoun: String {
        #if os(macOS)
        "Mac"
        #elseif canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "device"
        #endif
    }

    /// Shown under the categories when `leftOutSavedCategories` is true.
    public static let leftOutNote = "Grokbox couldn't use some saved categories, so they're left out. Add them again if you need them."

    public static var privacyNote: String {
        "Your categories stay on this \(deviceNoun) and in its backups, like the rest of Grokbox's data. The on-device model sorts your senders; the Jev fallback, if you turned it on, never sees them."
    }
}
