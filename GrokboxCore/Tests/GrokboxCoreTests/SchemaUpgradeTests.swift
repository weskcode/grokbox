import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

/// The whole on-disk schema as released at 1.1.0 (develop before ADR-0025),
/// copied so the store this test writes has the shape real users have. Every
/// attribute, default, unique constraint and index matches the 1.1.0 models.
private enum GrokboxSchemaV110: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 1, 0) }
    static var models: [any PersistentModel.Type] {
        [MailAccount.self, MessageHeader.self, ContactedAddress.self, CleanupAction.self,
         SenderRule.self, MailboxSnapshot.self, SenderProfile.self, InboxDigest.self]
    }

    @Model final class MailAccount {
        #Index<MailAccount>([\.username])
        var id: UUID = UUID()
        var displayName: String = ""
        var username: String = ""
        var host: String = ""
        var port: Int = 993
        var kindRaw: String = "generic"
        var securityRaw: String = "tls"
        var createdAt: Date = Date()
        var lastSyncedAt: Date?
        var lastReadAt: Date?
        var lastSyncError: String?
        init(username: String) { self.username = username }
    }

    @Model final class MessageHeader {
        #Index<MessageHeader>([\.accountID], [\.senderAddress], [\.receivedAt], [\.importanceRaw], [\.briefRank], [\.accountID, \.senderAddress], [\.subject])
        var accountID: UUID = UUID()
        var uid: UInt32 = 0
        var mailbox: String = ""
        var subject: String = ""
        var senderName: String = ""
        var senderAddress: String = ""
        var senderDomain: String = ""
        var receivedAt: Date = Date.distantPast
        var isUnread: Bool = true
        var isFlagged: Bool = false
        var listUnsubscribe: String?
        var listUnsubscribePost: String?
        var listID: String?
        var messageID: String?
        var isSweptLocally: Bool = false
        var isInInbox: Bool = true
        var summary: String?
        var importanceRaw: String?
        var importanceReason: String?
        var readAt: Date?
        var briefRank: Int = 0
        var actionTypeRaw: String = "none"
        var dueHint: String?
        var dueAt: Date?
        var isQuick: Bool = false
        var snoozedUntil: Date?
        init(accountID: UUID, uid: UInt32, senderAddress: String) {
            self.accountID = accountID
            self.uid = uid
            self.senderAddress = senderAddress
        }
    }

    @Model final class ContactedAddress {
        @Attribute(.unique) var address: String = ""
        var lastContactedAt: Date = Date.distantPast
        var timesContacted: Int = 0
        init(address: String) { self.address = address; self.timesContacted = 1 }
    }

    @Model final class CleanupAction {
        var id: UUID = UUID()
        var accountID: UUID = UUID()
        var performedAt: Date = Date()
        var kindRaw: String = "archive"
        var senderAddress: String = ""
        var senderName: String = ""
        var mailbox: String = ""
        var uids: [UInt32] = []
        var labelName: String?
        var isUndoable: Bool = true
        var undoneAt: Date?
        var errorMessage: String?
        var uidValidity: UInt32 = 0
        var targetMailbox: String?
        var targetUIDs: [UInt32] = []
        var targetUIDValidity: UInt32 = 0
        var heldUIDs: [UInt32] = []
        var heldSummary: String?
        init(senderAddress: String, uids: [UInt32]) {
            self.senderAddress = senderAddress
            self.uids = uids
        }
    }

    @Model final class SenderRule {
        @Attribute(.unique) var address: String = ""
        var decisionRaw: String = "sweep"
        var createdAt: Date = Date()
        var timesApplied: Int = 0
        var dispositionRaw: String?
        var autoUnsubscribeOverride: Bool?
        var customFolder: String?
        init(address: String) { self.address = address }
    }

    @Model final class MailboxSnapshot {
        @Attribute(.unique) var key: String = ""
        var accountID: UUID = UUID()
        var mailbox: String = ""
        var uidValidity: UInt32 = 0
        var highestUID: UInt32 = 0
        var messageCountOnServer: Int = 0
        var lastIndexedAt: Date = Date()
        init(key: String) { self.key = key }
    }

    @Model final class SenderProfile {
        @Attribute(.unique) var key: String = ""
        #Index<SenderProfile>([\.accountID], [\.verdictRaw])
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
        var verdictRaw: String = "review"
        var reasons: [String] = []
        var categoryRaw: String = "unknown"
        var categoryEvidence: String = ""
        var categoryConfident: Bool = false
        var categoryFromModel: Bool = false
        var recommendationRaw: String = "review"
        var recommendationReason: String = ""
        var updatedAt: Date = Date()
        init(key: String, address: String) { self.key = key; self.address = address }
    }

    @Model final class InboxDigest {
        #Index<InboxDigest>([\.generatedAt], [\.scopeKey])
        var id: UUID = UUID()
        var generatedAt: Date = Date()
        var scopeKey: String = "all"
        var scopeLabel: String = ""
        var headline: String = ""
        var narrative: String = ""
        var topItems: [DigestItem] = []
        var needsYou: Int = 0
        var worthKnowing: Int = 0
        var dueSoon: Int = 0
        var overdue: Int = 0
        var quickWins: Int = 0
        var unreadUnclassified: Int = 0
        var sweptToday: Int = 0
        var heldToday: Int = 0
        var pendingBulkSenders: Int = 0
        var pendingBulkMessages: Int = 0
        var unsubscribeCandidates: Int = 0
        var inboxNow: Int = 0
        init(scopeKey: String) { self.scopeKey = scopeKey }
    }
}

/// The 1.1.0 app opened its store through a plan holding only 1.1.0.
private enum GrokboxMigrationPlanV110: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [GrokboxSchemaV110.self] }
    static var stages: [MigrationStage] { [] }
}

@MainActor
@Suite(.serialized)
struct SchemaUpgradeTests {
    /// ADR-0021: a user's 1.1.0 store opens in this build with every row intact.
    /// If it did not, `GrokboxStore.open` would move it aside and the sweep
    /// rules and the action log (the undo history) would be gone.
    @Test func aRealOneOneZeroStoreOpensThroughGrokboxStoreWithEveryRowKept() throws {
        let directory = URL.temporaryDirectory.appending(path: "grokbox-upgrade-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "default.store")
        let accountID = UUID()
        let profileKey = SenderProfile.key(accountID: accountID, address: "news@shop.example")

        do {
            let schema = Schema(versionedSchema: GrokboxSchemaV110.self)
            let old = try ModelContainer(for: schema, migrationPlan: GrokboxMigrationPlanV110.self,
                                         configurations: ModelConfiguration(schema: schema, url: url))
            let context = ModelContext(old)
            let account = GrokboxSchemaV110.MailAccount(username: "me@example.com")
            account.id = accountID
            context.insert(account)
            let header = GrokboxSchemaV110.MessageHeader(accountID: accountID, uid: 42, senderAddress: "news@shop.example")
            header.importanceRaw = "needsYou"
            header.briefRank = 2
            context.insert(header)
            context.insert(GrokboxSchemaV110.ContactedAddress(address: "friend@example.com"))
            let action = GrokboxSchemaV110.CleanupAction(senderAddress: "news@shop.example", uids: [7, 8])
            action.accountID = accountID
            action.labelName = "Grokbox/Swept"
            context.insert(action)
            let rule = GrokboxSchemaV110.SenderRule(address: "news@shop.example")
            rule.customFolder = "Shopping"
            rule.dispositionRaw = "fileIntoFolders"
            context.insert(rule)
            context.insert(GrokboxSchemaV110.MailboxSnapshot(key: "\(accountID.uuidString)|INBOX"))
            let profile = GrokboxSchemaV110.SenderProfile(key: profileKey, address: "news@shop.example")
            profile.accountID = accountID
            profile.messageCount = 12
            profile.categoryRaw = "promotion"
            context.insert(profile)
            let digest = GrokboxSchemaV110.InboxDigest(scopeKey: "all")
            digest.headline = "Two things need you"
            context.insert(digest)
            try context.save()
        }

        let opened = GrokboxStore.open(url: url)
        #expect(opened.recovery == nil, "the store opened as-is: \(opened.recovery ?? "")")
        #expect(!opened.isEphemeral)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".unreadable") }
        #expect(leftovers.isEmpty, "nothing was moved aside: \(leftovers)")

        let context = ModelContext(opened.container)
        #expect(try context.fetch(FetchDescriptor<MailAccount>()).map(\.id) == [accountID])
        let header = try #require(try context.fetch(FetchDescriptor<MessageHeader>()).first)
        #expect(header.uid == 42)
        #expect(header.importance == .needsYou)
        #expect(try context.fetchCount(FetchDescriptor<ContactedAddress>()) == 1)
        let action = try #require(try context.fetch(FetchDescriptor<CleanupAction>()).first)
        #expect(action.uids == [7, 8])
        #expect(action.labelName == "Grokbox/Swept")
        let rule = try #require(try context.fetch(FetchDescriptor<SenderRule>()).first)
        #expect(rule.address == "news@shop.example")
        #expect(rule.decision == .sweep)
        #expect(rule.customFolder == "Shopping")
        #expect(try context.fetchCount(FetchDescriptor<MailboxSnapshot>()) == 1)
        #expect(try context.fetch(FetchDescriptor<InboxDigest>()).first?.headline == "Two things need you")
        let profile = try #require(try context.fetch(FetchDescriptor<SenderProfile>()).first)
        #expect(profile.key == profileKey)
        #expect(profile.messageCount == 12)
        #expect(profile.category == .promotion)
        #expect(profile.userCategoryKey == nil, "a field added in 1.2.0 reads as nil")
        #expect(profile.userCategoryEvidence == nil)
    }
}
