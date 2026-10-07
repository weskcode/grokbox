import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

@MainActor
@Suite(.serialized)
struct NotSureCountTests {
    private func message(_ context: ModelContext, account: UUID, uid: UInt32, importance: Importance?) -> MessageHeader {
        let m = MessageHeader(accountID: account, uid: uid, mailbox: "INBOX", subject: "Re: Thursday", senderName: "Priya Nair",
                              senderAddress: "priya@x.example", receivedAt: .now, isUnread: true, isFlagged: false,
                              listUnsubscribe: nil, listUnsubscribePost: nil, listID: nil, messageID: nil)
        m.importance = importance
        context.insert(m)
        return m
    }

    @Test func countsOnlyNotSureMessagesStillInThisAccountsInbox() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let mine = UUID()
        _ = message(context, account: mine, uid: 1, importance: .unsure)
        _ = message(context, account: mine, uid: 2, importance: .unsure)
        _ = message(context, account: mine, uid: 3, importance: .needsYou)
        _ = message(context, account: UUID(), uid: 4, importance: .unsure)
        let swept = message(context, account: mine, uid: 5, importance: .unsure)
        swept.isSweptLocally = true
        let left = message(context, account: mine, uid: 6, importance: .unsure)
        left.isInInbox = false
        #expect(NotSureDecision.inboxCount(accountID: mine, in: context) == 2)
    }

    @Test func answeringTakesAMessageOutOfTheCount() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let mine = UUID()
        let m = message(context, account: mine, uid: 1, importance: .unsure)
        let receipt = try #require(try NotSureDecision.apply(.needsMe, to: [m], in: context))
        #expect(NotSureDecision.inboxCount(accountID: mine, in: context) == 0)
        try receipt.undo(in: context)
        #expect(NotSureDecision.inboxCount(accountID: mine, in: context) == 1)
    }

    @Test func theConfirmationNamesWhereTheMessageWent() {
        #expect(NotSureDecision.confirmation(.needsMe, who: "Priya Nair", movedToNow: true) == "Priya Nair moved to Now.")
        #expect(NotSureDecision.confirmation(.needsMe, who: "Priya Nair", movedToNow: false) == "Priya Nair moved to Then.")
        #expect(NotSureDecision.confirmation(.notForMe, who: "Priya Nair", movedToNow: true) == "Priya Nair moved to Worth knowing.")
    }
}
