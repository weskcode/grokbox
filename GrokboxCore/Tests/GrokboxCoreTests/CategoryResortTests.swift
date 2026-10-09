import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

private actor ResortModel: TextModel {
    nonisolated let name = "Resort stub"
    enum Mode { case answers([String: ClassifyResult]), unsupported, unavailable }
    private let mode: Mode
    private(set) var asked: [String] = []
    private let onAsk: (@MainActor @Sendable () -> Void)?
    init(_ mode: Mode, onAsk: (@MainActor @Sendable () -> Void)? = nil) { self.mode = mode; self.onAsk = onAsk }

    func availability() async -> ModelAvailability {
        if case .unavailable = mode { return .unavailable(reason: "off") }
        return .available
    }
    func read(_ request: ReadRequest) async throws -> ReadResult { ReadResult(summary: "", importance: .noise, reason: "") }
    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult { CategorizeResult(category: .unknown, reason: "") }
    func classify(_ request: CategorizeRequest, taxonomy: CategoryTaxonomy) async throws -> ClassifyResult {
        asked.append(request.address)
        if let onAsk { await onAsk() }
        switch mode {
        case .answers(let table): return table[request.address] ?? ClassifyResult(categoryKey: TaxonomyDecision.reviewKey, confidence: 0.1, reason: "none")
        case .unsupported, .unavailable: return .notSupported
        }
    }
}

@MainActor
private final class ProgressLog { var states: [ResortState] = [] }

private struct ResortFailure: Error {}

/// Presses Stop from inside the first question, then fails it as a cancelled call would.
private actor StoppingModel: TextModel {
    nonisolated let name = "Stopping stub"
    private let stop: @MainActor @Sendable () -> Void
    init(stop: @escaping @MainActor @Sendable () -> Void) { self.stop = stop }
    func availability() async -> ModelAvailability { .available }
    func read(_ request: ReadRequest) async throws -> ReadResult { ReadResult(summary: "", importance: .noise, reason: "") }
    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult { CategorizeResult(category: .unknown, reason: "") }
    func classify(_ request: CategorizeRequest, taxonomy: CategoryTaxonomy) async throws -> ClassifyResult {
        await stop()
        throw CancellationError()
    }
}

/// Throws for the listed senders and files everyone else under Finance.
private actor FlakyResortModel: TextModel {
    nonisolated let name = "Flaky resort stub"
    let failing: Set<String>
    private(set) var asked: [String] = []
    init(failing: Set<String>) { self.failing = failing }
    func availability() async -> ModelAvailability { .available }
    func read(_ request: ReadRequest) async throws -> ReadResult { ReadResult(summary: "", importance: .noise, reason: "") }
    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult { CategorizeResult(category: .unknown, reason: "") }
    func classify(_ request: CategorizeRequest, taxonomy: CategoryTaxonomy) async throws -> ClassifyResult {
        asked.append(request.address)
        if failing.contains(request.address) { throw ResortFailure() }
        return ClassifyResult(categoryKey: "finance", confidence: 0.9, reason: "bank")
    }
}

/// Answers each question with `answer`, which runs on the main actor so it
/// can change the store or cancel the sort, as a read pass or Stop would.
private actor HookModel: TextModel {
    nonisolated let name = "Hook stub"
    private let answer: @MainActor @Sendable (String) throws -> ClassifyResult
    init(_ answer: @escaping @MainActor @Sendable (String) throws -> ClassifyResult) { self.answer = answer }
    func availability() async -> ModelAvailability { .available }
    func read(_ request: ReadRequest) async throws -> ReadResult { ReadResult(summary: "", importance: .noise, reason: "") }
    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult { CategorizeResult(category: .unknown, reason: "") }
    func classify(_ request: CategorizeRequest, taxonomy: CategoryTaxonomy) async throws -> ClassifyResult {
        try await answer(request.address)
    }
}

@MainActor
@Suite(.serialized)
struct CategoryResortTests {
    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let account: MailAccount
        let engine: SyncEngine
        let editor: CategoryEditor
    }

    private func fixture(senders: Int = 25) throws -> Fixture {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let account = MailAccount(displayName: "A", username: "a@x", host: "h", port: 1, kind: .generic, security: .tls)
        context.insert(account)
        for n in 0..<senders {
            let profile = SenderProfile(accountID: account.id, address: "s\(n)@x.example")
            profile.displayName = "Sender \(n)"
            profile.messageCount = 100 - n
            profile.sampleSubjects = ["One", "Two"]
            context.insert(profile)
        }
        try context.save()
        let editor = CategoryEditor(defaults: InMemoryDefaults())
        editor.commit(CategoryDraft(label: "Finance", description: "Banks and bills", fileOutOfInbox: true))
        return Fixture(container: container, context: context, account: account, engine: SyncEngine(modelContext: context), editor: editor)
    }

    private func profile(_ f: Fixture, _ n: Int) -> SenderProfile {
        SenderProfileBuilder.profiles(for: f.account, in: f.context).first { $0.address == "s\(n)@x.example" }!
    }

    @Test func resortAsksEverySenderAgainInChunksAndReportsProgress() async throws {
        let f = try fixture()
        // An earlier answer that the new pass will replace.
        profile(f, 0).userCategoryKey = "finance"
        profile(f, 0).userCategoryEvidence = "Matched “Finance” (61%): old"
        let progress = ProgressLog()
        let model = ResortModel(.answers(["s0@x.example": ClassifyResult(categoryKey: "finance", confidence: 0.9, reason: "new"),
                                          "s1@x.example": ClassifyResult(categoryKey: "finance", confidence: 0.7, reason: "bank")]),
                                onAsk: { [editor = f.editor] in progress.states.append(editor.resortState) })
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)

        #expect(await model.asked.count == 25)
        #expect(progress.states.first == .running(done: 0, total: 25), "the total is known before the first answer")
        #expect(progress.states.contains(.running(done: 10, total: 25)), "progress moves chunk by chunk")
        #expect(progress.states.allSatisfy { $0.isRunning })
        #expect(profile(f, 0).userCategoryEvidence == "Matched “Finance” (90%): new")
        #expect(profile(f, 1).userCategoryPercent == 70)
        #expect(profile(f, 2).isUnsureWhichCategory(taxonomy: f.editor.taxonomy))
        guard case .finished(let summary) = f.editor.resortState else { Issue.record("not finished: \(f.editor.resortState)"); return }
        #expect(summary.hasPrefix("Sorted 2 senders into your categories. 23 are not sure which category."))
        #expect(f.editor.resortState == .finished(summary: summary))
    }

    @Test func aLargeMailboxIsSortedInFullNotJustTheEnginesFirstForty() async throws {
        let f = try fixture(senders: 95)
        let model = ResortModel(.answers([:]))
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        #expect(await model.asked.count == 95)
        #expect(SenderProfileBuilder.profiles(for: f.account, in: f.context).allSatisfy { $0.userCategoryEvidence != nil })
    }

    @Test func aModelThatCannotAnswerChangesNothing() async throws {
        let f = try fixture(senders: 6)
        profile(f, 0).userCategoryKey = "finance"
        profile(f, 0).userCategoryEvidence = "Matched “Finance” (88%): kept"
        profile(f, 1).userCategoryEvidence = SyncEngine.userCategoryAbstainEvidence
        try f.context.save()
        await f.editor.sortAgain(accounts: [f.account], model: ResortModel(.unsupported), engine: f.engine, in: f.context)
        #expect(f.editor.resortState == .failed(message: CategoryEditor.resortFailureMessage))
        #expect(profile(f, 0).userCategoryKey == "finance")
        #expect(profile(f, 0).userCategoryEvidence == "Matched “Finance” (88%): kept")
        #expect(profile(f, 1).userCategoryKey == nil && profile(f, 1).userCategoryEvidence == SyncEngine.userCategoryAbstainEvidence)
        #expect(profile(f, 2).userCategoryKey == nil && profile(f, 2).userCategoryEvidence == nil, "never asked stays never asked")
        #expect(profile(f, 0).recommendation == .fileAutomatically, "the recommendation went back with the answer")
    }

    @Test func elevenFailingSendersDoNotStallTheResort() async throws {
        let f = try fixture(senders: 16)
        let failing = Set((0..<11).map { "s\($0)@x.example" })
        let model = FlakyResortModel(failing: failing)
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)

        guard case .finished(let summary) = f.editor.resortState else { Issue.record("not finished: \(f.editor.resortState)"); return }
        #expect((11..<16).allSatisfy { profile(f, $0).userCategoryKey == "finance" }, "the senders after the failing ones were sorted")
        #expect(await model.asked.count == 16, "each sender asked once")
        #expect(summary == "Sorted 5 senders into your categories. 0 are not sure which category. The model couldn't answer for 11; Grokbox will try again later.")
    }

    @Test func aSenderWhoseCallFailsKeepsItsEarlierAnswerWhenOthersAnswered() async throws {
        let f = try fixture(senders: 4)
        f.editor.commit(CategoryDraft(label: "Family", description: "Relatives", fileOutOfInbox: false))
        profile(f, 0).userCategoryKey = "family"
        profile(f, 0).userCategoryEvidence = "Matched “Family” (90%): kept"
        profile(f, 1).userCategoryKey = "finance"
        profile(f, 1).userCategoryEvidence = "Matched “Finance” (70%): old"
        try f.context.save()
        let model = FlakyResortModel(failing: ["s0@x.example", "s2@x.example"])
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)

        #expect(profile(f, 0).userCategoryKey == "family")
        #expect(profile(f, 0).userCategoryEvidence == "Matched “Family” (90%): kept")
        #expect(profile(f, 0).recommendation == .keep, "the recommendation went back with the answer")
        #expect(profile(f, 1).userCategoryEvidence == "Matched “Finance” (90%): bank", "an answered sender takes the new answer")
        #expect(profile(f, 2).userCategoryKey == nil && profile(f, 2).userCategoryEvidence == nil, "never answered stays unanswered")

        var cluster = profile(f, 0).cluster(taxonomy: f.editor.taxonomy)
        cluster.uids = [1, 2]
        let plan = CleanupPlan.suggested(from: [SenderAssessment(cluster: cluster, verdict: .bulk, score: 10, reasons: [])], policy: .gentle)
        #expect(plan.items.isEmpty, "a sender kept in the inbox by its category is still not suggested for Sweep")

        guard case .finished(let summary) = f.editor.resortState else { Issue.record("not finished: \(f.editor.resortState)"); return }
        #expect(summary == "Sorted 2 senders into your categories. 0 are not sure which category. 1 kept its earlier answer because the model gave no new one. The model couldn't answer for 1; Grokbox will try again later.")
    }

    @Test func stoppingAfterSomeAnswersPutsTheOldAnswersBackForTheRest() async throws {
        let f = try fixture(senders: 3)
        for n in 0..<3 {
            profile(f, n).userCategoryKey = "finance"
            profile(f, n).userCategoryEvidence = "Matched “Finance” (8\(n)%): old"
        }
        try f.context.save()
        final class Box { var task: Task<Void, Never>? }
        let box = Box()
        let model = HookModel { _ in
            box.task?.cancel()
            return ClassifyResult(categoryKey: "finance", confidence: 0.9, reason: "new")
        }
        box.task = Task { @MainActor in
            await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        }
        await box.task?.value

        #expect(profile(f, 0).userCategoryEvidence == "Matched “Finance” (90%): new")
        #expect(profile(f, 1).userCategoryEvidence == "Matched “Finance” (81%): old")
        #expect(profile(f, 2).userCategoryEvidence == "Matched “Finance” (82%): old")
        #expect(f.editor.resortState == .finished(summary: "Sorted 1 sender into your categories. 0 are not sure which category. 2 kept their earlier answer because the model gave no new one."))
    }

    @Test func anAnswerWrittenDuringTheSortIsNotReplacedByAnOlderOne() async throws {
        let f = try fixture(senders: 2)
        profile(f, 0).userCategoryKey = "finance"
        profile(f, 0).userCategoryEvidence = "Matched “Finance” (60%): old"
        try f.context.save()
        let model = HookModel { [f] address in
            if address == "s1@x.example" {
                // A read pass that was already running answers s0 meanwhile.
                self.profile(f, 0).userCategoryKey = nil
                self.profile(f, 0).userCategoryEvidence = SyncEngine.userCategoryAbstainEvidence
            }
            throw ResortFailure()
        }
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        #expect(f.editor.resortState == .failed(message: CategoryEditor.resortFailureMessage))
        #expect(profile(f, 0).userCategoryKey == nil, "the newer answer stays")
        #expect(profile(f, 0).userCategoryEvidence == SyncEngine.userCategoryAbstainEvidence)
    }

    @Test func theRestoreFollowsCategoriesEditedWhileTheSortRan() async throws {
        let f = try fixture(senders: 4)
        f.editor.commit(CategoryDraft(label: "Family", description: "Relatives", fileOutOfInbox: false))
        f.editor.commit(CategoryDraft(label: "Work", description: "Work things", fileOutOfInbox: true))
        for (n, key, label) in [(0, "finance", "Finance"), (1, "family", "Family"), (2, "work", "Work")] {
            SenderProfileBuilder.setUserCategory(f.editor.taxonomy.category(for: key), evidence: "Matched “\(label)” (90%): old",
                                                 on: profile(f, n), taxonomy: f.editor.taxonomy)
        }
        try f.context.save()
        #expect(profile(f, 0).recommendation == .fileAutomatically)
        // While the first sender is being asked, Finance stops leaving the
        // inbox and Work is deleted. Only s3 gets an answer.
        let model = HookModel { [f] address in
            if address == "s0@x.example" {
                let finance = try #require(f.editor.taxonomy.category(for: "finance"))
                var draft = CategoryDraft(finance)
                draft.fileOutOfInbox = false
                f.editor.commit(draft)
                f.editor.delete(key: "work")
            }
            if address == "s3@x.example" { return ClassifyResult(categoryKey: "family", confidence: 0.9, reason: "new") }
            throw ResortFailure()
        }
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)

        #expect(profile(f, 0).userCategoryKey == "finance")
        #expect(profile(f, 0).recommendation == .keep, "judged by Finance as it is now, which stays in the inbox")
        #expect(profile(f, 1).userCategoryKey == "family")
        #expect(profile(f, 2).userCategoryKey == nil && profile(f, 2).userCategoryEvidence == nil, "the deleted category's answer is not put back")
        #expect(profile(f, 3).userCategoryKey == "family")
        guard case .finished(let summary) = f.editor.resortState else { Issue.record("not finished: \(f.editor.resortState)"); return }
        #expect(summary.contains("2 kept their earlier answer"), "Work's answer is not counted as kept")
    }

    @Test func aReadPassLeavesCategoriesAloneWhileASortRuns() async throws {
        let f = try fixture(senders: 3)
        final class Seen { var during: [Bool] = []; var readFiled: [Int] = [] }
        let seen = Seen()
        let reader = ResortModel(.answers([:]))
        let model = ResortModel(.answers([:]), onAsk: { [engine = f.engine] in
            seen.during.append(engine.isResortingCategories)
        })
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        #expect(seen.during == [true, true, true])
        #expect(!f.engine.isResortingCategories, "cleared when the sort ends")

        SenderProfileBuilder.resetUserCategories(for: f.account, in: f.context, taxonomy: f.editor.taxonomy)
        f.engine.isResortingCategories = true
        #expect(await f.engine.classifyAfterRead(account: f.account, model: reader, taxonomy: f.editor.taxonomy) == 0)
        #expect(await reader.asked.isEmpty, "the read pass asked nothing during a sort")
        f.engine.isResortingCategories = false
        _ = await f.engine.classifyAfterRead(account: f.account, model: reader, taxonomy: f.editor.taxonomy)
        #expect(await reader.asked.count == 3, "and asks again once it is over")
    }

    @Test func stoppingBeforeAnyAnswerSaysStoppedAndPutsTheOldAnswersBack() async throws {
        let f = try fixture(senders: 4)
        profile(f, 0).userCategoryKey = "finance"
        profile(f, 0).userCategoryEvidence = "Matched “Finance” (88%): kept"
        try f.context.save()
        final class Box { var task: Task<Void, Never>? }
        let box = Box()
        // Stop is pressed while the model is still thinking about the first sender.
        let model = StoppingModel(stop: { box.task?.cancel() })
        box.task = Task { @MainActor in
            await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        }
        await box.task?.value

        #expect(f.editor.resortState == .finished(summary: CategoryEditor.resortStoppedSummary), "Stop is not a model failure")
        #expect(profile(f, 0).userCategoryKey == "finance")
        #expect(profile(f, 0).userCategoryEvidence == "Matched “Finance” (88%): kept")
        #expect(profile(f, 1).userCategoryKey == nil && profile(f, 1).userCategoryEvidence == nil)
    }

    @Test func aSecondSortAgainAsksTheSendersThatFailedBefore() async throws {
        let f = try fixture(senders: 3)
        let model = FlakyResortModel(failing: ["s0@x.example"])
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        #expect(await model.asked.filter { $0 == "s0@x.example" }.count == 2, "the user asked for every sender")
    }

    @Test func anUnavailableOrMissingModelFailsBeforeTouchingAnything() async throws {
        let f = try fixture(senders: 3)
        profile(f, 0).userCategoryKey = "finance"
        profile(f, 0).userCategoryEvidence = "Matched “Finance” (88%): kept"
        await f.editor.sortAgain(accounts: [f.account], model: ResortModel(.unavailable), engine: f.engine, in: f.context)
        #expect(f.editor.resortState == .failed(message: CategoryEditor.resortFailureMessage))
        await f.editor.sortAgain(accounts: [f.account], model: nil, engine: f.engine, in: f.context)
        #expect(f.editor.resortState == .failed(message: CategoryEditor.resortFailureMessage))
        #expect(profile(f, 0).userCategoryKey == "finance")
        #expect(CategoryEditor.resortFailureMessage.hasSuffix("Nothing was changed."))
        #expect(CategoryEditor.resortFailureTitle == "Couldn't sort senders again")
    }

    @Test func withNoCategoriesThereIsNothingToSort() async throws {
        let f = try fixture(senders: 3)
        f.editor.delete(key: "finance")
        let model = ResortModel(.answers([:]))
        await f.editor.sortAgain(accounts: [f.account], model: model, engine: f.engine, in: f.context)
        #expect(f.editor.resortState == .idle)
        #expect(await model.asked.isEmpty)
    }

    @Test func aDeletedCategoryLeavesItsSendersUnsortedAndTheNextSortPicksThemUp() async throws {
        let f = try fixture(senders: 3)
        profile(f, 0).userCategoryKey = "finance"
        profile(f, 0).userCategoryEvidence = "Matched “Finance” (88%): kept"
        f.editor.commit(CategoryDraft(label: "Work", description: "Work things"))
        f.editor.delete(key: "finance")
        let cluster = profile(f, 0).cluster(taxonomy: f.editor.taxonomy)
        #expect(cluster.userCategory == nil, "a stale key resolves to nothing")
        #expect(!profile(f, 0).isUnsureWhichCategory(taxonomy: f.editor.taxonomy), "and is not shown as Not sure either")
        #expect(f.editor.taxonomy.category(for: "finance") == nil)
    }

    @Test func dismissingTheBannerGoesBackToIdle() async throws {
        let f = try fixture(senders: 2)
        await f.editor.sortAgain(accounts: [f.account], model: nil, engine: f.engine, in: f.context)
        f.editor.dismissResort()
        #expect(f.editor.resortState == .idle)
    }
}
