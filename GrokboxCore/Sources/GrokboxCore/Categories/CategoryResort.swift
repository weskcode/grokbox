import Foundation
import SwiftData

/// Where "Sort my senders again" stands.
public enum ResortState: Equatable, Sendable {
    case idle
    case running(done: Int, total: Int)
    /// Nothing was changed. `message` is the sentence under the banner's title.
    case failed(message: String)
    case finished(summary: String)

    public var isRunning: Bool {
        if case .running = self { true } else { false }
    }
}

extension CategoryEditor {
    public static let resortFailureTitle = "Couldn't sort senders again"

    /// The banner's sentence. It is only shown when nothing was changed.
    public static var resortFailureMessage: String {
        "The model on this \(deviceNoun) didn't answer. Nothing was changed."
    }

    /// Stop pressed before the model answered for anyone: the old answers are back.
    public static let resortStoppedSummary = "Stopped. Nothing was changed."

    static let resortChunk = 10

    /// Forgets every sender's category and asks the local model again, ten senders at a time
    /// so progress can show. Runs `resetUserCategories` then `classifyIntoUserCategories`.
    ///
    /// If the model is unavailable, or answers for no sender at all, the earlier
    /// answers are put back and the state is `.failed`: a model that cannot answer must
    /// not leave every sender unsorted. A sender whose call fails is skipped for the
    /// rest of the run, so the others still get sorted. Any sender left without a new
    /// answer, because its call failed or the run was stopped, gets its earlier
    /// answer back, so a sender kept in the inbox by its category is not suggested
    /// for Sweep meanwhile. Moves no mail.
    public func sortAgain(accounts: [MailAccount], model: (any TextModel)?, engine: SyncEngine, in context: ModelContext) async {
        guard !resortState.isRunning else { return }
        let taxonomy = self.taxonomy
        guard !taxonomy.isEmpty, !accounts.isEmpty else { resortState = .idle; return }
        resortState = .running(done: 0, total: 0)

        guard let model, await ModelRegistry.probe(model).isAvailable else {
            resortState = .failed(message: Self.resortFailureMessage)
            return
        }

        // What each sender said before, so a model that cannot answer changes nothing.
        struct Answer { let key: String?; let evidence: String? }
        var before: [String: Answer] = [:]
        for account in accounts {
            for profile in SenderProfileBuilder.profiles(for: account, in: context) {
                before[profile.key] = Answer(key: profile.userCategoryKey, evidence: profile.userCategoryEvidence)
            }
        }

        engine.isResortingCategories = true
        defer { engine.isResortingCategories = false }
        engine.forgetClassifyFailures()
        for account in accounts { SenderProfileBuilder.resetUserCategories(for: account, in: context, taxonomy: taxonomy) }
        let total = accounts.reduce(0) { $0 + Self.pending(in: $1, taxonomy: taxonomy, context: context, engine: engine) }
        resortState = .running(done: 0, total: total)

        var processed = 0
        var answered = 0
        var stalled = false
        outer: for account in accounts {
            while !Task.isCancelled {
                let waiting = Self.pending(in: account, taxonomy: taxonomy, context: context, engine: engine)
                if waiting == 0 { break }
                let pass = await engine.classifyUserCategories(account: account, model: model, taxonomy: taxonomy, limit: Self.resortChunk)
                answered += pass.answered
                let left = Self.pending(in: account, taxonomy: taxonomy, context: context, engine: engine)
                processed += waiting - left
                resortState = .running(done: min(processed, total), total: total)
                // No sender moved on: the model stopped answering. Do not loop forever.
                if pass.unsupported || left >= waiting { stalled = true; break outer }
            }
            if Task.isCancelled { break }
        }

        // Only a sender with no answer now is restored, so an answer written
        // during the run is never replaced by an older one. Editing is open
        // while a sort runs, so the restore reads the current categories: an
        // answer for a category deleted meanwhile is not put back, and the
        // recommendation follows the category as it is now.
        let current = self.taxonomy
        var kept: Set<String> = []
        for account in accounts {
            for profile in SenderProfileBuilder.profiles(for: account, in: context)
            where profile.userCategoryKey == nil && profile.userCategoryEvidence == nil {
                guard let was = before[profile.key], was.key != nil || was.evidence != nil else { continue }
                let category = current.category(for: was.key)
                if was.key != nil, category == nil { continue }
                SenderProfileBuilder.setUserCategory(category, evidence: was.evidence ?? "", on: profile, taxonomy: current)
                profile.userCategoryEvidence = was.evidence
                kept.insert(profile.key)
            }
        }
        try? context.save()

        if answered == 0, total > 0 {
            resortState = Task.isCancelled ? .finished(summary: Self.resortStoppedSummary) : .failed(message: Self.resortFailureMessage)
            return
        }
        resortState = .finished(summary: Self.summary(accounts: accounts, taxonomy: current, context: context,
                                                      stopped: Task.isCancelled, stalled: stalled, kept: kept))
    }

    public func dismissResort() { resortState = .idle }

    /// The senders `classifyIntoUserCategories` would still ask about.
    static func pending(in account: MailAccount, taxonomy: CategoryTaxonomy, context: ModelContext, engine: SyncEngine) -> Int {
        SenderProfileBuilder.profiles(for: account, in: context).filter {
            (($0.userCategoryKey == nil && $0.userCategoryEvidence == nil)
                || ($0.userCategoryKey != nil && taxonomy.category(for: $0.userCategoryKey) == nil))
                && !engine.isWaitingToRetryClassify($0.key)
        }.count
    }

    private static func summary(accounts: [MailAccount], taxonomy: CategoryTaxonomy, context: ModelContext, stopped: Bool, stalled: Bool,
                                kept: Set<String>) -> String {
        var filed = 0, unsure = 0, waiting = 0
        for account in accounts {
            for profile in SenderProfileBuilder.profiles(for: account, in: context) where !kept.contains(profile.key) {
                if taxonomy.category(for: profile.userCategoryKey) != nil { filed += 1 }
                else if profile.isUnsureWhichCategory(taxonomy: taxonomy) { unsure += 1 }
                else { waiting += 1 }
            }
        }
        var text = "Sorted \(filed) sender\(filed == 1 ? "" : "s") into your categories. \(unsure) \(unsure == 1 ? "is" : "are") not sure which category."
        if !kept.isEmpty {
            text += " \(kept.count) kept \(kept.count == 1 ? "its" : "their") earlier answer because the model gave no new one."
        }
        if waiting > 0 {
            text += stopped ? " Stopped early; \(waiting) will be sorted the next time Grokbox reads."
                : stalled ? " The model stopped answering; \(waiting) will be sorted the next time Grokbox reads."
                : " The model couldn't answer for \(waiting); Grokbox will try again later."
        }
        return text
    }
}
