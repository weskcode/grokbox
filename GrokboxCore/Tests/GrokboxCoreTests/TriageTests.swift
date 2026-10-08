import Foundation
import Testing
@testable import GrokboxCore

struct TriageTests {
    private let defaults = TriageThresholds.standard

    private func triage(_ likelihood: Double?, fallback: Importance = .worthKnowing, thresholds: TriageThresholds? = nil) -> Importance {
        Triage.importance(actionLikelihood: likelihood, fallback: fallback, thresholds: thresholds ?? defaults)
    }

    @Test func defaultsAreTheDocumentedStartingPoints() {
        #expect(defaults.actionRequired == 0.55)
        #expect(defaults.actionNotRequired == 0.20)
        #expect(defaults.categoryConfidence == 0.60)
    }

    @Test(arguments: [
        (0.55, Importance.needsYou), (0.56, .needsYou), (1.0, .needsYou),
        (0.54, .unsure), (0.21, .unsure), (0.2000001, .unsure),
        (0.20, .worthKnowing), (0.19, .worthKnowing), (0.0, .worthKnowing),
    ])
    func boundaryTable(likelihood: Double, expected: Importance) {
        #expect(triage(likelihood) == expected)
    }

    @Test func noLikelihoodKeepsTheFallbackUnchanged() {
        for fallback in Importance.allCases {
            #expect(triage(nil, fallback: fallback) == fallback)
        }
    }

    @Test func aNotANumberLikelihoodIsNoLikelihood() {
        #expect(triage(.nan, fallback: .needsYou) == .needsYou)
    }

    @Test func theNotActionBandKeepsTheFallbackButAContradictedNeedsYouBecomesUnsure() {
        #expect(triage(0.10, fallback: .noise) == .noise)
        #expect(triage(0.10, fallback: .worthKnowing) == .worthKnowing)
        #expect(triage(0.10, fallback: .needsYou) == .unsure, "a contradicted needsYou fails closed, not lowered to worth knowing")
        #expect(triage(0.20, fallback: .needsYou) == .unsure)
        #expect(triage(0.0, fallback: .needsYou) == .unsure)
    }

    @Test func aContradictedNeedsYouIsStillHeldBySweepGuard() {
        let importance = triage(0.01, fallback: .needsYou)
        let facts = [SweepGuard.MessageFacts(uid: 9, subject: "Please sign by Friday", isFlagged: false,
                                             importance: importance, receivedAt: .distantPast)]
        for policy in [CleanupPolicy.gentle, .thorough] {
            #expect(SweepGuard.check(facts, policy: policy).allowed.isEmpty, "\(policy)")
        }
    }

    @Test func aBareOneFromTheModelReadsAsOnePercentNotCertain() {
        let likelihood = Triage.fraction(fromModelNumber: 1)
        #expect(likelihood == 0.01)
        #expect(triage(likelihood, fallback: .noise) == .noise, "a bare 1 does not raise a message to needs you")
        #expect(triage(likelihood, fallback: .needsYou) == .unsure)
    }

    @Test(arguments: [
        (0.0, 0.0), (0.8, 0.8), (0.999, 0.999), (1.0, 0.01), (1.5, 0.015), (55, 0.55), (80, 0.8), (100, 1), (400, 1), (-3, 0), (-0.5, 0),
    ])
    func modelNumbersStrictlyBetweenZeroAndOneAreFractionsAndTheRestArePercents(value: Double, expected: Double) {
        #expect(Triage.fraction(fromModelNumber: value) == expected)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func aModelNumberThatIsNotFiniteIsNoAnswer(value: Double) {
        #expect(Triage.fraction(fromModelNumber: value) == nil)
    }

    @Test func aHighLikelihoodRaisesAnythingToNeedsYou() {
        #expect(triage(0.9, fallback: .noise) == .needsYou)
        #expect(triage(0.9, fallback: .worthKnowing) == .needsYou)
    }

    @Test func theMiddleBandIsUnsureWhateverTheFallbackWas() {
        for fallback in [Importance.needsYou, .worthKnowing, .noise] {
            #expect(triage(0.4, fallback: fallback) == .unsure)
        }
    }

    @Test func customThresholdsMoveTheEdges() {
        let strict = TriageThresholds(actionRequired: 0.8, actionNotRequired: 0.5, categoryConfidence: 0.6)
        #expect(triage(0.79, thresholds: strict) == .unsure)
        #expect(triage(0.80, thresholds: strict) == .needsYou)
        #expect(triage(0.50, thresholds: strict) == .worthKnowing)
    }

    @Test func percentConvertsAndClamps() {
        #expect(Triage.fraction(fromPercent: 55) == 0.55)
        #expect(Triage.fraction(fromPercent: 250) == 1)
        #expect(Triage.fraction(fromPercent: -5) == 0)
        #expect(Triage.fraction(fromPercent: .nan) == 0)
    }

    @Test func readResultInitialisersStillCompileAndDefaultToNoLikelihood() {
        let result = ReadResult(summary: "s", importance: .noise, reason: "r")
        #expect(result.actionLikelihood == nil)
        #expect(ReadResult(summary: "s", importance: .noise, reason: "r", actionLikelihood: 0.3).actionLikelihood == 0.3)
    }
}

struct UnsureImportanceTests {
    private let now = Date()

    @Test func unsureHasALabelAndAMiddleBriefRank() {
        #expect(Importance.unsure.label == "Not sure")
        let message = MessageHeader(accountID: UUID(), uid: 1, mailbox: "INBOX", subject: "s", senderName: "n", senderAddress: "a@x",
                                    receivedAt: now, isUnread: true, isFlagged: false, listUnsubscribe: nil, listUnsubscribePost: nil,
                                    listID: nil, messageID: nil)
        message.importance = .unsure
        #expect(message.briefRank == 1)
        #expect(message.importance == .unsure)
        message.importance = .needsYou
        #expect(message.briefRank == 2)
        message.importance = .noise
        #expect(message.briefRank == 0)
    }

    @Test func sweepGuardHoldsUnsureLikeNeedsYou() {
        let facts = [
            SweepGuard.MessageFacts(uid: 1, subject: "Weekend reads", isFlagged: false, importance: .unsure),
            SweepGuard.MessageFacts(uid: 2, subject: "Weekend reads", isFlagged: false, importance: .needsYou),
            SweepGuard.MessageFacts(uid: 3, subject: "Weekend reads", isFlagged: false, importance: .noise),
            SweepGuard.MessageFacts(uid: 4, subject: "Weekend reads", isFlagged: false, importance: nil),
        ]
        let verdict = SweepGuard.check(facts, keepTransactional: true)
        #expect(verdict.allowed == [3, 4])
        #expect(verdict.held.first { $0.uid == 1 }?.reason == "not sure about")
        #expect(verdict.held.first { $0.uid == 2 }?.reason == "need you")
        #expect(verdict.summary == "Held 2: 1 needs you, 1 might need you")
    }

    @Test func sweepGuardHoldsUnsureUnderEveryPolicy() {
        let facts = [SweepGuard.MessageFacts(uid: 1, subject: "Sale", isFlagged: false, importance: .unsure, receivedAt: .distantPast)]
        for policy in [CleanupPolicy.gentle, .thorough] {
            #expect(SweepGuard.check(facts, policy: policy).allowed.isEmpty)
        }
    }

    @Test func priorityRanksNeedsYouAboveUnsureAboveWorthKnowing() {
        func score(_ importance: Importance) -> PriorityScorer.Result {
            PriorityScorer.score(.init(importance: importance, receivedAt: now, now: now))
        }
        let needs = score(.needsYou), unsure = score(.unsure), worth = score(.worthKnowing), noise = score(.noise)
        #expect(needs.score > unsure.score)
        #expect(unsure.score > worth.score)
        #expect(worth.score > noise.score)
        #expect(unsure.score == 35)
        #expect(unsure.reasons == ["might need you"])
    }
}
