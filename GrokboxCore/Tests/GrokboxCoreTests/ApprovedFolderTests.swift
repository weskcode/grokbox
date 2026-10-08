import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

private let finance = UserCategory(key: "finance", label: "Finance", description: "Banks and tax.", fileOutOfInbox: true)

/// ADR-0007 and ADR-0025: an approved sweep rule keeps filing where the user
/// approved it, whatever the model later says about the sender.
@MainActor
@Suite(.serialized)
struct ApprovedFolderTests {
    private var policy: CleanupPolicy {
        var policy = CleanupPolicy.gentle
        policy.protectRecentDays = 0
        policy.keepNewestPerSender = 0
        policy.guardTransactional = false
        return policy
    }

    @Test func approvingAUserCategoryFolderPinsItAndALaterAnswerDoesNotMoveIt() async throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let mailbox = DemoMailbox(persona: .neglected, flavor: .generic(delimiter: "/", inboxPrefix: false))
        let account = MailAccount(displayName: "Demo", username: mailbox.username, host: "127.0.0.1", port: 0, kind: .demo, security: .none)
        context.insert(account); try context.save()
        DemoRegistry.shared.register(mailbox, for: account.id)
        defer { DemoRegistry.shared.remove(account.id) }

        await SyncEngine(modelContext: context).indexNow(account: account, mode: .full(limit: 10_000))
        let candidates = CleanupPlan.suggested(from: SenderProfileBuilder.assessments(for: account, in: context, taxonomy: .empty), policy: policy)
            .enabledItems.filter { $0.cluster.pendingUIDs.count >= 2 && $0.cluster.category != .transactional }
        try #require(candidates.count >= 2)
        let pinned = candidates[0].cluster, ruled = candidates[1].cluster

        // The user approves one message of a sender the model filed as Finance.
        var approved = pinned
        approved.userCategory = finance
        approved.uids = [pinned.uids[0]]
        let executor = PlanExecutor(modelContext: context)
        await executor.apply(CleanupPlan(items: [CleanupPlan.Item(cluster: approved, markRead: false, disposition: .fileIntoFolders)]),
                             to: account, recordRules: true, guarded: false, policy: policy)
        guard case .finished = executor.phase else { Issue.record("approval: \(executor.phase.label)"); return }
        #expect(RuleStore.overrides(in: context)[pinned.address]?.customFolder == "Grokbox/Finance", "pinned at approval")
        #expect(RuleStore.overrides(in: context)[pinned.address]?.disposition == .fileIntoFolders)

        // A rule approved before the sender had a category.
        RuleStore.set(.sweep, for: ruled.address, in: context)

        // Later the model files both senders under another category.
        for profile in SenderProfileBuilder.profiles(for: account, in: context) where [pinned.address, ruled.address].contains(profile.address) {
            profile.userCategoryKey = "kids"
            profile.userCategoryEvidence = "Matched “Kids” (90%)"
        }
        try context.save()

        let maintainer = Maintainer(modelContext: context, engine: SyncEngine(modelContext: context), executor: executor)
        await maintainer.run(accounts: [account], model: nil, settings: .defaults, policy: policy)
        guard case .finished = maintainer.phase else { Issue.record("tidy-up: \(maintainer.phase.label)"); return }

        let actions = try context.fetch(FetchDescriptor<CleanupAction>()).filter { $0.errorMessage == nil }
        let pinnedFolders = Set(actions.filter { $0.senderAddress == pinned.address }.compactMap(\.labelName))
        let ruledFolders = Set(actions.filter { $0.senderAddress == ruled.address }.compactMap(\.labelName))
        #expect(actions.filter { $0.senderAddress == pinned.address }.count >= 2, "approval and the unattended run both filed")
        #expect(pinnedFolders == ["Grokbox/Finance"])
        #expect(ruledFolders == [ruled.category.folderName], "the folder the rule was approved with")
        #expect(!mailbox.exists("Grokbox/Kids"), "no folder was created from a model answer")
    }
}

/// "Always sweep" from Senders or Sweep records the `Grokbox/<label>` folder
/// the user was shown, and nothing else (ADR-0007, ADR-0025).
@MainActor
@Suite(.serialized)
struct ApproveSweepTests {
    private func cluster(_ address: String = "bank@x.example", userCategory: UserCategory? = finance) -> SenderCluster {
        SenderCluster(address: address, displayName: address, domain: "x.example", mailbox: "INBOX",
                      uids: [1, 2], unreadUIDs: [1, 2], messageCount: 2, unreadCount: 2, flaggedCount: 0, sweptCount: 0,
                      newest: .now, oldest: .now, hasUnsubscribeLink: false, unsubscribeValue: nil,
                      supportsOneClickUnsubscribe: false, everContacted: false, sampleSubjects: [],
                      category: .newsletter, userCategory: userCategory)
    }

    private func override(_ address: String, in context: ModelContext) -> SenderOverride? {
        RuleStore.overrides(in: context)[address]
    }

    @Test func approvingASenderInAUserCategoryPinsItsFolderAndTheRuleFilesThere() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let sender = cluster()
        RuleStore.approveSweep(sender, policy: .gentle, in: context)
        let rule = try #require(override(sender.address, in: context))
        #expect(rule.decision == .sweep)
        #expect(rule.customFolder == "Grokbox/Finance")
        #expect(rule.disposition == .fileIntoFolders)

        let plan = CleanupPlan.fromRules([SenderAssessment(cluster: sender, verdict: .bulk, score: 10, reasons: [])],
                                         rules: RuleStore.all(in: context), policy: .gentle, overrides: RuleStore.overrides(in: context))
        #expect(plan.items.map(\.folder) == ["Grokbox/Finance"], "the folder shown is where the rule files")
    }

    @Test func aKeepRuleTurnedIntoSweepPinsTheFolderToo() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let sender = cluster()
        RuleStore.set(.keep, for: sender.address, in: context)
        RuleStore.approveSweep(sender, policy: .gentle, in: context)
        #expect(override(sender.address, in: context)?.customFolder == "Grokbox/Finance")
    }

    @Test func aSenderWithoutAUserCategoryGetsAPlainSweepRule() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let sender = cluster(userCategory: nil)
        RuleStore.approveSweep(sender, policy: .gentle, in: context)
        #expect(override(sender.address, in: context) == SenderOverride(decision: .sweep))
    }

    @Test func anExistingSweepRuleKeepsTheFolderItWasApprovedWith() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let sender = cluster()
        RuleStore.set(.sweep, for: sender.address, in: context)
        RuleStore.approveSweep(sender, policy: .gentle, in: context)
        #expect(override(sender.address, in: context)?.customFolder == nil)
    }

    @Test func aFolderTheUserChoseIsNeverReplaced() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let sender = cluster()
        RuleStore.setCustomFolder("Clients/VIP", for: sender.address, in: context)
        RuleStore.set(.keep, for: sender.address, in: context)
        RuleStore.approveSweep(sender, policy: .gentle, in: context)
        #expect(override(sender.address, in: context)?.customFolder == "Clients/VIP")
    }

    @Test(arguments: [CleanupPolicy.Disposition.archiveOnly, .trash])
    func mailThatIsNotFiledPinsNoFolder(disposition: CleanupPolicy.Disposition) {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let sender = cluster()
        var policy = CleanupPolicy.gentle
        policy.disposition = disposition
        RuleStore.approveSweep(sender, policy: policy, in: context)
        #expect(override(sender.address, in: context)?.customFolder == nil, "a pin would turn archiving or binning into filing")
        #expect(override(sender.address, in: context)?.disposition == nil)
    }

    @Test func aSweepItemPinsOnlyTheFolderItShowedAsANewSuggestion() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let shown = cluster("shown@x.example"), elsewhere = cluster("elsewhere@x.example"), ruled = cluster("ruled@x.example")
        RuleStore.approveSweep(shown, policy: .gentle, item: CleanupPlan.Item(cluster: shown), in: context)
        RuleStore.approveSweep(elsewhere, policy: .gentle, item: CleanupPlan.Item(cluster: elsewhere, folder: "Newsletters"), in: context)
        RuleStore.approveSweep(ruled, policy: .gentle, item: CleanupPlan.Item(cluster: ruled, isFromRule: true), in: context)
        #expect(override(shown.address, in: context)?.customFolder == "Grokbox/Finance")
        #expect(override(elsewhere.address, in: context)?.customFolder == nil)
        #expect(override(ruled.address, in: context)?.customFolder == nil)
    }

    @Test func theSenderSheetNamesTheFolderApprovalWillUse() {
        let sender = cluster()
        #expect(CleanupPlan.folderAfterApproval(for: sender, override: nil, policy: .gentle) == "Grokbox/Finance")
        #expect(CleanupPlan.folderAfterApproval(for: sender, override: SenderOverride(decision: .sweep), policy: .gentle)
                == SenderCategory.newsletter.folderName, "a rule approved earlier keeps its folder")
        #expect(CleanupPlan.folderAfterApproval(for: cluster(userCategory: nil), override: nil, policy: .gentle)
                == SenderCategory.newsletter.folderName)
    }
}
