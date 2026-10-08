import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

private let filing = UserCategory(key: "finance", label: "Finance", description: "Banks and tax.", fileOutOfInbox: true)
private let tagOnly = UserCategory(key: "kids", label: "Kids", description: "School.", fileOutOfInbox: false)

private func cluster(contacted: Bool = false, flagged: Int = 0, userCategory: UserCategory? = nil,
                     category: SenderCategory = .unknown) -> SenderCluster {
    SenderCluster(address: "a@x.example", displayName: "A", domain: "x.example", mailbox: "INBOX", uids: [1, 2], unreadUIDs: [],
                  messageCount: 10, unreadCount: 8, flaggedCount: flagged, sweptCount: 0, newest: .now, oldest: .now,
                  hasUnsubscribeLink: true, unsubscribeValue: nil, supportsOneClickUnsubscribe: false, everContacted: contacted,
                  sampleSubjects: [], category: category, userCategory: userCategory)
}

private func recommend(_ cluster: SenderCluster, category: SenderCategory = .promotion, _ userCategory: UserCategory?) -> Recommender.Result {
    Recommender.recommend(SenderAssessment(cluster: cluster, verdict: .bulk, score: 0, reasons: []), category: category, userCategory: userCategory)
}

struct UserCategoryRecommenderTests {
    @Test func aFilingCategoryFilesAutomatically() {
        let result = recommend(cluster(), filing)
        #expect(result.recommendation == .fileAutomatically)
        #expect(result.reason == "Matches your “Finance” category.")
    }

    @Test func aTagOnlyCategoryKeepsTheMailInTheInbox() {
        let result = recommend(cluster(), tagOnly)
        #expect(result.recommendation == .keep)
        #expect(result.reason == "Matches your “Kids” category.")
    }

    @Test func aCategoryOverridesTheBuiltInAdviceItReplaces() {
        let without = recommend(cluster(), nil)
        #expect(without.recommendation == .unsubscribeAndSweep, "the promotion advice a category displaces")
        #expect(recommend(cluster(), tagOnly).recommendation == .keep)
    }

    @Test func peopleBeatAUserCategory() {
        #expect(recommend(cluster(contacted: true), filing).reason == "You write to them.")
        #expect(recommend(cluster(), category: .person, filing).reason == "Looks like a person.")
        #expect(recommend(cluster(contacted: true), filing).recommendation == .keep)
    }

    @Test func flaggedMailBeatsAUserCategory() {
        let result = recommend(cluster(flagged: 2), filing)
        #expect(result.recommendation == .keep)
        #expect(result.reason == "You flagged 2 of their messages.")
    }

    @Test func receiptsBeatAUserCategory() {
        let result = recommend(cluster(), category: .transactional, filing)
        #expect(result.recommendation == .keep)
        #expect(result.reason == "Receipts and records are worth keeping findable.")
    }

    @Test func noCategoryLeavesTodaysAdviceUntouched() {
        #expect(Recommender.recommend(SenderAssessment(cluster: cluster(), verdict: .bulk, score: 0, reasons: []), category: .promotion).recommendation
                == .unsubscribeAndSweep)
    }

    @Test func aCategoryNeverMakesAnythingAutomaticOnItsOwn() {
        // "File automatically" is advice shown to the user. A plan still needs a sweep rule (ADR-0007).
        let assessment = SenderAssessment(cluster: cluster(userCategory: filing), verdict: .review, score: 0, reasons: [])
        #expect(CleanupPlan.suggested(from: [assessment]).items.isEmpty)
        #expect(CleanupPlan.fromRules([assessment], rules: [:]).items.isEmpty)
    }
}

struct UserCategoryFolderTests {
    @Test func theBuiltInFolderIsTheDefault() {
        #expect(CleanupPlan.Item(cluster: cluster(category: .promotion)).folder == "Grokbox/Promotions")
    }

    @Test func aUserCategoryBeatsTheBuiltInFolder() {
        #expect(CleanupPlan.Item(cluster: cluster(userCategory: filing, category: .promotion)).folder == "Grokbox/Finance")
        #expect(CleanupPlan.Item(cluster: cluster(userCategory: tagOnly, category: .promotion)).folder == "Grokbox/Kids")
    }

    @Test func anExplicitCustomFolderBeatsEverything() {
        let item = CleanupPlan.Item(cluster: cluster(userCategory: filing, category: .promotion), folder: "Grokbox/Mine")
        #expect(item.folder == "Grokbox/Mine")
    }

    @Test func plansBuiltFromRulesKeepTheApprovedFolderWhateverTheUserCategory() {
        let assessment = SenderAssessment(cluster: cluster(userCategory: filing, category: .promotion), verdict: .bulk, score: 0, reasons: [])
        let rules = ["a@x.example": RuleDecision.sweep]
        #expect(CleanupPlan.fromRules([assessment], rules: rules).items.first?.folder == "Grokbox/Promotions",
                "a model answer after approval does not move an approved rule's mail")
        let override = SenderOverride(decision: .sweep, customFolder: "Grokbox/Mine")
        #expect(CleanupPlan.fromRules([assessment], rules: rules, overrides: ["a@x.example": override]).items.first?.folder == "Grokbox/Mine")
    }

    @Test func aSuggestionFromARuleAlsoIgnoresTheUserCategory() {
        let assessment = SenderAssessment(cluster: cluster(userCategory: filing, category: .promotion), verdict: .bulk, score: 0, reasons: [])
        let item = CleanupPlan.suggested(from: [assessment], rules: ["a@x.example": .sweep]).items.first
        #expect(item?.isFromRule == true)
        #expect(item?.folder == "Grokbox/Promotions")
        #expect(CleanupPlan.suggested(from: [assessment]).items.first?.folder == "Grokbox/Finance", "a new suggestion still offers the category folder")
    }
}

struct KeepInInboxCategoryTests {
    private func bulk(_ userCategory: UserCategory?) -> SenderAssessment {
        SenderAssessment(cluster: cluster(userCategory: userCategory, category: .promotion), verdict: .bulk, score: 0, reasons: [])
    }

    @Test func aBulkSenderInAKeepInInboxCategoryIsNotSuggested() {
        #expect(CleanupPlan.suggested(from: [bulk(tagOnly)]).items.isEmpty, "only tagged; it stays in the inbox")
    }

    @Test func aBulkSenderInAFilingCategoryOrNoneIsStillSuggested() {
        #expect(CleanupPlan.suggested(from: [bulk(filing)]).enabledItems.map(\.folder) == ["Grokbox/Finance"])
        #expect(CleanupPlan.suggested(from: [bulk(nil)]).enabledItems.map(\.folder) == ["Grokbox/Promotions"])
    }

    @Test func aSweepRuleTheUserApprovedStillApplies() {
        let rules = ["a@x.example": RuleDecision.sweep]
        let item = CleanupPlan.suggested(from: [bulk(tagOnly)], rules: rules).items.first
        #expect(item?.isEnabled == true)
        #expect(item?.folder == "Grokbox/Promotions", "the rule's folder, not the category's")
        #expect(CleanupPlan.fromRules([bulk(tagOnly)], rules: rules).items.count == 1)
    }

    @Test func clustersWithoutAUserCategoryStillBuild() {
        let old = SenderCluster(address: "a@x", displayName: "A", domain: "", mailbox: "", uids: [], unreadUIDs: [], messageCount: 1, unreadCount: 1,
                                flaggedCount: 0, sweptCount: 0, newest: .now, oldest: .now, hasUnsubscribeLink: false, unsubscribeValue: nil,
                                supportsOneClickUnsubscribe: false, everContacted: false, sampleSubjects: [])
        #expect(old.userCategory == nil)
    }
}
