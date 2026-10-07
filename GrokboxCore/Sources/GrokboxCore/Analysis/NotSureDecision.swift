import Foundation
import SwiftData

/// What the reader can say about a message the model could not judge.
public enum NotSureChoice: Sendable, Equatable {
    /// "Needs me": the message moves to Now.
    case needsMe
    /// "Not for me": the message becomes worth knowing. It is never hidden.
    case notForMe
}

/// Applies the reader's answer to a Not sure message, and takes it back.
///
/// Shared by both apps so a phone and a Mac cannot disagree. The edit is
/// stored on the `MessageHeader` the way "Later" is: set the fields, save the
/// context. The reader pass never re-reads a message it already read
/// (`readAt`), so the answer sticks.
@MainActor
public enum NotSureDecision {
    /// Everything the choice changed, enough to put it back.
    public struct Receipt {
        struct Entry {
            let message: MessageHeader
            let importanceRaw: String?
            let importanceReason: String?
        }

        public let choice: NotSureChoice
        let entries: [Entry]

        public var count: Int { entries.count }

        /// Restores the earlier importance and reason. Throws if the save fails,
        /// after putting the in-memory values back as they were.
        public func undo(in context: ModelContext) throws {
            let current = entries.map { ($0.message.importanceRaw, $0.message.importanceReason) }
            for entry in entries {
                entry.message.importance = entry.importanceRaw.flatMap(Importance.init(rawValue:))
                entry.message.importanceReason = entry.importanceReason
            }
            do { try context.save() } catch {
                for (entry, was) in zip(entries, current) {
                    entry.message.importance = was.0.flatMap(Importance.init(rawValue:))
                    entry.message.importanceReason = was.1
                }
                throw error
            }
        }
    }

    public static let needsMeReason = "You said this needs you"
    public static let notForMeReason = "You said this is not for you"

    /// Applies `choice` to every message in `messages` that is still Not sure
    /// (a thread can hold messages with other answers; those are left alone).
    /// Returns nil when none was Not sure, so a double tap changes nothing.
    @discardableResult
    public static func apply(_ choice: NotSureChoice, to messages: [MessageHeader], in context: ModelContext) throws -> Receipt? {
        let targets = messages.filter { $0.importance == .unsure }
        guard !targets.isEmpty else { return nil }
        let entries = targets.map { Receipt.Entry(message: $0, importanceRaw: $0.importanceRaw, importanceReason: $0.importanceReason) }
        let receipt = Receipt(choice: choice, entries: entries)

        for message in targets {
            switch choice {
            case .needsMe:
                message.importance = .needsYou
                message.importanceReason = needsMeReason
            case .notForMe:
                message.importance = .worthKnowing
                message.importanceReason = notForMeReason
            }
        }
        do { try context.save() } catch {
            for entry in entries {
                entry.message.importance = entry.importanceRaw.flatMap(Importance.init(rawValue:))
                entry.message.importanceReason = entry.importanceReason
            }
            throw error
        }
        return receipt
    }
}

extension NotSureDecision {
    /// The line the Brief shows after an answer, next to Undo. `movedToNow` is whether the message
    /// landed in one of the three Now slots rather than Then; it only matters for `.needsMe`.
    public static func confirmation(_ choice: NotSureChoice, who: String, movedToNow: Bool) -> String {
        switch choice {
        case .needsMe: "\(who) moved to \(movedToNow ? "Now" : "Then")."
        case .notForMe: "\(who) moved to Worth knowing."
        }
    }

    public static let saveFailure = "Couldn't save that. Nothing was changed."
    public static let undoFailure = "Couldn't undo that. Nothing was changed."

    /// Not sure messages still in this account's inbox: what Sweep holds back and says so.
    public static func inboxCount(accountID: UUID, in context: ModelContext) -> Int {
        let raw = Importance.unsure.rawValue
        return (try? context.fetchCount(FetchDescriptor<MessageHeader>(predicate: #Predicate {
            $0.accountID == accountID && $0.importanceRaw == raw && $0.isInInbox == true && $0.isSweptLocally == false
        }))) ?? 0
    }
}

/// The honest reason line of a Not sure row.
public enum NotSureReason {
    /// Always first. Lower case because the Brief shows it after "Why here:".
    public static let headline = "might need a reply; Grokbox isn't sure"

    /// Reasons the model or the stub left that say nothing to a reader.
    private static let placeholders: Set<String> = ["", "rules", "stub", "bulk sender"]

    /// The headline, then the reason the message already carries: the
    /// scorer's reasons (without its own "might need you", which the headline
    /// already says) and the model's reason, without repeats.
    public static func parts(for item: BriefItem) -> [String] {
        var parts = [headline]
        var seen = Set([headline.lowercased(), "might need you"])
        let modelReason = (item.message.importanceReason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = (placeholders.contains(modelReason.lowercased()) ? [] : [modelReason]) + item.result.reasons
        for reason in candidates where seen.insert(reason.lowercased()).inserted {
            parts.append(reason)
        }
        return parts
    }

    public static func line(for item: BriefItem) -> String { parts(for: item).joined(separator: " · ") }
}

extension Array where Element == BriefItem {
    /// Not sure rows. They are not part of Now's three slots or of Then.
    public var notSure: [BriefItem] { filter { $0.message.importance == .unsure } }
}
