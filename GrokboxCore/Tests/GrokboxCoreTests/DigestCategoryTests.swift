import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

/// The Brief's "N bulk senders waiting in Sweep" counts what Sweep shows.
@MainActor
@Suite(.serialized)
struct DigestCategoryTests {
    private let family = UserCategory(key: "family", label: "Family", description: "Relatives.", fileOutOfInbox: false)
    private let finance = UserCategory(key: "finance", label: "Finance", description: "Banks.", fileOutOfInbox: true)

    @Test func bulkSendersKeptInTheInboxByTheirCategoryAreNotCountedAsWaitingInSweep() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let account = MailAccount(displayName: "A", username: "a@x", host: "h", port: 1, kind: .generic, security: .tls)
        context.insert(account)
        for (name, key) in [("aunt", "family"), ("bank", "finance"), ("shop", nil), ("cousin", "family")] {
            let profile = SenderProfile(accountID: account.id, address: "\(name)@x.example")
            profile.verdict = .bulk
            profile.pendingUIDs = [1, 2, 3]
            profile.userCategoryKey = key
            context.insert(profile)
        }
        try context.save()
        let taxonomy = CategoryTaxonomy(categories: [family, finance])

        let digest = try DigestBuilder.build(for: [account], in: context, taxonomy: taxonomy)
        #expect(digest.pendingBulkSenders == 2, "bank and shop; the family senders stay in the inbox")
        #expect(digest.pendingBulkMessages == 6)

        RuleStore.set(.sweep, for: "cousin@x.example", in: context)
        let ruled = try DigestBuilder.build(for: [account], in: context, taxonomy: taxonomy)
        #expect(ruled.pendingBulkSenders == 3, "a sweep rule puts a sender back in Sweep, as it does there")

        let profiles = SenderProfileBuilder.profiles(for: account, in: context)
        let shown = CleanupPlan.suggested(from: profiles.map { $0.assessment(taxonomy: taxonomy) }, rules: RuleStore.all(in: context),
                                          policy: .gentle)
        #expect(Set(shown.items.map(\.cluster.address)) == ["bank@x.example", "shop@x.example", "cousin@x.example"])
    }
}
