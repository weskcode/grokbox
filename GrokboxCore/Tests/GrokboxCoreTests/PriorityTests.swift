import Foundation
import Testing
@testable import GrokboxCore

struct DueDateParserTests {
    // Anchor: Wednesday 2 Sep 2026, 10:00 local
    private var anchor: Date {
        var parts = DateComponents(); parts.year = 2026; parts.month = 9; parts.day = 2; parts.hour = 10
        return Calendar.current.date(from: parts)!
    }
    private func day(_ date: Date?) -> Int? { date.map { Calendar.current.component(.day, from: $0) } }

    @Test func relativePhrases() {
        #expect(day(DueDateParser.parse("today", relativeTo: anchor)) == 2)
        #expect(day(DueDateParser.parse("EOD", relativeTo: anchor)) == 2)
        #expect(day(DueDateParser.parse("tomorrow", relativeTo: anchor)) == 3)
        #expect(day(DueDateParser.parse("in 5 days", relativeTo: anchor)) == 7)
        #expect(day(DueDateParser.parse("within 14 days", relativeTo: anchor)) == 16)
        #expect(day(DueDateParser.parse("in 2 weeks", relativeTo: anchor)) == 16)
        #expect(day(DueDateParser.parse("next week", relativeTo: anchor)) == 9)
    }

    @Test func weekdays() {
        #expect(day(DueDateParser.parse("by Friday", relativeTo: anchor)) == 4)
        #expect(day(DueDateParser.parse("Thursday", relativeTo: anchor)) == 3)
        #expect(day(DueDateParser.parse("by Wednesday", relativeTo: anchor)) == 9, "same weekday means next week")
        #expect(day(DueDateParser.parse("next Monday", relativeTo: anchor)) == 14)
        #expect(day(DueDateParser.parse("end of week", relativeTo: anchor)) == 4)
    }

    @Test func ordinalsAndMonths() {
        #expect(day(DueDateParser.parse("the 28th", relativeTo: anchor)) == 28)
        let month = DueDateParser.parse("the 1st", relativeTo: anchor).map { Calendar.current.component(.month, from: $0) }
        #expect(month == 10, "a day already passed rolls to next month")
        #expect(day(DueDateParser.parse("Sep 12", relativeTo: anchor)) == 12)
        #expect(day(DueDateParser.parse("15 October", relativeTo: anchor)) == 15)
    }

    @Test(arguments: [
        ("by Friday 5pm", 9, 4), ("by 5pm Friday", 9, 4), ("by 5 pm on Friday", 9, 4), ("Friday at 17:00", 9, 4), ("Friday 17:00 hours", 9, 4), ("Friday at 1700 hours", 9, 4),
        ("by Mon 5pm", 9, 7), ("by end of day Friday", 9, 4), ("EOD Friday", 9, 4),
        ("today by 5pm", 9, 2), ("by 5pm today", 9, 2), ("5 pm tonight", 9, 2), ("9.30 Friday", 9, 4), ("5.10pm Friday", 9, 4), ("$5.10 due Friday", 9, 4), ("by end of day today", 9, 2),
        ("by 5pm tomorrow", 9, 3), ("by end of day tomorrow", 9, 3),
    ])
    func aTimeOfDayIsNotACountOfDays(hint: String, month: Int, dayOfMonth: Int) {
        expect(hint, month, dayOfMonth)
    }

    @Test(arguments: [
        ("Friday, September 11", 9, 11), ("Monday, Sep 14", 9, 14), ("Mon 14 Sep", 9, 14), ("Friday the 11th", 9, 11),
        ("October 5th", 10, 5), ("the 5th of October", 10, 5), ("Sep 12 at 5pm", 9, 12), ("15 October 5 pm", 10, 15),
        ("15 October 17:00", 10, 15), ("5pm on Sep 12", 9, 12), ("Wednesday, September 2", 9, 2),
        ("September 12, 2026", 9, 12), ("October the 5th", 10, 5),
        ("by 17:30 Sep 12", 9, 12), ("10:30 October 5", 10, 5), ("by 17:00 September 14", 9, 14), ("17.30 Sep 12", 9, 12),
        ("open 9-5 until September 12", 9, 12),
    ])
    func anExplicitDateWinsOverAWeekdayName(hint: String, month: Int, dayOfMonth: Int) {
        expect(hint, month, dayOfMonth)
    }

    @Test(arguments: [
        ("within 2 business days", 9, 4), ("7 calendar days", 9, 9), ("2-3 days", 9, 4), ("5 days from today", 9, 7),
        ("in three days", 9, 5), ("within 24 hours", 9, 3), ("30-day notice", 10, 2),
        ("within thirty (30) days", 10, 2), ("within fourteen (14) days", 9, 16), ("within 14 (fourteen) days", 9, 16),
        ("3 or 4 days", 9, 5), ("between 3 and 5 days", 9, 5), ("in 2 days (Friday)", 9, 4), ("by end of today", 9, 2),
        ("within forty-five (45) days", 10, 17), ("within twenty-four (24) hours", 9, 3), ("security one-time code expires in 2 days", 9, 4),
        ("30+ days", 10, 2), ("5 more business days", 9, 7), ("within 14 days of receipt", 9, 16),
    ])
    func aNumberNextToItsUnitStillCounts(hint: String, month: Int, dayOfMonth: Int) {
        expect(hint, month, dayOfMonth)
    }

    @Test(arguments: [
        ("next week Monday", 9, 7), ("Monday next week", 9, 7), ("Friday next week", 9, 11), ("next Monday", 9, 14),
    ])
    func aWeekdayNextWeekIsInTheFollowingWeek(hint: String, month: Int, dayOfMonth: Int) {
        expect(hint, month, dayOfMonth)
    }

    @Test(arguments: [
        "5 days before October 10", "within 5 days of September 20", "24 hours before Friday", "the day after October 5",
        "2 weeks from Friday", "3 days ago", "a week from today", "thirty days from today", "a week from tomorrow",
        "5 days from tomorrow", "within thirty days of today", "a week after today", "within a week of tomorrow",
    ])
    func anOffsetFromAnotherDateIsNotGuessed(hint: String) {
        #expect(DueDateParser.parse(hint, relativeTo: anchor) == nil)
    }

    @Test(arguments: [
        "Friday, not today", "not today", "by Friday, before tomorrow's meeting", "Friday the 13th", "Friday, 2nd reminder",
        "2 hour meeting Friday", "room 12 may 5", "Sep 12-14", "12-14 Sep", "Sep 12 to Sep 14",
        "2nd week of October", "September 12 through 14", "September 12 thru 14", "September 12 until 14", "September 12 & 13",
        "September 12, 13", "September 12 / 13", "12 through 14 September", "12 & 13 September", "12, 13 September",
    ])
    func aPhraseWhosePartsDisagreeIsNotGuessed(hint: String) {
        #expect(DueDateParser.parse(hint, relativeTo: anchor) == nil)
    }

    @Test(arguments: ["EOD 9/12", "2026-09-12 EOD", "Friday 9/18", "EOD October", "EOD in thirty days",
                      "EOD 18.09", "today 18.09", "by Friday, 18.09.", "Friday 18.9.", "Friday (18.09.2026)", "Friday 18.09.26", "Friday 18-09-2026"])
    func aDateItCannotReadIsNotReplacedByToday(hint: String) {
        #expect(DueDateParser.parse(hint, relativeTo: anchor) == nil)
    }

    @Test(arguments: [Calendar.Identifier.buddhist, .japanese, .persian, .islamicUmmAlQura, .hebrew])
    func aStatedDateIsGregorianWhateverTheReadersCalendar(identifier: Calendar.Identifier) {
        for (hint, month, dayOfMonth) in [("September 12, 2026", 9, 12), ("September 12", 9, 12), ("the 28th", 9, 28)] {
            let date = DueDateParser.parse(hint, relativeTo: anchor, calendar: Calendar(identifier: identifier))
            let parts = date.map { Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: $0) }
            #expect(parts == DateComponents(year: 2026, month: month, day: dayOfMonth), "\(hint)")
        }
    }

    @Test(arguments: ["twenty-one days", "twenty one days", "1.5 weeks", "within 9000000000000000000 weeks", "the 31st"])
    func aNumberItCannotUseIsNotADate(hint: String) {
        #expect(DueDateParser.parse(hint, relativeTo: anchor) == nil)
    }

    @Test(arguments: [
        ("decision by the 15th", 9, 15), ("marketing sign-off by the 20th", 9, 20), ("ASAP, decision needed", 9, 2),
        ("by the 5th may be extended", 9, 5),
    ])
    func aWordThatOnlyStartsLikeAMonthIsNotOne(hint: String, month: Int, dayOfMonth: Int) {
        expect(hint, month, dayOfMonth)
    }

    private func expect(_ hint: String, _ month: Int, _ dayOfMonth: Int) {
        let parts = DueDateParser.parse(hint, relativeTo: anchor)
            .map { Calendar.current.dateComponents([.year, .month, .day], from: $0) }
        #expect(parts == DateComponents(year: 2026, month: month, day: dayOfMonth), "\(hint)")
    }

    @Test func aStatedYearIsKept() {
        let date = DueDateParser.parse("January 5, 2028", relativeTo: anchor)
        #expect(date.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) } == DateComponents(year: 2028, month: 1, day: 5))
    }

    @Test func refusesToGuess() {
        #expect(DueDateParser.parse("by 5pm", relativeTo: anchor) == nil)
        #expect(DueDateParser.parse("one of these days", relativeTo: anchor) == nil)
        #expect(DueDateParser.parse("the day after tomorrow", relativeTo: anchor) == nil)
        #expect(DueDateParser.parse("September 31", relativeTo: anchor) == nil)
        #expect(DueDateParser.parse(nil, relativeTo: anchor) == nil)
        #expect(DueDateParser.parse("", relativeTo: anchor) == nil)
        #expect(DueDateParser.parse("soon", relativeTo: anchor) == nil)
        #expect(DueDateParser.parse("when you get a chance", relativeTo: anchor) == nil)
    }
}

struct PriorityScorerTests {
    private let now = Date()

    @Test func billDueSoonOutranksCasualReply() {
        let bill = PriorityScorer.score(.init(importance: .needsYou, actionType: .pay,
                                              dueAt: Calendar.current.date(byAdding: .day, value: 2, to: now), receivedAt: now, now: now))
        let lunch = PriorityScorer.score(.init(importance: .needsYou, actionType: .reply, receivedAt: now, timesContacted: 5, now: now))
        #expect(bill.score > lunch.score)
        #expect(bill.dueLabel == "Due in 2 days")
        #expect(bill.reasons.contains("money"))
    }

    @Test func overdueIsNamed() {
        let late = PriorityScorer.score(.init(importance: .needsYou, dueAt: Calendar.current.date(byAdding: .day, value: -2, to: now), receivedAt: now, now: now))
        #expect(late.isOverdue)
        #expect(late.dueLabel == "Overdue")
    }

    @Test func flaggedAndKnownContactsRise() {
        let plain = PriorityScorer.score(.init(importance: .worthKnowing, receivedAt: now, now: now))
        let flagged = PriorityScorer.score(.init(importance: .worthKnowing, receivedAt: now, isFlagged: true, now: now))
        let friend = PriorityScorer.score(.init(importance: .worthKnowing, receivedAt: now, timesContacted: 4, now: now))
        #expect(flagged.score > plain.score)
        #expect(friend.score > plain.score)
        #expect(friend.reasons.contains("someone you talk to often"))
    }

    @Test func unansweredMailAgesUpButCaps() {
        let fresh = PriorityScorer.score(.init(importance: .needsYou, receivedAt: now, now: now))
        let week = PriorityScorer.score(.init(importance: .needsYou, receivedAt: Calendar.current.date(byAdding: .day, value: -8, to: now)!, now: now))
        let month = PriorityScorer.score(.init(importance: .needsYou, receivedAt: Calendar.current.date(byAdding: .day, value: -40, to: now)!, now: now))
        #expect(week.score > fresh.score)
        #expect(month.score == week.score, "age pressure is capped")
    }

    @Test func noiseScoresNothing() {
        #expect(PriorityScorer.score(.init(importance: .noise, receivedAt: now, now: now)).score == 0)
    }
}

struct SweepGuardTests {
    private func fact(_ uid: UInt32, _ subject: String, flagged: Bool = false, importance: Importance? = nil) -> SweepGuard.MessageFacts {
        .init(uid: uid, subject: subject, isFlagged: flagged, importance: importance)
    }

    @Test func holdsFlaggedNeedsYouAndTransactional() {
        let verdict = SweepGuard.check([
            fact(1, "50% off everything"),
            fact(2, "Weekend reads", flagged: true),
            fact(3, "Your cart misses you", importance: .needsYou),
            fact(4, "Your order #88213 has shipped"),
            fact(5, "Your receipt from MegaMart"),
            fact(6, "Security: new device sign-in"),
            fact(7, "Flash sale ends tonight", importance: .noise),
        ], keepTransactional: true)
        #expect(verdict.allowed == [1, 7])
        #expect(verdict.held.map(\.uid) == [2, 3, 4, 5, 6])
        #expect(verdict.summary == "Held 5: 3 look transactional, 1 flagged, 1 needs you")
    }

    @Test func holdSummaryAgreesWithItsCount() {
        let one = SweepGuard.check([fact(4, "Your order #88213 has shipped")], keepTransactional: true)
        #expect(one.summary == "Held 1: 1 looks transactional")
        let needs = SweepGuard.check([fact(3, "Can you sign this?", importance: .needsYou)], keepTransactional: true)
        #expect(needs.summary == "Held 1: 1 needs you")
    }

    @Test func transactionalGuardCanBeTurnedOff() {
        let verdict = SweepGuard.check([fact(4, "Your order #88213 has shipped")], keepTransactional: false)
        #expect(verdict.allowed == [4])
        #expect(verdict.summary == nil)
    }

    @Test func wholeWordMatching() {
        #expect(SweepGuard.looksTransactional("Your ticket to CloudScale Conf"))
        #expect(!SweepGuard.looksTransactional("Sticket sale"), "no substring matches inside words")
        #expect(SweepGuard.looksTransactional("Appointment reminder"))
        #expect(!SweepGuard.looksTransactional("5 stories you missed"))
    }
}
