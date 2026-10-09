import Foundation
import Testing
import SwiftData
import Observation
@testable import GrokboxCore

private struct ScriptedFailure: Error {}

/// Answers `classify` from a per-address script and records every question.
private actor ClassifyingModel: TextModel {
    nonisolated let name = "Classifying stub"
    private var script: [String: Result<ClassifyResult, ScriptedFailure>]
    private(set) var asked: [String] = []
    private(set) var requests: [CategorizeRequest] = []
    private(set) var taxonomies: [CategoryTaxonomy] = []

    init(_ script: [String: Result<ClassifyResult, ScriptedFailure>]) { self.script = script }

    func set(_ address: String, _ result: Result<ClassifyResult, ScriptedFailure>) { script[address] = result }
    func resetAsked() { asked = [] }

    func availability() async -> ModelAvailability { .available }
    func read(_ request: ReadRequest) async throws -> ReadResult { ReadResult(summary: "", importance: .noise, reason: "") }
    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult { CategorizeResult(category: .unknown, reason: "") }

    func classify(_ request: CategorizeRequest, taxonomy: CategoryTaxonomy) async throws -> ClassifyResult {
        asked.append(request.address)
        requests.append(request)
        taxonomies.append(taxonomy)
        return try (script[request.address] ?? .success(ClassifyResult(categoryKey: nil, confidence: 0, reason: "no script"))).get()
    }
}

/// Throws `CancellationError` for the listed senders, after running `onCancel`
/// (which can cancel the pass's task, as Stop does). Answers Finance otherwise.
private actor CancellingModel: TextModel {
    nonisolated let name = "Cancelling stub"
    let cancelling: Set<String>
    private let onCancel: @MainActor @Sendable () -> Void
    private(set) var asked: [String] = []
    init(cancelling: Set<String>, onCancel: @escaping @MainActor @Sendable () -> Void = {}) {
        self.cancelling = cancelling
        self.onCancel = onCancel
    }
    func availability() async -> ModelAvailability { .available }
    func read(_ request: ReadRequest) async throws -> ReadResult { ReadResult(summary: "", importance: .noise, reason: "") }
    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult { CategorizeResult(category: .unknown, reason: "") }
    func classify(_ request: CategorizeRequest, taxonomy: CategoryTaxonomy) async throws -> ClassifyResult {
        asked.append(request.address)
        if cancelling.contains(request.address) {
            await onCancel()
            throw CancellationError()
        }
        return ClassifyResult(categoryKey: "finance", confidence: 0.9, reason: "bank")
    }
}

/// A model written before user categories: it inherits the "not supported" default.
private actor LegacyModel: TextModel {
    nonisolated let name = "Legacy"
    private(set) var calls = 0
    func availability() async -> ModelAvailability { .available }
    func read(_ request: ReadRequest) async throws -> ReadResult { ReadResult(summary: "", importance: .noise, reason: "") }
    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult { calls += 1; return CategorizeResult(category: .unknown, reason: "") }
}

private let finance = UserCategory(key: "finance", label: "Finance", description: "Banks, cards and tax.", fileOutOfInbox: true)
private let kids = UserCategory(key: "kids", label: "Kids", description: "School and clubs.", fileOutOfInbox: false)
private let taxonomy = CategoryTaxonomy(categories: [finance, kids])

private func hit(_ key: String, _ confidence: Double, _ reason: String = "looks right") -> Result<ClassifyResult, ScriptedFailure> {
    .success(ClassifyResult(categoryKey: key, confidence: confidence, reason: reason))
}

@MainActor
@Suite(.serialized)
struct UserCategoryPassTests {
    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let account: MailAccount
        let engine: SyncEngine
        let profiles: [String: SenderProfile]
    }

    /// Senders ordered by message count, largest first: bank 50, school 40, shop 30, odd 20, broken 10.
    private func fixture(extra: Int = 0) throws -> Fixture {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let account = MailAccount(displayName: "A", username: "a@x", host: "h", port: 1, kind: .generic, security: .tls)
        context.insert(account)
        var profiles: [String: SenderProfile] = [:]
        let senders = [("bank", 50), ("school", 40), ("shop", 30), ("odd", 20), ("broken", 10)]
            + (0..<extra).map { ("extra\($0)", 5) }
        for (name, count) in senders {
            let profile = SenderProfile(accountID: account.id, address: "\(name)@x.example")
            profile.displayName = name.capitalized
            profile.messageCount = count
            profile.unreadCount = count / 2
            profile.sampleSubjects = ["Subject one for \(name)", "Subject two", "Subject three"]
            context.insert(profile)
            profiles[name] = profile
        }
        try context.save()
        return Fixture(container: container, context: context, account: account, engine: SyncEngine(modelContext: context), profiles: profiles)
    }

    private let script: [String: Result<ClassifyResult, ScriptedFailure>] = [
        "bank@x.example": hit("finance", 0.82, "bank statements"),
        "school@x.example": hit("kids", 0.95, ""),
        "shop@x.example": hit("finance", 0.40, "maybe"),
        "odd@x.example": hit("__review__", 0.99),
        "broken@x.example": .failure(ScriptedFailure()),
    ]

    @Test func endToEndHitsAbstainsAndFailures() async throws {
        let f = try fixture()
        let model = ClassifyingModel(script)
        let filed = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy, limit: 40)

        #expect(filed == 2)
        #expect(f.profiles["bank"]?.userCategoryKey == "finance")
        #expect(f.profiles["bank"]?.userCategoryEvidence == "Matched “Finance” (82%): bank statements")
        #expect(f.profiles["bank"]?.recommendation == .fileAutomatically)
        #expect(f.profiles["school"]?.userCategoryKey == "kids")
        #expect(f.profiles["school"]?.userCategoryEvidence == "Matched “Kids” (95%)", "no reason, no trailing colon")
        #expect(f.profiles["school"]?.recommendation == .keep)

        for abstained in ["shop", "odd"] {
            #expect(f.profiles[abstained]?.userCategoryKey == nil, "\(abstained) stays unsorted")
            #expect(f.profiles[abstained]?.userCategoryEvidence == "Not sure which of your categories fits")
        }
        #expect(f.profiles["broken"]?.userCategoryKey == nil)
        #expect(f.profiles["broken"]?.userCategoryEvidence == nil, "an error leaves the sender unasked")
        #expect(await model.asked.count == 5, "one failure did not stop the pass")
    }

    @Test func anAbstainIsNotRetriedButAFailureIs() async throws {
        let f = try fixture()
        let model = ClassifyingModel(script)
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        await model.resetAsked()
        await model.set("broken@x.example", hit("finance", 0.7, "now it works"))

        let later = Date().addingTimeInterval(SyncEngine.classifyRetryInterval + 1)
        let second = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy, now: later)
        #expect(await model.asked == ["broken@x.example"], "only the never-answered sender is asked again, once the retry interval is up")
        #expect(second == 1)
        #expect(f.profiles["broken"]?.userCategoryKey == "finance")
        #expect(f.profiles["shop"]?.userCategoryEvidence == "Not sure which of your categories fits", "abstain survives")
    }

    @Test func aFailedSenderIsNotAskedAgainUntilTheRetryInterval() async throws {
        let f = try fixture()
        let model = ClassifyingModel(script)
        let first = await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        #expect(first.failed == 1)
        #expect(first.filed == 2 && first.abstained == 2)
        await model.resetAsked()

        let soon = Date().addingTimeInterval(SyncEngine.classifyRetryInterval - 60)
        let second = await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy, now: soon)
        #expect(await model.asked.isEmpty, "the next IDLE-triggered read does not ask the failing sender again")
        #expect(second == SyncEngine.UserCategoryPass())
    }

    @Test func aStoppedPassRecordsNoFailureSoTheNextReadAsksAgain() async throws {
        let f = try fixture()
        final class Box { var task: Task<SyncEngine.UserCategoryPass, Never>? }
        let box = Box()
        let model = CancellingModel(cancelling: ["bank@x.example"], onCancel: { box.task?.cancel() })
        box.task = Task { @MainActor in
            await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        }
        let pass = try #require(await box.task?.value)
        #expect(pass.failed == 0, "Stop is not a model failure")
        #expect(await model.asked == ["bank@x.example"], "nothing more is asked once stopped")
        let bank = try #require(f.profiles["bank"])
        #expect(!f.engine.isWaitingToRetryClassify(bank.key))

        let next = await f.engine.classifyUserCategories(account: f.account, model: CancellingModel(cancelling: []), taxonomy: taxonomy)
        #expect(next.filed == 5, "the next read pass sorts the stopped sender with the rest")
        #expect(bank.userCategoryKey == "finance")
    }

    @Test func aCancelledCallInsideARunningPassIsNotAFailureEither() async throws {
        let f = try fixture()
        final class Box { var task: Task<SyncEngine.UserCategoryPass, Never>? }
        let box = Box()
        let model = CancellingModel(cancelling: ["bank@x.example"], onCancel: { box.task?.cancel() })
        box.task = Task { @MainActor in
            await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        }
        let pass = try #require(await box.task?.value)
        #expect(pass.failed == 0, "the task was stopped, so the throw is not the model's fault")
        let bank = try #require(f.profiles["bank"])
        #expect(!f.engine.isWaitingToRetryClassify(bank.key))
    }

    @Test func aCancellationErrorFromATaskThatWasNotStoppedIsAFailure() async throws {
        let f = try fixture()
        let model = CancellingModel(cancelling: ["bank@x.example"])
        let pass = await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        #expect(pass.failed == 1, "a backend that gives up on its own is a failure, not a stop")
        #expect(pass.filed == 4, "the pass went on to the other senders")
        let bank = try #require(f.profiles["bank"])
        #expect(f.engine.isWaitingToRetryClassify(bank.key), "it goes on the retry list so it cannot starve the pass")
    }

    @Test func theRetryListDoesNotRedrawViews() async throws {
        let f = try fixture()
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        let bank = try #require(f.profiles["bank"])
        withObservationTracking { _ = f.engine.isWaitingToRetryClassify(bank.key) } onChange: { flag.fired = true }
        _ = await f.engine.classifyUserCategories(account: f.account, model: ClassifyingModel(script), taxonomy: taxonomy)
        f.engine.forgetClassifyFailures()
        #expect(!flag.fired, "bookkeeping only; nothing on screen reads it")
    }

    @Test func elevenFailingSendersDoNotStarveTheRest() async throws {
        let f = try fixture(extra: 11)
        // The eleven largest senders fail every time; the five named ones answer.
        for profile in f.profiles.values where !profile.address.hasPrefix("extra") { profile.messageCount = 1 }
        try f.context.save()
        var failing = script
        for n in 0..<11 { failing["extra\(n)@x.example"] = .failure(ScriptedFailure()) }
        let model = ClassifyingModel(failing)

        let first = await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy, limit: 10)
        #expect(first.failed == 10 && first.answered == 0)
        let second = await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy, limit: 10)
        #expect(second.failed == 2, "the eleventh failing sender and broken@")
        #expect(second.filed == 2, "bank and school were reached")
        #expect(f.profiles["bank"]?.userCategoryKey == "finance")
        #expect(f.profiles["school"]?.userCategoryKey == "kids")
        let asked = await model.asked
        #expect(asked.filter { $0.hasPrefix("extra") }.count == 11, "no failing sender was asked twice")
    }

    @Test func aRealAnswerThatReadsLikeNotSupportedDoesNotStopThePass() async throws {
        let f = try fixture()
        var lookalike = script
        lookalike["bank@x.example"] = .success(ClassifyResult(categoryKey: nil, confidence: 0, reason: "not supported"))
        let model = ClassifyingModel(lookalike)
        let pass = await f.engine.classifyUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        #expect(!pass.unsupported)
        #expect(await model.asked.count == 5, "the pass went on past the first sender")
        #expect(f.profiles["bank"]?.userCategoryEvidence == SyncEngine.userCategoryAbstainEvidence, "it is an abstain")
        #expect(ClassifyResult(categoryKey: nil, confidence: 0, reason: "not supported").isSupported)
        #expect(!ClassifyResult.notSupported.isSupported)
    }

    @Test func aResetMakesEverySenderEligibleAgain() async throws {
        let f = try fixture()
        let model = ClassifyingModel(script)
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        await model.resetAsked()

        // As "Sort my senders again" does: forget recent failures, then reset.
        f.engine.forgetClassifyFailures()
        SenderProfileBuilder.resetUserCategories(for: f.account, in: f.context, taxonomy: taxonomy)
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        #expect(await model.asked.count == 5)
    }

    @Test func aKeyRemovedFromTheTaxonomyIsAskedAgain() async throws {
        let f = try fixture()
        let model = ClassifyingModel(script)
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        await model.resetAsked()

        let smaller = CategoryTaxonomy(categories: [finance])
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: smaller)
        let asked = await model.asked
        #expect(asked.contains("school@x.example"), "its key 'kids' is gone")
        #expect(!asked.contains("bank@x.example"), "its key still resolves")
        #expect(!asked.contains("shop@x.example"), "abstains are not stale keys")
        #expect(f.profiles["school"]?.userCategoryKey == nil, "the new answer replaces the stale key")
        #expect(f.profiles["school"]?.userCategoryEvidence == "Not sure which of your categories fits", "kids is not in the smaller taxonomy, so it cannot match")
    }

    @Test func thePassIsBounded() async throws {
        let f = try fixture(extra: 10)
        let model = ClassifyingModel([:])
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy, limit: 3)
        #expect(await model.asked == ["bank@x.example", "school@x.example", "shop@x.example"], "largest senders first, no more than the limit")
    }

    @Test func anEmptyTaxonomyAsksNothing() async throws {
        let f = try fixture()
        let model = ClassifyingModel(script)
        #expect(await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: .empty) == 0)
        #expect(await model.asked.isEmpty)
        #expect(f.profiles.values.allSatisfy { $0.userCategoryKey == nil && $0.userCategoryEvidence == nil })
    }

    @Test func aModelThatCannotClassifyIsLeftAloneAndNothingIsMarkedAttempted() async throws {
        let f = try fixture()
        let legacy = LegacyModel()
        #expect(await f.engine.classifyIntoUserCategories(account: f.account, model: legacy, taxonomy: taxonomy) == 0)
        #expect(f.profiles.values.allSatisfy { $0.userCategoryKey == nil && $0.userCategoryEvidence == nil },
                "a later run with a capable model must still see them as never asked")
        #expect(await legacy.calls == 0, "the legacy model's categorize was never used for this")
    }

    @Test func onlyTheSenderTextAndTheTaxonomyReachTheModel() async throws {
        let f = try fixture()
        let model = ClassifyingModel([:])
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy, limit: 1)
        let request = try #require(await model.requests.first)
        #expect(request.address == "bank@x.example")
        #expect(request.sampleSubjects.count <= 3)
        #expect(request.messageCount == 50)
        #expect(await model.taxonomies.first == taxonomy)
    }

    @Test func otherAccountsAreNotTouched() async throws {
        let f = try fixture()
        let other = MailAccount(displayName: "B", username: "b@x", host: "h", port: 1, kind: .generic, security: .tls)
        f.context.insert(other)
        let theirs = SenderProfile(accountID: other.id, address: "theirs@x.example")
        f.context.insert(theirs)
        try f.context.save()
        let model = ClassifyingModel(script)
        _ = await f.engine.classifyIntoUserCategories(account: f.account, model: model, taxonomy: taxonomy)
        #expect(!(await model.asked.contains("theirs@x.example")))
        #expect(theirs.userCategoryEvidence == nil)
    }

    @Test func evidenceIsBoundedAndRoundsTheConfidence() {
        let long = String(repeating: "r", count: 300)
        let evidence = SyncEngine.userCategoryEvidence(for: finance, ClassifyResult(categoryKey: "finance", confidence: 0.605, reason: " \(long) "))
        #expect(evidence.hasPrefix("Matched “Finance” (61%): "))
        #expect(evidence.count == "Matched “Finance” (61%): ".count + 120)
    }
}
