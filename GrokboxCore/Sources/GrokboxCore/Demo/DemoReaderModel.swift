import Foundation

/// A reader that needs no model at all: plain rules over the subject and
/// body. Exists so the demo, screenshots and UI tests behave identically on
/// every machine — including simulators where the on-device model cannot
/// run. It is never chosen for a real account unless asked for by launch flag.
public actor DemoReaderModel: TextModel {
    public nonisolated let name = "Demo reader (rules, no model)"
    /// A reader that says it is not there, so screenshots and UI tests can show the
    /// "the model didn't answer" states without breaking a real model.
    private let isOffline: Bool

    public init(isOffline: Bool = false) { self.isOffline = isOffline }

    public func availability() async -> ModelAvailability {
        isOffline ? .unavailable(reason: "The demo reader is switched off.") : .available
    }

    /// Phrases that soften a request: someone asks, but nothing is due.
    private static let softAsks = ["no rush", "when you get a chance", "whenever you", "does that work", "no action needed"]
    /// Phrases that may or may not ask something of the reader.
    private static let unclearAsks = ["form is attached", "may need your", "action required", "action needed", "reply confirm", "sign the attached"]

    public func read(_ r: ReadRequest) async throws -> ReadResult {
        let text = (r.subject + " " + r.bodyExcerpt).lowercased()
        let asks = ["?", "can you", "could you", "please", "let me know", "need your", "by friday", "by eod", "deadline", "due", "invoice", "reschedule"]
            .contains { text.contains($0) }
        let soft = Self.softAsks.contains { text.contains($0) }
        let unclear = Self.unclearAsks.contains { text.contains($0) }
        let due: String? = text.contains("today") ? "today" : text.contains("tomorrow") ? "tomorrow"
            : text.contains("friday") ? "Friday" : text.contains("eod") ? "today" : nil
        let firstSentence = r.bodyExcerpt.split(whereSeparator: { ".!?\n".contains($0) }).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? r.subject
        let summary = "\(r.senderName.isEmpty ? r.senderAddress : r.senderName) — \(firstSentence.prefix(120))"

        // A fixed likelihood per case, so the same thresholds give the same bands on every machine.
        let (importance, likelihood, reason): (Importance, Double, String)
        if unclear {
            (importance, likelihood, reason) = (.unsure, 0.4, "attachment but no due date")
        } else if r.senderIsKnownContact, asks, !soft {
            (importance, likelihood, reason) = (.needsYou, 0.8, "someone you talk to is asking for something")
        } else if r.senderIsKnownContact, asks {
            (importance, likelihood, reason) = (.unsure, 0.4, "no clear question")
        } else {
            (importance, likelihood, reason) = (r.senderIsKnownContact ? .worthKnowing : .noise, 0.1, "rules")
        }
        let needs = importance == .needsYou
        return ReadResult(summary: summary,
                          importance: importance,
                          reason: reason,
                          actionType: needs ? (text.contains("review") ? .review : .reply) : .none,
                          dueHint: needs ? due : nil,
                          isQuick: needs && r.bodyExcerpt.count < 300,
                          actionLikelihood: likelihood)
    }

    public func categorize(_ r: CategorizeRequest) async throws -> CategorizeResult {
        if r.hasUnsubscribeLink { return CategorizeResult(category: r.unreadRatio > 0.8 ? .promotion : .newsletter, reason: "rules") }
        if r.address.hasPrefix("no-reply") || r.address.hasPrefix("noreply") || r.address.hasPrefix("notifications") {
            return CategorizeResult(category: .notification, reason: "rules")
        }
        return CategorizeResult(category: .person, reason: "rules")
    }

    /// Files a sender into the user's category whose words appear in the sender's name, address or
    /// subjects, or abstains. Deterministic, so demo mode and UI tests show every state.
    public func classify(_ r: CategorizeRequest, taxonomy: CategoryTaxonomy) async throws -> ClassifyResult {
        let seen = Set(Self.words(in: ([r.displayName, r.address] + r.sampleSubjects).joined(separator: " ")).keys)
        var best: (key: String, hits: [String])?
        for category in taxonomy.categories {
            let hits = Self.vocabulary(for: category).filter { seen.contains($0.key) }.map(\.value).sorted()
            if hits.count > (best?.hits.count ?? 0) { best = (category.key, hits) }
        }
        guard let best else {
            return ClassifyResult(categoryKey: TaxonomyDecision.reviewKey, confidence: 0.2, reason: "no clear match")
        }
        return ClassifyResult(categoryKey: best.key, confidence: min(0.95, 0.6 + 0.12 * Double(best.hits.count)),
                              reason: "mentions \(best.hits.prefix(2).joined(separator: ", "))")
    }

    /// Words that stand for a category in the demo: its own text, and a few synonyms for the
    /// categories a person is most likely to define. Keyed by stem, valued by the word to show.
    private static func vocabulary(for category: UserCategory) -> [String: String] {
        var vocabulary = words(in: ([category.label, category.description] + category.examples).joined(separator: " "))
        let synonyms: [String: [String]] = [
            "finance": ["invoice", "payment", "statement", "transaction", "billing", "autopay", "receipt", "bank"],
            "travel": ["flight", "fares", "hotel", "airways", "getaway", "booking", "itinerary"],
            "work": ["project", "standup", "release", "ticket", "acme", "review", "board"],
            "school": ["school", "teacher", "elementary", "permission", "picture", "field"],
            "health": ["appointment", "clinic", "results", "prescription", "patient"],
        ]
        for word in synonyms[category.key] ?? [] { vocabulary[String(word.prefix(5))] = word }
        return vocabulary
    }

    private static let stopWords: Set<String> = ["from", "that", "this", "with", "your", "notices", "updates", "notes", "mail", "team", "kids"]

    /// Words of four or more letters, keyed by their first five letters so "invoices" meets "invoice".
    private static func words(in text: String) -> [String: String] {
        var out: [String: String] = [:]
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        where word.count >= 4 && !stopWords.contains(word) {
            out[String(word.prefix(5))] = word
        }
        return out
    }
}
