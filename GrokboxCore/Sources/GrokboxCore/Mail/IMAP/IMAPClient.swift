import Foundation

/// A message as it comes off the wire, before it becomes a SwiftData object.
/// Sendable so it can cross from the IMAP actor to the main actor safely.
public struct FetchedHeader: Sendable {
    public var uid: UInt32
    public var subject: String
    public var senderName: String
    public var senderAddress: String
    public var recipients: [String]
    public var date: Date
    public var isUnread: Bool
    public var isFlagged: Bool
    /// Gmail's labels for the message, when the server supports them. Nil otherwise.
    public var gmailLabels: [String]?
    public var listUnsubscribe: String?
    public var listUnsubscribePost: String?
    public var listID: String?
    public var messageID: String?

    /// On Gmail, "in the inbox" means it carries `\Inbox`. Elsewhere we index
    /// INBOX itself, so everything is.
    public var isInInbox: Bool {
        guard let gmailLabels else { return true }
        return gmailLabels.contains { $0.caseInsensitiveCompare("\\Inbox") == .orderedSame }
    }
}

/// A flags-only refresh for an already-indexed message.
public struct FlagUpdate: Sendable {
    public var uid: UInt32
    public var isUnread: Bool
    public var isFlagged: Bool
    public var gmailLabels: [String]?

    public var isInInbox: Bool {
        guard let gmailLabels else { return true }
        return gmailLabels.contains { $0.caseInsensitiveCompare("\\Inbox") == .orderedSame }
    }
}

public struct IMAPMailbox: Sendable, Hashable {
    public var name: String
    public var attributes: [String]
    /// The hierarchy delimiter the server reported for this entry (`/`, `.`,
    /// or nil for a flat namespace).
    public var delimiter: String?

    public init(name: String, attributes: [String], delimiter: String? = "/") {
        self.name = name
        self.attributes = attributes
        self.delimiter = delimiter
    }

    /// The name as a person would read it: modified UTF-7 decoded.
    public var displayName: String { IMAPUTF7.decode(name) }

    private func has(_ attribute: String) -> Bool {
        attributes.contains { $0.caseInsensitiveCompare(attribute) == .orderedSame }
    }

    /// Gmail tags its virtual folders with RFC 6154 special-use attributes.
    public var isAllMail: Bool { has("\\All") }
    public var isSent: Bool { has("\\Sent") }
    public var isTrash: Bool { has("\\Trash") }
    public var isJunk: Bool { has("\\Junk") }
    public var isArchive: Bool { has("\\Archive") }
    public var isDrafts: Bool { has("\\Drafts") }
    public var isSelectable: Bool { !has("\\Noselect") }
}

/// What the server told us it can do, from CAPABILITY.
public struct IMAPCapabilities: Sendable {
    public var raw: Set<String>

    public var supportsMove: Bool { raw.contains("MOVE") }
    public var supportsUIDPlus: Bool { raw.contains("UIDPLUS") }
    /// Gmail's extensions: labels as first-class, thread IDs, and so on.
    public var supportsGmailExtensions: Bool { raw.contains("X-GM-EXT-1") }
    /// RFC 2177: the server tells an idle client about changes as they happen.
    public var supportsIdle: Bool { raw.contains("IDLE") }
}

/// What a MOVE produced on the other side.
public struct MoveResult: Sendable, Equatable {
    public var targetUIDValidity: UInt32?
    /// UIDs the moved messages now have in the target mailbox, in the order the
    /// server listed them. Nil when the server gave no COPYUID.
    public var targetUIDs: [UInt32]?
    /// The UID each of those had before. A message that had already left is not here.
    public var sourceUIDs: [UInt32]?
    public init(targetUIDValidity: UInt32? = nil, targetUIDs: [UInt32]? = nil, sourceUIDs: [UInt32]? = nil) {
        self.targetUIDValidity = targetUIDValidity; self.targetUIDs = targetUIDs; self.sourceUIDs = sourceUIDs
    }
}

/// A write that did not finish cleanly. Writes go out in chunks, one command
/// each. The chunks before the failure changed the mailbox, and the caller
/// needs to know which, or its log and undo will describe the wrong messages.
/// A refusal (NO/BAD) means the failing chunk did nothing. A lost connection
/// or a timeout leaves that chunk unknown: the server may have applied it
/// before the reply was lost.
public struct PartialWriteError: LocalizedError {
    /// The UIDs the server confirmed before the failure.
    public var applied: [UInt32]
    /// The UIDs in the command that was cut off, if it was cut off rather
    /// than refused. They may or may not have changed.
    public var unsure: [UInt32]
    public var reason: String
    /// For a MOVE: what the confirmed chunks produced in the target.
    public var moved: MoveResult?

    public init(applied: [UInt32], unsure: [UInt32] = [], reason: String, moved: MoveResult? = nil) {
        self.applied = applied; self.unsure = unsure; self.reason = reason; self.moved = moved
    }

    public var errorDescription: String? { reason }
}

extension IMAPError {
    /// The server answered and said no, so the command changed nothing. Every
    /// other failure happened on the way, and the server may have acted.
    public var isRefusal: Bool {
        switch self {
        case .commandFailed, .mailboxChanged: true
        default: false
        }
    }
}

/// What EXAMINE/SELECT reported about a mailbox.
public struct MailboxStatus: Sendable {
    public var exists: Int
    /// Changes only when the server renumbers the mailbox. If it differs from
    /// what we indexed against, every stored UID is meaningless.
    public var uidValidity: UInt32?
}

/// Command-level IMAP client.
///
/// Two tiers of operation, separated on purpose:
///
/// - **Read-only**: `examine`, `fetchHeaders`, `fetchFlags`, `fetchBodyExcerpt`.
///   Indexing and reading use only these. `EXAMINE` asks the server itself to
///   refuse writes.
/// - **Mutating**: `select`, `store`, `move`. Reached only through
///   `PlanExecutor`, only after a user has approved a plan, and every call is
///   preceded by a `CleanupAction` record so it can be undone.
///
/// There is no `EXPUNGE` and no way to set `\Deleted`. Grokbox does not delete.
public actor IMAPClient {
    private let connection: IMAPConnection
    private var tagCounter = 0
    private var isLoggedIn = false
    public private(set) var capabilities = IMAPCapabilities(raw: [])
    /// Messages in the open mailbox, as the server last reported. IDLE uses
    /// it to tell new mail from mail leaving.
    private var selectedExists = 0
    /// Whether the current IDLE has been ended with DONE. Sent once only:
    /// the timer and a change can both want to end it.
    private var idleDone = true

    struct Result: Sendable {
        var untagged: [IMAPLine]
        var completion: String
    }

    private static let headerFields = "FROM TO CC SUBJECT DATE MESSAGE-ID LIST-UNSUBSCRIBE LIST-UNSUBSCRIBE-POST LIST-ID"

    public init() { connection = IMAPConnection() }

    /// For tests that need a short deadline.
    public init(connectTimeout: Duration, readTimeout: Duration) {
        connection = IMAPConnection(connectTimeout: connectTimeout, readTimeout: readTimeout)
    }

    // MARK: - Session

    public func connect(host: String, port: Int, security: IMAPSecurity) async throws {
        try await connection.connect(host: host, port: port, security: security)
        // Every IMAP server opens with an untagged greeting; consume it.
        let greeting = try await connection.readResponseLine()
        guard greeting.text.hasPrefix("* OK") || greeting.text.hasPrefix("* PREAUTH") else {
            throw IMAPError.unexpectedResponse(greeting.text)
        }
        if security.usesStartTLS {
            do {
                try await upgradeToTLS(greeting: greeting.text)
            } catch {
                await connection.disconnect()
                throw error
            }
        }
    }

    /// RFC 3501 §6.2.1 and RFC 8314 §3: STARTTLS first, before any
    /// credentials. There is no fallback to cleartext on any path. A PREAUTH
    /// greeting means the server considers the session already
    /// authenticated and will not accept STARTTLS, so it is refused too.
    private func upgradeToTLS(greeting: String) async throws {
        guard greeting.hasPrefix("* OK") else { throw IMAPError.startTLSUnavailable }
        let offered = try await preLoginCapabilities()
        guard offered.contains("STARTTLS") else { throw IMAPError.startTLSUnavailable }
        let result = try await execute("STARTTLS")
        guard result.isOK else { throw IMAPError.commandFailed(command: "STARTTLS", response: result.completionDetail) }
        try await connection.startTLS()
        // Capabilities learned in cleartext are discarded (RFC 3501 §6.2.1);
        // this also proves the handshake completed before LOGIN is sent.
        let secured = try await execute("CAPABILITY")
        guard secured.isOK else { throw IMAPError.commandFailed(command: "CAPABILITY", response: secured.completionDetail) }
        capabilities = IMAPCapabilities(raw: [])
    }

    public func login(username: String, password: String) async throws {
        let result = try await execute("LOGIN \(Self.quoted(username)) \(Self.quoted(password))")
        guard result.isOK else {
            // Never echo the command back — it contains the password.
            throw IMAPError.commandFailed(command: "LOGIN", response: result.completionDetail)
        }
        isLoggedIn = true
        try await loadCapabilities()
    }

    public func logout() async {
        if isLoggedIn { _ = try? await execute("LOGOUT") }
        isLoggedIn = false
        await connection.disconnect()
    }

    /// Drops the connection without a LOGOUT. For Stop: a LOGOUT sent while a
    /// command is still waiting for its reply shares the socket with it, and
    /// its reader can consume that reply, so the command would appear to fail
    /// after the server had carried it out.
    public func abort() async {
        isLoggedIn = false
        await connection.disconnect()
    }

    /// CAPABILITY before LOGIN — permitted by RFC 3501, and the cheapest way to
    /// prove transport and parser against a real server with no credentials.
    public func preLoginCapabilities() async throws -> Set<String> {
        let result = try await execute("CAPABILITY")
        guard result.isOK else { throw IMAPError.commandFailed(command: "CAPABILITY", response: result.completionDetail) }
        for line in result.untagged {
            if let caps = IMAPResponseParser.parseCapability(line.text) { return caps }
        }
        // Some servers put it in the tagged OK: `a1 OK [CAPABILITY ...]`.
        if let range = result.completion.range(of: "[CAPABILITY ") {
            let tail = result.completion[range.upperBound...]
            return Set(tail.prefix { $0 != "]" }.split(separator: " ").map { $0.uppercased() })
        }
        return []
    }

    private func loadCapabilities() async throws {
        let result = try await execute("CAPABILITY")
        guard result.isOK else { return }
        for line in result.untagged {
            if let caps = IMAPResponseParser.parseCapability(line.text) {
                capabilities = IMAPCapabilities(raw: caps)
            }
        }
    }

    private var headerItems: String {
        let labels = capabilities.supportsGmailExtensions ? " X-GM-LABELS" : ""
        return "(UID FLAGS\(labels) INTERNALDATE BODY.PEEK[HEADER.FIELDS (\(Self.headerFields))])"
    }

    // MARK: - Read-only operations

    public func listMailboxes() async throws -> [IMAPMailbox] {
        let result = try await execute("LIST \"\" \"*\"")
        guard result.isOK else {
            throw IMAPError.commandFailed(command: "LIST", response: result.completionDetail)
        }
        return result.untagged.compactMap { IMAPResponseParser.parseListLine($0.text) }
    }

    /// Opens a mailbox read-only.
    @discardableResult
    public func examine(_ mailbox: String) async throws -> MailboxStatus {
        try await open(mailbox, command: "EXAMINE")
    }

    /// Fetches headers for a sequence-number range (1-based, inclusive).
    ///
    /// Uses `BODY.PEEK` rather than `BODY` so that reading a message here does
    /// not mark it as read in the user's actual mailbox.
    public func fetchHeaders(from start: Int, to end: Int) async throws -> [FetchedHeader] {
        guard start <= end else { return [] }
        let result = try await execute("FETCH \(start):\(end) \(headerItems)")
        guard result.isOK else {
            throw IMAPError.commandFailed(command: "FETCH", response: result.completionDetail)
        }
        return result.untagged.compactMap { IMAPResponseParser.parseFetchLine($0) }
    }

    /// Fetches headers for every message with a UID at or above `start`.
    /// The incremental-sync path: one round trip for "what is new".
    public func fetchHeaders(uidsFrom start: UInt32) async throws -> [FetchedHeader] {
        let result = try await execute("UID FETCH \(start):* \(headerItems)")
        guard result.isOK else {
            throw IMAPError.commandFailed(command: "UID FETCH", response: result.completionDetail)
        }
        // `n:*` where n exceeds the highest UID returns the highest message, so
        // filter rather than trust the range.
        return result.untagged.compactMap { IMAPResponseParser.parseFetchLine($0) }.filter { $0.uid >= start }
    }

    /// Flags (and Gmail labels) only, for refreshing read/unread state cheaply.
    public func fetchFlags(from start: Int, to end: Int) async throws -> [FlagUpdate] {
        guard start <= end else { return [] }
        let labels = capabilities.supportsGmailExtensions ? " X-GM-LABELS" : ""
        let result = try await execute("FETCH \(start):\(end) (UID FLAGS\(labels))")
        guard result.isOK else {
            throw IMAPError.commandFailed(command: "FETCH flags", response: result.completionDetail)
        }
        return result.untagged.compactMap { IMAPResponseParser.parseFlagsLine($0.text) }
    }

    /// Which of these messages the server has as unread right now. Read-only,
    /// and a message the server no longer has is not in the answer.
    public func unreadUIDs(among uids: [UInt32]) async throws -> [UInt32] {
        var unread = Set<UInt32>()
        for chunk in Self.uidChunks(uids) {
            let result = try await execute("UID FETCH \(Self.uidSet(chunk)) (UID FLAGS)")
            guard result.isOK else {
                throw IMAPError.commandFailed(command: "UID FETCH flags", response: result.completionDetail)
            }
            // A line without FLAGS says nothing about \Seen, and a later line
            // about the same message is the newer news.
            for line in result.untagged {
                guard IMAPResponseParser.scanDelimited(after: "FLAGS (", until: ")", in: line.text) != nil,
                      let update = IMAPResponseParser.parseFlagsLine(line.text) else { continue }
                if update.isUnread { unread.insert(update.uid) } else { unread.remove(update.uid) }
            }
        }
        return uids.filter(unread.contains)
    }

    /// Fetches a message's MIME entity without marking it read: its own
    /// `Content-Type` and `Content-Transfer-Encoding` lines, a blank line,
    /// then the first `maxBytes` of its body. The header lines are what say
    /// where a multipart's boundary is and which charset a single part uses;
    /// `BODY[TEXT]` alone carries neither.
    ///
    /// The result is handed to the local model or shown in the reader and
    /// discarded. It is never written to disk.
    public func fetchBodyExcerpt(uid: UInt32, maxBytes: Int = 8_000) async throws -> Data? {
        let result = try await execute("UID FETCH \(uid) (BODY.PEEK[HEADER.FIELDS (\(Self.mimeFields))] BODY.PEEK[TEXT]<0.\(maxBytes)>)")
        guard result.isOK else {
            throw IMAPError.commandFailed(command: "UID FETCH body", response: result.completionDetail)
        }
        guard let line = result.untagged.first(where: { $0.text.localizedCaseInsensitiveContains(" FETCH ") }) else { return nil }
        let sections = IMAPResponseParser.literalSections(line)
        guard let text = sections.first(where: { $0.name.hasPrefix("BODY[TEXT]") })?.data else { return nil }
        var header = sections.first(where: { $0.name.hasPrefix("BODY[HEADER.FIELDS") })?.data ?? Data()
        // The section ends with the blank line that closes a header block, but
        // an empty or sloppy one may not; the entity needs it either way.
        while !header.isEmpty, !header.suffix(2).elementsEqual([0x0D, 0x0A]) { header.removeLast() }
        if !header.suffix(4).elementsEqual([0x0D, 0x0A, 0x0D, 0x0A]) { header.append(contentsOf: [0x0D, 0x0A]) }
        return header + text
    }

    private static let mimeFields = "CONTENT-TYPE CONTENT-TRANSFER-ENCODING"

    /// RFC 2177 IDLE on the open mailbox, for at most `maxWait`. Returns true
    /// as soon as new mail arrives, false if the time ran out first. Mail
    /// leaving the mailbox (`EXPUNGE`, which is what Grokbox's own archiving
    /// looks like from here) is not new mail. Read-only: it only listens.
    ///
    /// Callers re-enter it in a loop; RFC 2177 asks clients to end an IDLE
    /// within 29 minutes, which `maxWait` should respect.
    public func idle(maxWait: Duration) async throws -> Bool {
        tagCounter += 1
        let tag = String(format: "g%04d", tagCounter)
        try await connection.write("\(tag) IDLE\r\n")
        let first = try await connection.readResponseLine()
        guard first.text.hasPrefix("+") else {
            throw IMAPError.commandFailed(command: "IDLE", response: first.text)
        }
        idleDone = false
        let timer = Task { [weak self] in
            try? await Task.sleep(for: maxWait)
            guard !Task.isCancelled else { return }
            try? await self?.endIdle()
        }
        defer { timer.cancel() }

        var newMail = false
        while true {
            // Past maxWait the timer has sent DONE, so the reply is due; the
            // extra minute is only for a slow server.
            let line = try await connection.readResponseLine(timeout: maxWait + .seconds(60))
            if line.text.hasPrefix("\(tag) ") {
                guard line.text.split(separator: " ").dropFirst().first?.uppercased() == "OK" else {
                    throw IMAPError.commandFailed(command: "IDLE", response: line.text)
                }
                return newMail
            }
            if line.text.hasPrefix("* BYE") { throw IMAPError.connectionClosed }
            if let count = IMAPResponseParser.parseExists(line.text) {
                if count > selectedExists { newMail = true }
                selectedExists = count
            } else if IMAPResponseParser.isExpunge(line.text) {
                selectedExists = max(0, selectedExists - 1)
            }
            if newMail { try await endIdle() }
        }
    }

    private func endIdle() async throws {
        guard !idleDone else { return }
        idleDone = true
        try await connection.write("DONE\r\n")
    }

    // MARK: - Mutating operations

    /// Opens a mailbox read-write. The only caller is `PlanExecutor`.
    @discardableResult
    public func select(_ mailbox: String) async throws -> MailboxStatus {
        try await open(mailbox, command: "SELECT")
    }

    public enum FlagChange: Sendable {
        case add, remove
        var sign: String { self == .add ? "+" : "-" }
    }

    /// `UID STORE uids ±FLAGS (\Seen)` and friends. Silent variant so the
    /// server does not echo every changed message back.
    public func store(uids: [UInt32], _ change: FlagChange, flags: [String]) async throws {
        try await storeAttribute(uids: uids, "\(change.sign)FLAGS.SILENT", values: flags)
    }

    /// Gmail-only: `UID STORE uids ±X-GM-LABELS (label)`. System labels such as
    /// `\Inbox` arrive as-is; user labels are quoted.
    public func storeGmailLabels(uids: [UInt32], _ change: FlagChange, labels: [String]) async throws {
        let rendered = labels.map { $0.hasPrefix("\\") ? $0 : Self.quoted($0) }
        try await storeAttribute(uids: uids, "\(change.sign)X-GM-LABELS.SILENT", values: rendered)
    }

    /// RFC 6851 `UID MOVE`. Used only on non-Gmail servers that advertise it.
    /// `UID MOVE`. Returns the messages' UIDs in the target mailbox when the
    /// server reports them (`[COPYUID validity src dst]`, RFC 4315), which is
    /// what makes a move undoable. They are in ascending order of the UIDs the
    /// messages had before. Nil when the server did not say.
    @discardableResult
    public func move(uids: [UInt32], to mailbox: String) async throws -> MoveResult {
        var newUIDs: [UInt32] = []
        var oldUIDs: [UInt32] = []
        var validity: UInt32?
        var complete = true
        var applied: [UInt32] = []
        for chunk in Self.uidChunks(uids) {
            do {
                let result = try await execute("UID MOVE \(Self.uidSet(chunk)) \(Self.quoted(mailbox))")
                guard result.isOK else {
                    throw IMAPError.commandFailed(command: "UID MOVE", response: result.completionDetail)
                }
                // COPYUID may arrive on the tagged OK or as an untagged OK.
                let candidates = [result.completion] + result.untagged.map(\.text)
                if let parsed = candidates.lazy.compactMap(IMAPResponseParser.parseCopyUID).first {
                    validity = parsed.validity
                    newUIDs.append(contentsOf: parsed.destination)
                    oldUIDs.append(contentsOf: parsed.source)
                } else {
                    complete = false
                }
                applied.append(contentsOf: chunk)
            } catch {
                let refused = (error as? IMAPError)?.isRefusal == true
                if refused, applied.isEmpty { throw error }
                throw PartialWriteError(applied: applied, unsure: refused ? [] : chunk, reason: error.localizedDescription,
                                        moved: MoveResult(targetUIDValidity: validity, targetUIDs: complete ? newUIDs : nil, sourceUIDs: complete ? oldUIDs : nil))
            }
        }
        return MoveResult(targetUIDValidity: validity, targetUIDs: complete ? newUIDs : nil, sourceUIDs: complete ? oldUIDs : nil)
    }

    public func createMailbox(_ name: String) async throws {
        let result = try await execute("CREATE \(Self.quoted(name))")
        // "Already exists" is fine; anything else is not.
        guard result.isOK || result.completionDetail.localizedCaseInsensitiveContains("exist") else {
            throw IMAPError.commandFailed(command: "CREATE", response: result.completionDetail)
        }
    }

    private func storeAttribute(uids: [UInt32], _ attribute: String, values: [String]) async throws {
        guard !uids.isEmpty, !values.isEmpty else { return }
        let list = "(\(values.joined(separator: " ")))"
        var applied: [UInt32] = []
        for chunk in Self.uidChunks(uids) {
            do {
                let result = try await execute("UID STORE \(Self.uidSet(chunk)) \(attribute) \(list)")
                guard result.isOK else {
                    throw IMAPError.commandFailed(command: "UID STORE", response: result.completionDetail)
                }
                applied.append(contentsOf: chunk)
            } catch {
                let refused = (error as? IMAPError)?.isRefusal == true
                if refused, applied.isEmpty { throw error }
                throw PartialWriteError(applied: applied, unsure: refused ? [] : chunk, reason: error.localizedDescription)
            }
        }
    }

    // MARK: - Plumbing

    private func open(_ mailbox: String, command: String) async throws -> MailboxStatus {
        let result = try await execute("\(command) \(Self.quoted(mailbox))")
        guard result.isOK else {
            throw IMAPError.commandFailed(command: "\(command) \(mailbox)", response: result.completionDetail)
        }
        var status = MailboxStatus(exists: 0, uidValidity: nil)
        for line in result.untagged {
            if let count = IMAPResponseParser.parseExists(line.text) { status.exists = count }
            if let validity = IMAPResponseParser.parseUIDValidity(line.text) { status.uidValidity = validity }
        }
        selectedExists = status.exists
        return status
    }

    private func execute(_ command: String) async throws -> Result {
        tagCounter += 1
        let tag = String(format: "g%04d", tagCounter)
        try await connection.write("\(tag) \(command)\r\n")

        var untagged: [IMAPLine] = []
        while true {
            let line = try await connection.readResponseLine()
            if line.text.hasPrefix("\(tag) ") {
                return Result(untagged: untagged, completion: line.text)
            }
            // A `+` line is a continuation request; we never send literals, so
            // seeing one means we and the server have lost sync.
            if line.text.hasPrefix("+") {
                throw IMAPError.unexpectedResponse(line.text)
            }
            untagged.append(line)
        }
    }

    /// IMAP quoted-string: wrap in quotes, backslash-escape quotes and backslashes.
    static func quoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Renders UIDs as compact IMAP sequence sets (`1:5,9,12:14`), chunked so
    /// no single command line grows unreasonably.
    static func uidSets(_ uids: [UInt32], chunk: Int = 500) -> [String] {
        uidChunks(uids, chunk: chunk).map(uidSet)
    }

    /// The UIDs, deduplicated and sorted, in chunks of at most `chunk`. Each
    /// chunk is one command, so it is also the unit a partial failure reports.
    static func uidChunks(_ uids: [UInt32], chunk: Int = 500) -> [[UInt32]] {
        let sorted = Array(Set(uids)).sorted()
        return stride(from: 0, to: sorted.count, by: chunk).map { Array(sorted[$0..<min($0 + chunk, sorted.count)]) }
    }

    /// One sorted, non-empty chunk as a compact sequence set.
    static func uidSet(_ slice: [UInt32]) -> String {
        var parts: [String] = []
        var rangeStart = slice[0]
        var previous = slice[0]
        for uid in slice.dropFirst() {
            if uid == previous + 1 {
                previous = uid
                continue
            }
            parts.append(rangeStart == previous ? "\(rangeStart)" : "\(rangeStart):\(previous)")
            rangeStart = uid
            previous = uid
        }
        parts.append(rangeStart == previous ? "\(rangeStart)" : "\(rangeStart):\(previous)")
        return parts.joined(separator: ",")
    }
}

extension IMAPClient.Result {
    var isOK: Bool {
        completion.split(separator: " ").dropFirst().first?.uppercased() == "OK"
    }

    /// The human-readable tail of a tagged completion, minus the tag and status.
    var completionDetail: String {
        completion.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? completion
    }
}
