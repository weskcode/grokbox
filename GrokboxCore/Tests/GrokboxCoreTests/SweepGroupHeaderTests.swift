import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

@MainActor
@Suite(.serialized)
struct SweepGroupHeaderTests {
    private let finance = UserCategory(key: "finance", label: "Finance", description: "Banks")
    private var taxonomy: CategoryTaxonomy { CategoryTaxonomy(categories: [finance]) }

    @Test func aUserCategoryFolderIsTitledWithTheUsersWordAndFlaggedAsTheirs() {
        let header = SweepGroupHeader.make(folder: "Grokbox/Finance", representative: .newsletter, taxonomy: taxonomy)
        #expect(header == SweepGroupHeader(title: "Finance", systemImage: "folder", isUserCategory: true, folder: "Grokbox/Finance"))
    }

    @Test func aBuiltInFolderKeepsItsOwnTitleAndIcon() {
        let header = SweepGroupHeader.make(folder: "Grokbox/Newsletters", representative: .newsletter, taxonomy: taxonomy)
        #expect(header.title == "Newsletters" && header.systemImage == "newspaper" && !header.isUserCategory)
        let deleted = SweepGroupHeader.make(folder: "Grokbox/Finance", representative: .transactional, taxonomy: .empty)
        #expect(deleted.title == "Receipts & records" && !deleted.isUserCategory, "a deleted category is no longer claimed")
    }

    @Test func aPlanGroupsAUserCategorySenderUnderItsFolder() {
        let cluster = SenderCluster(address: "a@x.example", displayName: "A", domain: "x.example", mailbox: "INBOX", uids: [1, 2], unreadUIDs: [],
                                    messageCount: 2, unreadCount: 1, flaggedCount: 0, sweptCount: 0, newest: .now, oldest: .now,
                                    hasUnsubscribeLink: false, unsubscribeValue: nil, supportsOneClickUnsubscribe: false, everContacted: false,
                                    sampleSubjects: [], category: .newsletter, userCategory: finance)
        let plan = CleanupPlan(items: [CleanupPlan.Item(cluster: cluster)])
        let group = plan.byFolder[0]
        #expect(group.folder == "Grokbox/Finance")
        #expect(SweepGroupHeader.make(folder: group.folder, representative: group.category, taxonomy: taxonomy).title == "Finance")
    }

    @Test func theSendersStripPutsNotSureFirstThenYoursThenBuiltIns() throws {
        let container = ModelContainer.grokboxTestContainer()
        defer { withExtendedLifetime(container) {} }
        let account = UUID()
        func profile(_ name: String, count: Int, category: SenderCategory = .unknown, key: String? = nil, evidence: String? = nil) -> SenderProfile {
            let p = SenderProfile(accountID: account, address: "\(name)@x.example")
            p.messageCount = count; p.category = category; p.userCategoryKey = key; p.userCategoryEvidence = evidence
            return p
        }
        let profiles = [
            profile("bank", count: 84, category: .transactional, key: "finance", evidence: "Matched “Finance” (91%): x"),
            profile("school", count: 12, category: .newsletter, evidence: SyncEngine.userCategoryAbstainEvidence),
            profile("watch", count: 77, category: .notification, evidence: SyncEngine.userCategoryAbstainEvidence),
            profile("promo", count: 5, category: .promotion),
            profile("stale", count: 3, category: .promotion, key: "gone", evidence: "Matched “Gone” (80%)"),
        ]
        let chips = SenderFilter.chips(for: profiles, taxonomy: taxonomy)
        #expect(chips.map(\.filter) == [.notSureWhichCategory, .userCategory(key: "finance"), .builtIn(.transactional), .builtIn(.notification),
                                        .builtIn(.newsletter), .builtIn(.promotion)])
        #expect(chips[0].senders == 2 && chips[0].messages == 89)
        #expect(chips[1].senders == 1 && chips[1].messages == 84)
        #expect(SenderFilter.userCategory(key: "gone").matches(profiles[4], taxonomy: taxonomy) == false)
        #expect(SenderFilter.chips(for: profiles, taxonomy: .empty).first?.filter != .notSureWhichCategory, "no categories, no Not sure chip")
    }
}
