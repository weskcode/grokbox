import Foundation

/// Turns the phrases a model extracts ("by Friday", "the 28th", "in 5 days")
/// into dates. Deliberately conservative: an unparseable hint yields nil
/// rather than a guess, because a wrong deadline is worse than none. The same
/// goes for a hint whose parts disagree ("Friday, not today").
public enum DueDateParser {
    public static func parse(_ hint: String?, relativeTo anchor: Date, calendar userCalendar: Calendar = .current) -> Date? {
        guard var text = hint?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        // Mail states Gregorian dates whatever calendar the reader's Mac uses.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = userCalendar.timeZone

        func endOfDay(_ date: Date) -> Date {
            var parts = calendar.dateComponents([.year, .month, .day], from: date)
            parts.hour = 17; parts.minute = 0
            return calendar.date(from: parts) ?? date
        }
        func addDays(_ n: Int) -> Date { endOfDay(calendar.date(byAdding: .day, value: n, to: anchor) ?? anchor) }

        // "9/12" is September or December depending on the sender.
        if text.contains(/\d\/\d|\b\d{4}-\d|\b\d{1,2}-\d{1,2}-\d{2,4}\b/) { return nil }
        // "18.09" is a date or a time, but "$5.10" and "5.10pm" are not dates.
        if text.contains(/(?:^|[^\w$£€.,])(?:0?[1-9]|[12]\d|3[01])\.(?:0?[1-9]|1[0-2])(?!\d|\s*(?:[ap]\.?m|hours|hrs|h)\b)/) { return nil }
        // The time of day is not used, and its digits are not days.
        text.replace(/\b\d{1,2}(?:[:.]\d\d)?\s*[ap]\.?m\b\.?|\b\d{1,2}[:.]\d\d\b(?:\s*(?:hours|hrs|h)\b)?/, with: " ")
        // "forty-five (45) days" says it twice; keep the digits.
        text.replace(/\b(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)[\s-]\w+\s*(?=\(\d)/, with: "")
        if isOffsetFromAnotherDate(text) { return nil }

        // Each part that is read is taken out of the text, so that nothing is
        // read twice. All the dates found have to be the same day.
        var found: [Date] = []

        // "in 5 days", "within 14 days", "in 2 weeks", "5 days from today"
        if let (count, unit, range) = countedUnit(in: text) {
            switch unit {
            case "week": found.append(addDays(count * 7))
            case "day": found.append(addDays(count))
            default: found.append(calendar.date(byAdding: .hour, value: count, to: anchor) ?? anchor)
            }
            text.replaceSubrange(range, with: " ")
        }

        // "sep 12", "12 september", "september 12th, 2027"
        switch monthAndDay(in: text) {
        case .none: break
        case .ambiguous: return nil
        case .date(let month, let day, let year, let range):
            func date(in year: Int) -> Date? {
                let parts = DateComponents(year: year, month: month, day: day)
                return parts.isValidDate(in: calendar) ? calendar.date(from: parts) : nil
            }
            let thisYear = calendar.component(.year, from: anchor)
            let upcoming = date(in: thisYear).flatMap { $0 >= calendar.startOfDay(for: anchor) ? $0 : nil }
            guard let date = year.map(date(in:)) ?? upcoming ?? date(in: thisYear + 1) else { return nil }
            found.append(endOfDay(date))
            text.replaceSubrange(range, with: " ")
        }

        // "a week from today", "within a week of tomorrow", "not today"
        if text.contains(/\b(?:after|from|not)\s+(?:today|tonight|tomorrow)\b|(?:^\s*|\b(?:day|week|month|hour)s?\s+)of\s+(?:today|tonight|tomorrow)\b/) { return nil }
        if text.contains(/\b(?:today|tonight)\b/) { found.append(endOfDay(anchor)) }
        if text.contains("tomorrow") { found.append(addDays(1)) }

        let namesMonth = text.contains(/\b(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b/)

        // "the 28th", "28th", "the 5th"
        if let day = ordinalDay(in: text) {
            var parts = calendar.dateComponents([.year, .month], from: anchor)
            parts.day = day
            guard !namesMonth, parts.isValidDate(in: calendar), let thisMonth = calendar.date(from: parts) else { return nil }
            let isPast = thisMonth < calendar.startOfDay(for: anchor)
            guard let date = isPast ? calendar.date(byAdding: .month, value: 1, to: thisMonth) : thisMonth else { return nil }
            found.append(endOfDay(date))
        }

        // Weekday names: "friday", "next monday", "thu"
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let weekday = weekdays.firstIndex { name in
            text.contains(name) || text.split(separator: " ").contains { $0.hasPrefix(name.prefix(3)) && $0.count <= 4 }
        }.map { $0 + 1 }

        if let date = found.first {
            guard found.allSatisfy({ calendar.isDate($0, inSameDayAs: date) }) else { return nil }
            if let weekday, calendar.component(.weekday, from: date) != weekday { return nil }
            return date
        }

        if let weekday {
            if text.contains("next week") {
                let monday = next(weekday: 2, from: anchor, calendar: calendar, allowSameDay: false)
                return endOfDay(next(weekday: weekday, from: monday, calendar: calendar, allowSameDay: true))
            }
            let target = next(weekday: weekday, from: anchor, calendar: calendar, allowSameDay: false)
            return endOfDay(text.contains("next") ? (calendar.date(byAdding: .day, value: 7, to: target) ?? target) : target)
        }

        if text.contains("end of week") || text.contains("end of the week") || text.contains("this week") || text.contains("week-end") || text.contains("weekend") {
            return endOfDay(next(weekday: 6, from: anchor, calendar: calendar, allowSameDay: true))
        }
        if text.contains("next week") { return addDays(7) }
        if text.contains("end of month") || text.contains("end of the month") {
            guard let range = calendar.range(of: .day, in: .month, for: anchor) else { return nil }
            var parts = calendar.dateComponents([.year, .month], from: anchor)
            parts.day = range.count
            return calendar.date(from: parts).map(endOfDay)
        }

        // Only when nothing unread is left that could be the real date.
        if text.contains(/\b(?:eod|asap|end of (?:the )?day)\b/), !namesMonth, !text.contains(/\d|\b(?:days|weeks?|months?|years?)\b/) {
            return endOfDay(anchor)
        }
        return nil
    }

    private static func next(weekday: Int, from date: Date, calendar: Calendar, allowSameDay: Bool) -> Date {
        let current = calendar.component(.weekday, from: date)
        var delta = (weekday - current + 7) % 7
        if delta == 0 && !allowSameDay { delta = 7 }
        return calendar.date(byAdding: .day, value: delta, to: date) ?? date
    }

    /// "5 days before October 10", "a week from Friday": neither the count nor
    /// the named date is the deadline.
    private static func isOffsetFromAnotherDate(_ text: String) -> Bool {
        text.contains(/\b(?:day|week|month|hour)s?\s+(?:ago|before|prior|earlier|overdue|late)\b/)
            || text.contains(/\b(?:day|week|month|hour)s?\s+(?:of|after|from|following)\s+(?:(?:the|next|this)\s+)?(?:\d|(?:mon|tues|wednes|thurs|fri|satur|sun)day\b|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(?:the\s+)?\d)/)
    }

    /// A number and the unit it counts. They must be next to each other: in
    /// "invoice 5, due Friday" the "day" is part of the weekday's name. A range
    /// ("2-3 days") counts from its lower end. The caps keep a number taken
    /// from someone's mail from overflowing, and "1700 hours" from counting.
    private static func countedUnit(in text: String) -> (count: Int, unit: Substring, range: Range<String.Index>)? {
        // "twenty-one" is not "one", and "1.5" is not "5".
        if text.contains(/\b(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)[\s-](?:one|two|three|four|five|six|seven)\b/) { return nil }
        let words: [Substring: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "ten": 10, "fourteen": 14]
        let pattern = /(?:^|[^\w.,])(\d+|one|two|three|four|five|six|seven|ten|fourteen)(?:\s*(?:-|–|to|or|and)\s*(?:\d+|one|two|three|four|five|six|seven|ten|fourteen))?\)?\+?(?:\s*\(\w+\))?[\s-]*(?:(?:business|working|calendar|full|more|short)\s+)*(day|week|hour)s?\b(?:\s+(?:from|of|after)\s+(?:today|now)\b)?/
        guard let match = text.firstMatch(of: pattern), let count = words[match.1] ?? Int(match.1),
              (1...(match.2 == "hour" ? 720 : 3_650)).contains(count) else { return nil }
        return (count, match.2, match.range)
    }

    private enum MonthAndDay {
        case none, ambiguous
        case date(month: Int, day: Int, year: Int?, range: Range<String.Index>)
    }

    /// Ambiguous when the text has a range ("Sep 12-14"), two dates, or a month
    /// between two numbers ("room 12 may 5").
    private static func monthAndDay(in text: String) -> MonthAndDay {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let monthFirst = /\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b\.?\s*(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s*(20\d\d)\b)?/
        let dayFirst = /\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may(?!\s+be\b)|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b(?:\.?,?\s*(20\d\d)\b)?/
        let matches = text.matches(of: dayFirst).map { (name: $0.2, day: $0.1, year: $0.3, range: $0.range) }
            + text.matches(of: monthFirst).map { (name: $0.1, day: $0.2, year: $0.3, range: $0.range) }
        guard let match = matches.first else { return .none }
        guard matches.count == 1, let index = months.firstIndex(of: String(match.name.prefix(3))), let day = Int(match.day),
              !text[..<match.range.lowerBound].contains(/\d(?:st|nd|rd|th)?\s*(?:-|–|to|or|and|through|thru|&|\/|,)\s*$/),
              !text[match.range.upperBound...].contains(/^\s*(?:-|–|to|or|and|through|thru|until|till|&|\/|,)\s*\d/) else { return .ambiguous }
        return .date(month: index + 1, day: day, year: match.year.flatMap { Int($0) }, range: match.range)
    }

    private static func ordinalDay(in text: String) -> Int? {
        guard let range = text.range(of: #"\b(\d{1,2})(st|nd|rd|th)\b"#, options: .regularExpression) else { return nil }
        let digits = text[range].prefix { $0.isNumber }
        guard let day = Int(digits), (1...31).contains(day) else { return nil }
        return day
    }
}

/// The prioritisation itself. Every point is named, so a row can say why it
/// sits where it does — for an ADHD reader, "why is this first?" answered
/// instantly is the difference between trust and a list that gets ignored.
public enum PriorityScorer {
    public struct Signals: Sendable {
        public var importance: Importance?
        public var actionType: ActionType
        public var dueAt: Date?
        public var receivedAt: Date
        public var isUnread: Bool
        public var isFlagged: Bool
        public var isQuick: Bool
        /// How many times the reader has written to this sender.
        public var timesContacted: Int
        public var now: Date
        /// Needed to spot mail whose value expires — a one-time code, a reset
        /// link. Empty is fine; it only ever removes urgency, never adds it.
        public var subject: String
        public var summary: String?

        public init(importance: Importance?, actionType: ActionType = .none, dueAt: Date? = nil, receivedAt: Date,
                    isUnread: Bool = true, isFlagged: Bool = false, isQuick: Bool = false, timesContacted: Int = 0, now: Date = .now,
                    subject: String = "", summary: String? = nil) {
            self.importance = importance
            self.actionType = actionType
            self.dueAt = dueAt
            self.receivedAt = receivedAt
            self.isUnread = isUnread
            self.isFlagged = isFlagged
            self.isQuick = isQuick
            self.timesContacted = timesContacted
            self.now = now
            self.subject = subject
            self.summary = summary
        }
    }

    public struct Result: Sendable, Equatable {
        public var score: Int
        public var reasons: [String]
        public var dueLabel: String?
        public var isOverdue: Bool
    }

    public static func score(_ s: Signals, calendar: Calendar = .current) -> Result {
        var score = 0
        var reasons: [String] = []
        var dueLabel: String?
        var overdue = false

        switch s.importance {
        case .needsYou: score += 50
        case .worthKnowing: score += 20
        default: break
        }

        if let due = s.dueAt {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: s.now), to: calendar.startOfDay(for: due)).day ?? 0
            switch days {
            case ..<0: score += 25; overdue = true; dueLabel = "Overdue"; reasons.append("past its deadline")
            case 0: score += 30; dueLabel = "Due today"; reasons.append("due today")
            case 1: score += 25; dueLabel = "Due tomorrow"; reasons.append("due tomorrow")
            case 2...3: score += 18; dueLabel = "Due in \(days) days"; reasons.append("due in \(days) days")
            case 4...7: score += 10; dueLabel = "Due \(weekdayName(due, calendar))"; reasons.append("due this week")
            default: score += 3; dueLabel = "Due \(shortDate(due, calendar))"
            }
        }

        switch s.actionType {
        case .pay: score += 15; reasons.append("money")
        case .decide: score += 12; reasons.append("a decision is waiting")
        case .reply: score += 10; reasons.append("someone is waiting on a reply")
        case .attend: score += 10; reasons.append("an appointment")
        case .review: score += 8; reasons.append("something to review")
        case .none: break
        }

        if s.isFlagged { score += 20; reasons.append("you flagged it") }

        if s.timesContacted >= 3 { score += 15; reasons.append("someone you talk to often") }
        else if s.timesContacted > 0 { score += 10; reasons.append("someone you have written to") }

        // Mail whose value expires goes the other way: a verification code from
        // three months ago is not urgent, it is rubbish. The adjustment itself
        // happens at the end, so nothing can append a reason after it.
        let expired = EphemeralMail.hasExpired(subject: s.subject, summary: s.summary,
                                               receivedAt: s.receivedAt, now: s.now, calendar: calendar)

        // Unanswered mail gets heavier with age, up to a point — nagging, not
        // screaming. Never for mail that has expired.
        if s.isUnread, s.importance == .needsYou, expired == nil {
            let age = calendar.dateComponents([.day], from: s.receivedAt, to: s.now).day ?? 0
            if age >= 7 { score += 8; reasons.append("unanswered for a week") }
            else if age >= 3 { score += 5; reasons.append("unanswered for \(age) days") }
        }

        if s.isQuick { score += 5; reasons.append("quick") }

        // Last word: a message whose value has expired is not urgent, whatever
        // else was counted above. Its reason replaces the rest, because "quick,
        // someone is waiting on a reply" is a lie about a dead code.
        if let expired {
            score -= 60
            reasons = [expired.expiredReason]
            dueLabel = nil
            overdue = false
        }

        return Result(score: score, reasons: reasons, dueLabel: dueLabel, isOverdue: overdue)
    }

    private static func weekdayName(_ date: Date, _ calendar: Calendar) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.dateFormat = "EEEE"; return f.string(from: date)
    }
    private static func shortDate(_ date: Date, _ calendar: Calendar) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.dateFormat = "MMM d"; return f.string(from: date)
    }
}
