import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

@MainActor
@Suite(.serialized)
struct NotSureDecisionTests {
    private func message(_ context: ModelContext, uid: UInt32, importance: Importance?, subject: String = "Re: Thursday") -> MessageHeader {
        let m = MessageHeader(accountID: UUID(), uid: uid, mailbox: "INBOX", subject: subject, senderName: "Priya Nair",
                              senderAddress: "priya@x.example", receivedAt: .now, isUnread: true, isFlagged: false,
                              listUnsubscribe: nil, listUnsubscribePost: nil, listID: nil, messageID: nil)
        m.importance = importance
        m.importanceReason = "no clear question"
        context.insert(m)
        return m
    }

    @Test func needsMeMovesItToNeedsYouAndSaves() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let m = message(context, uid: 1, importance: .unsure)
        let receipt = try #require(try NotSureDecision.apply(.needsMe, to: [m], in: context))
        #expect(m.importance == .needsYou)
        #expect(m.briefRank == 2)
        #expect(m.importanceReason == NotSureDecision.needsMeReason)
        #expect(receipt.count == 1)
        #expect(!context.hasChanges, "saved the way Later is")
    }

    @Test func notForMeMakesItWorthKnowingAndNeverHidesIt() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let m = message(context, uid: 1, importance: .unsure)
        try NotSureDecision.apply(.notForMe, to: [m], in: context)
        #expect(m.importance == .worthKnowing)
        #expect(m.briefRank == 1, "still in the Brief")
        #expect(m.isInInbox && !m.isSweptLocally && !m.isSnoozed)
        #expect(m.importanceReason == NotSureDecision.notForMeReason)
    }

    @Test func undoPutsBothFieldsBack() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let m = message(context, uid: 1, importance: .unsure)
        for choice in [NotSureChoice.needsMe, .notForMe] {
            let receipt = try #require(try NotSureDecision.apply(choice, to: [m], in: context))
            try receipt.undo(in: context)
            #expect(m.importance == .unsure)
            #expect(m.briefRank == 1)
            #expect(m.importanceReason == "no clear question")
        }
    }

    @Test func onlyNotSureMessagesInAThreadChange() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let unsure = message(context, uid: 1, importance: .unsure)
        let needs = message(context, uid: 2, importance: .needsYou)
        let worth = message(context, uid: 3, importance: .worthKnowing)
        let receipt = try #require(try NotSureDecision.apply(.notForMe, to: [unsure, needs, worth], in: context))
        #expect(receipt.count == 1)
        #expect(unsure.importance == .worthKnowing)
        #expect(needs.importance == .needsYou)
        #expect(worth.importance == .worthKnowing)
        #expect(needs.importanceReason == "no clear question", "untouched")
    }

    @Test func aMessageThatIsNotNotSureIsLeftAlone() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let m = message(context, uid: 1, importance: .needsYou)
        #expect(try NotSureDecision.apply(.notForMe, to: [m], in: context) == nil)
        #expect(m.importance == .needsYou)
    }

    @Test func notSureRowsDoNotTakeNowSlots() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let messages = [message(context, uid: 1, importance: .needsYou), message(context, uid: 2, importance: .unsure, subject: "A"),
                        message(context, uid: 3, importance: .unsure, subject: "B"), message(context, uid: 4, importance: .worthKnowing, subject: "C")]
        let ranked = BriefRanking.rank(messages, contactCounts: [:])
        #expect(ranked.notSure.count == 2)
        let needsYou = ranked.filter { $0.message.importance == .needsYou }
        #expect(needsYou.count == 1, "the Now list is built from needs-you rows only")
        #expect(Set(ranked.notSure.map(\.id)).isDisjoint(with: needsYou.map(\.id)))
    }

    @Test func theReasonLineIsHonestAndKeepsTheReasonTheMessageCarries() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let m = message(context, uid: 1, importance: .unsure)
        let item = BriefRanking.rank([m], contactCounts: ["priya@x.example": 2]).first!
        let line = NotSureReason.line(for: item)
        #expect(line.hasPrefix("might need a reply; Grokbox isn't sure"))
        #expect(line.contains("no clear question"))
        #expect(line.contains("someone you have written to"))
        #expect(!line.contains("might need you"), "the scorer's own phrase is not repeated")
        #expect(line.components(separatedBy: "no clear question").count == 2, "no repeats")

        m.importanceReason = "rules"
        let plain = NotSureReason.line(for: BriefRanking.rank([m], contactCounts: [:]).first!)
        #expect(!plain.contains("rules"), "placeholder reasons say nothing to a reader")
    }

    @Test func voiceOverReadsTheReason() {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        defer { withExtendedLifetime(container) {} }
        let m = message(context, uid: 1, importance: .unsure)
        let spoken = BriefRanking.spokenSummary(BriefRanking.rank([m], contactCounts: [:]).first!)
        #expect(spoken.contains("Not sure"))
        #expect(spoken.contains("Grokbox isn't sure"))
        #expect(spoken.contains("no clear question"))
    }
}
