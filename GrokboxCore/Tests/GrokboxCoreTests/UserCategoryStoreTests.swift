import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

/// `SenderProfile` as it was written before `userCategoryKey` and
/// `userCategoryEvidence` existed (schema 1.1.0). ADR-0021: a version needs its
/// own copy of the type, or the test would write the new shape and prove nothing.
private enum Schema110 {
    @Model
    final class SenderProfile {
        @Attribute(.unique) var key: String = ""
        var accountID: UUID = UUID()
        var address: String = ""
        var displayName: String = ""
        var domain: String = ""
        var mailbox: String = ""
        var messageCount: Int = 0
        var unreadCount: Int = 0
        var flaggedCount: Int = 0
        var sweptCount: Int = 0
        var pendingUIDs: [UInt32] = []
        var newest: Date = Date.distantPast
        var oldest: Date = Date.distantPast
        var hasUnsubscribeLink: Bool = false
        var unsubscribeValue: String?
        var supportsOneClickUnsubscribe: Bool = false
        var everContacted: Bool = false
        var sampleSubjects: [String] = []
        var score: Int = 0
        var verdictRaw: String = Verdict.review.rawValue
        var reasons: [String] = []
        var categoryRaw: String = SenderCategory.unknown.rawValue
        var categoryEvidence: String = ""
        var categoryConfident: Bool = false
        var categoryFromModel: Bool = false
        var recommendationRaw: String = Recommendation.review.rawValue
        var recommendationReason: String = ""
        var updatedAt: Date = Date()

        init(key: String, address: String) {
            self.key = key
            self.address = address
        }
    }
}

private let finance = UserCategory(key: "finance", label: "Finance", description: "Banks and tax.", fileOutOfInbox: true)
private let taxonomy = CategoryTaxonomy(categories: [finance])

@MainActor
@Suite(.serialized)
struct UserCategoryStoreTests {
    @Test func theSchemaVersionRecordsTheAdditiveChange() {
        #expect(GrokboxSchemaV1.versionIdentifier == Schema.Version(1, 2, 0))
        #expect(GrokboxMigrationPlan.stages.isEmpty, "additive: no stage (ADR-0021)")
    }

    @Test func aStoreWrittenWithoutTheNewFieldsStillOpens() throws {
        let directory = URL.temporaryDirectory.appending(path: "grokbox-usercat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "old.store")
        let accountID = UUID()
        let key = SenderProfile.key(accountID: accountID, address: "alerts@bank.example")

        do {
            let old = try ModelContainer(for: Schema([Schema110.SenderProfile.self]), configurations: ModelConfiguration(url: url))
            let context = ModelContext(old)
            let row = Schema110.SenderProfile(key: key, address: "alerts@bank.example")
            row.accountID = accountID
            row.messageCount = 7
            context.insert(row)
            try context.save()
        }

        let schema = Schema(versionedSchema: GrokboxSchemaV1.self)
        let container = try ModelContainer(for: schema, migrationPlan: GrokboxMigrationPlan.self,
                                           configurations: ModelConfiguration(schema: schema, url: url))
        let context = ModelContext(container)
        let profile = try #require(try context.fetch(FetchDescriptor<SenderProfile>()).first)
        #expect(profile.address == "alerts@bank.example")
        #expect(profile.messageCount == 7)
        #expect(profile.userCategoryKey == nil, "a property added since the store was written reads as nil")
        #expect(profile.userCategoryEvidence == nil)
        #expect(profile.cluster(taxonomy: taxonomy).userCategory == nil)

        profile.userCategoryKey = "finance"
        profile.userCategoryEvidence = "Matched “Finance” (80%)"
        try context.save()
        #expect(try ModelContext(container).fetch(FetchDescriptor<SenderProfile>()).first?.userCategoryKey == "finance")
    }

    @Test func aProfileRoundTripsItsCategoryAndAStaleKeyResolvesToNothing() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let profile = SenderProfile(accountID: UUID(), address: "alerts@bank.example")
        profile.userCategoryKey = "finance"
        profile.userCategoryEvidence = "Matched “Finance” (82%): bank statements"
        context.insert(profile)
        try context.save()

        let fetched = try #require(try context.fetch(FetchDescriptor<SenderProfile>()).first)
        #expect(fetched.userCategoryKey == "finance")
        #expect(fetched.userCategoryEvidence == "Matched “Finance” (82%): bank statements")
        #expect(fetched.cluster(taxonomy: taxonomy).userCategory == finance)
        #expect(fetched.assessment(taxonomy: taxonomy).cluster.userCategory == finance)

        let renamed = CategoryTaxonomy(categories: [UserCategory(key: "money", label: "Money", description: "d")])
        #expect(fetched.cluster(taxonomy: renamed).userCategory == nil, "a key no longer in the taxonomy resolves to nil")
        #expect(fetched.cluster(taxonomy: .empty).userCategory == nil)
        #expect(fetched.userCategoryKey == "finance", "resolving never rewrites the stored key")
    }
}

@MainActor
@Suite(.serialized)
struct UserCategoryBuilderTests {
    private func seed(_ context: ModelContext, addresses: [String]) throws -> MailAccount {
        let account = MailAccount(displayName: "A", username: "a@x", host: "h", port: 1, kind: .generic, security: .tls)
        context.insert(account)
        var uid: UInt32 = 0
        for address in addresses {
            for m in 0..<4 {
                uid += 1
                context.insert(MessageHeader(
                    accountID: account.id, uid: uid, mailbox: "INBOX", subject: "Offer \(m) 50% off", senderName: "Sender", senderAddress: address,
                    receivedAt: Date(timeIntervalSinceNow: -Double(m) * 3600), isUnread: true, isFlagged: false,
                    listUnsubscribe: "<https://x.example/u>", listUnsubscribePost: nil, listID: nil, messageID: nil))
            }
        }
        try context.save()
        return account
    }

    @Test func rebuildKeepsUserCategoriesAndAppliesThemToTheRecommendation() throws {
        let container = ModelContainer.grokboxTestContainer(); let context = container.mainContext
        let account = try seed(context, addresses: ["a@x.example", "b@x.example"])
        try SenderProfileBuilder.rebuild(for: account, in: context, taxonomy: taxonomy)
        let a = try #require(SenderProfileBuilder.profiles(for: account, in: context).first { $0.address == "a@x.example" })
        #expect(a.recommendationReason != "Matches your “Finance” category.", "no category yet")

        SenderProfileBuilder.setUserCategory(finance, evidence: "Matched “Finance” (90%)", on: a, taxonomy: taxonomy)
        #expect(a.recommendation == .fileAutomatically)
        #expect(a.recommendationReason == "Matches your “Finance” category.")

        try SenderProfileBuilder.rebuild(for: account, in: context, taxonomy: taxonomy)
        let again = try #require(SenderProfileBuilder.profiles(for: account, in: context).first { $0.address == "a@x.example" })
        #expect(again.userCategoryKey == "finance", "the row is upserted, not recreated")
        #expect(again.userCategoryEvidence == "Matched “Finance” (90%)")
        #expect(again.recommendation == .fileAutomatically)
        #expect(again.recommendationReason == "Matches your “Finance” category.")
        let b = try #require(SenderProfileBuilder.profiles(for: account, in: context).first { $0.address == "b@x.example" })
        #expect(b.userCategoryKey == nil && b.userCategoryEvidence == nil)

        let assessed = SenderProfileBuilder.assessments(for: account, in: context, taxonomy: taxonomy)
        #expect(assessed.first { $0.cluster.address == "a@x.example" }?.cluster.userCategory == finance)
    }

    @Test func aRecordedAbstainStoresNoKeyButEvidence() throws {
        let container = ModelContainer.grokboxTestContainer(); let context = container.mainContext
        let account = try seed(context, addresses: ["a@x.example"])
        try SenderProfileBuilder.rebuild(for: account, in: context, taxonomy: taxonomy)
        let profile = try #require(SenderProfileBuilder.profiles(for: account, in: context).first)
        SenderProfileBuilder.setUserCategory(nil, evidence: "Not sure which of your categories fits", on: profile, taxonomy: taxonomy)
        #expect(profile.userCategoryKey == nil)
        #expect(profile.userCategoryEvidence == "Not sure which of your categories fits")
    }

    @Test func resetClearsKeyAndEvidenceSoASenderCanBeSortedAgain() throws {
        let container = ModelContainer.grokboxTestContainer(); let context = container.mainContext
        let account = try seed(context, addresses: ["a@x.example", "b@x.example", "c@x.example"])
        try SenderProfileBuilder.rebuild(for: account, in: context, taxonomy: taxonomy)
        let profiles = SenderProfileBuilder.profiles(for: account, in: context).sorted { $0.address < $1.address }
        SenderProfileBuilder.setUserCategory(finance, evidence: "hit", on: profiles[0], taxonomy: taxonomy)
        SenderProfileBuilder.setUserCategory(nil, evidence: "abstain", on: profiles[1], taxonomy: taxonomy)

        #expect(SenderProfileBuilder.resetUserCategories(for: account, in: context, taxonomy: taxonomy) == 2)
        for profile in profiles {
            #expect(profile.userCategoryKey == nil && profile.userCategoryEvidence == nil)
        }
        #expect(profiles[0].recommendationReason != "Matches your “Finance” category.", "the recommendation no longer cites the category")
        #expect(SenderProfileBuilder.resetUserCategories(for: account, in: context, taxonomy: taxonomy) == 0)
    }

    @Test func resetLeavesOtherAccountsAlone() throws {
        let container = ModelContainer.grokboxTestContainer(); let context = container.mainContext
        let mine = try seed(context, addresses: ["a@x.example"])
        let other = MailAccount(displayName: "B", username: "b@x", host: "h", port: 1, kind: .generic, security: .tls)
        context.insert(other)
        let theirs = SenderProfile(accountID: other.id, address: "z@x.example")
        theirs.userCategoryKey = "finance"
        theirs.userCategoryEvidence = "hit"
        context.insert(theirs)
        try context.save()
        SenderProfileBuilder.resetUserCategories(for: mine, in: context, taxonomy: taxonomy)
        #expect(theirs.userCategoryKey == "finance")
    }
}

@MainActor
@Suite(.serialized)
struct RecommendationRefreshTests {
    @Test func refreshRedoesOnlySendersWithACategoryFromTheirProfiles() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let account = MailAccount(displayName: "A", username: "a@x", host: "h", port: 1, kind: .generic, security: .tls)
        context.insert(account)
        let filed = SenderProfile(accountID: account.id, address: "alerts@bank.example")
        filed.userCategoryKey = "finance"
        filed.messageCount = 9
        let plain = SenderProfile(accountID: account.id, address: "news@shop.example")
        plain.recommendationReason = "untouched"
        context.insert(filed); context.insert(plain)
        try context.save()

        let out = CategoryTaxonomy(categories: [UserCategory(key: "finance", label: "Finance", description: "d", fileOutOfInbox: true)])
        #expect(try SenderProfileBuilder.refreshRecommendations(for: account, in: context, taxonomy: out) == 1)
        #expect(filed.recommendation == .fileAutomatically)
        #expect(plain.recommendationReason == "untouched")

        let kept = CategoryTaxonomy(categories: [UserCategory(key: "finance", label: "Finance", description: "d", fileOutOfInbox: false)])
        try SenderProfileBuilder.refreshRecommendations(for: account, in: context, taxonomy: kept)
        #expect(filed.recommendation == .keep)

        try SenderProfileBuilder.refreshRecommendations(for: account, in: context, taxonomy: .empty)
        #expect(filed.recommendationReason != "Matches your “Finance” category.", "a deleted category stops applying")
        #expect(filed.messageCount == 9, "counts come from the profile, not a rebuild")
    }
}
