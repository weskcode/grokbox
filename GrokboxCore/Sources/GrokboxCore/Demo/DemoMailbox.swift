import Foundation

/// The demo mailbox itself: generated messages plus the operations Grokbox
/// performs on a mailbox. No sockets. `DemoMailProvider` calls this directly
/// inside the app; `DemoMailServer` puts an IMAP front on it for the tests.
public final class DemoMailbox: @unchecked Sendable {
    public static let password = "demo"
    public static let uidValidity: UInt32 = 1_725_000_000
    public static let allMail = "[Gmail]/All Mail"

    /// The mailbox's UIDVALIDITY. An instance value so a test can simulate the
    /// one thing that makes stored UIDs meaningless: a server renumbering.
    public var uidValidity: UInt32 = DemoMailbox.uidValidity

    /// Which kind of server the demo imitates. The Gmail flavour has labels
    /// and a virtual INBOX; the generic flavour is a plain RFC 3501 server with
    /// real folders, a configurable delimiter, and optionally the `INBOX.`
    /// namespace prefix some servers use.
    public enum Flavor: Sendable, Equatable {
        case gmail
        case generic(delimiter: String, inboxPrefix: Bool)
        public var isGmail: Bool { self == .gmail }
    }

    public let persona: DemoPersona
    public let flavor: Flavor
    public var username: String { persona.username }

    private let lock = NSLock()
    private var store: [String: [DemoMailServer.Message]]

    /// One write the provider is about to make, as seen by `beforeWrite`.
    struct Write: Sendable {
        var operation: String
        var uids: [UInt32]
        var values: [String]
    }

    /// Test hook, nil in the app: runs before every write the provider makes
    /// and can fail it, or do something in between such as pressing Stop.
    var beforeWrite: (@Sendable (Write) async throws -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return writeHook }
        set { lock.lock(); writeHook = newValue; lock.unlock() }
    }
    private var writeHook: (@Sendable (Write) async throws -> Void)?

    /// Test hook, nil in the app: runs before the provider answers which
    /// messages are unread.
    var beforeUnreadCheck: (@Sendable ([UInt32]) async throws -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return unreadHook }
        set { lock.lock(); unreadHook = newValue; lock.unlock() }
    }
    private var unreadHook: (@Sendable ([UInt32]) async throws -> Void)?

    /// Test hook, nil in the app: runs before the provider opens a mailbox.
    var beforeOpen: (@Sendable (String) async throws -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return openHook }
        set { lock.lock(); openHook = newValue; lock.unlock() }
    }
    private var openHook: (@Sendable (String) async throws -> Void)?

    /// Test hook, true in the app: a server without UIDPLUS moves mail but
    /// never says which UIDs it was given.
    var reportsNewUIDs: Bool {
        get { lock.lock(); defer { lock.unlock() }; return newUIDsReported }
        set { lock.lock(); newUIDsReported = newValue; lock.unlock() }
    }
    private var newUIDsReported = true

    public init(persona: DemoPersona, flavor: Flavor = .gmail) {
        self.persona = persona
        self.flavor = flavor
        var generated = DemoCorpus.generate(persona: persona)
        if !flavor.isGmail {
            // A plain server has no labels: what Gmail keeps in All Mail with
            // `\Inbox` simply lives in INBOX, and the rest is not there at all.
            let inbox = (generated[Self.allMail] ?? []).filter { $0.labels.contains("\\Inbox") }
                .map { var m = $0; m.labels = []; return m }
            let sent = generated["[Gmail]/Sent Mail"] ?? []
            generated = ["INBOX": inbox]
            generated[flavor.folderName("Sent")] = sent.map { var m = $0; m.labels = []; return m }
            for name in ["Archive", "Junk", "Trash", IMAPUTF7.encode("Entwürfe")] {
                generated[flavor.folderName(name)] = []
            }
        }
        store = generated
    }

    public var capabilities: IMAPCapabilities {
        flavor.isGmail
            ? IMAPCapabilities(raw: ["IMAP4REV1", "UNSELECT", "IDLE", "NAMESPACE", "X-GM-EXT-1", "UIDPLUS", "MOVE"])
            : IMAPCapabilities(raw: ["IMAP4REV1", "UNSELECT", "IDLE", "NAMESPACE", "UIDPLUS", "MOVE", "SPECIAL-USE"])
    }

    // MARK: - Reads

    public func listMailboxes() -> [IMAPMailbox] {
        switch flavor {
        case .gmail:
            return [
                IMAPMailbox(name: "INBOX", attributes: ["\\HasNoChildren"]),
                IMAPMailbox(name: "[Gmail]", attributes: ["\\HasChildren", "\\Noselect"]),
                IMAPMailbox(name: Self.allMail, attributes: ["\\All", "\\HasNoChildren"]),
                IMAPMailbox(name: "[Gmail]/Sent Mail", attributes: ["\\HasNoChildren", "\\Sent"]),
                IMAPMailbox(name: "[Gmail]/Trash", attributes: ["\\HasNoChildren", "\\Trash"]),
            ]
        case .generic(let delimiter, _):
            lock.lock(); defer { lock.unlock() }
            return store.keys.sorted().map { name in
                var attrs = ["\\HasNoChildren"]
                let leaf = name.split(separator: Character(delimiter)).last.map(String.init) ?? name
                switch leaf {
                case "Sent": attrs.append("\\Sent")
                case "Archive": attrs.append("\\Archive")
                case "Junk": attrs.append("\\Junk")
                case "Trash": attrs.append("\\Trash")
                default: break
                }
                return IMAPMailbox(name: name, attributes: attrs, delimiter: delimiter)
            }
        }
    }

    public func exists(_ mailbox: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return store[mailbox] != nil || mailbox == "INBOX"
    }

    public func status(_ mailbox: String) -> MailboxStatus {
        MailboxStatus(exists: messages(in: mailbox).count, uidValidity: uidValidity)
    }

    /// Current messages in a mailbox, ascending UID. INBOX is virtual: the All
    /// Mail messages still carrying `\Inbox`, the way Gmail presents it.
    public func messages(in mailbox: String) -> [DemoMailServer.Message] {
        lock.lock(); defer { lock.unlock() }
        return unlockedMessages(in: mailbox)
    }

    private func unlockedMessages(in mailbox: String) -> [DemoMailServer.Message] {
        if flavor.isGmail, mailbox == "INBOX" { return (store[Self.allMail] ?? []).filter { $0.labels.contains("\\Inbox") } }
        return store[mailbox] ?? []
    }

    public func nextUID(in mailbox: String) -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        return (store[mailbox]?.last?.uid ?? 0) + 1
    }

    public func headers(in mailbox: String, from start: Int, to end: Int) -> [FetchedHeader] {
        let all = messages(in: mailbox)
        guard start >= 1, start <= all.count else { return [] }
        return all[(start - 1)..<min(end, all.count)].map { Self.header($0, gmail: flavor.isGmail) }
    }

    public func headers(in mailbox: String, uidsFrom start: UInt32) -> [FetchedHeader] {
        messages(in: mailbox).filter { $0.uid >= start }.map { Self.header($0, gmail: flavor.isGmail) }
    }

    public func flags(in mailbox: String, from start: Int, to end: Int) -> [FlagUpdate] {
        let all = messages(in: mailbox)
        guard start >= 1, start <= all.count else { return [] }
        return all[(start - 1)..<min(end, all.count)].map {
            FlagUpdate(uid: $0.uid, isUnread: !$0.flags.contains("\\Seen"), isFlagged: $0.flags.contains("\\Flagged"),
                       gmailLabels: flavor.isGmail ? $0.labels.sorted() : nil)
        }
    }

    public func body(in mailbox: String, uid: UInt32) -> Data? {
        guard let message = messages(in: mailbox).first(where: { $0.uid == uid }) else { return nil }
        return Data((Self.renderMIMEHeader(message) + Self.renderBody(message)).utf8)
    }

    // MARK: - Writes

    public func store(in mailbox: String, uids: Set<UInt32>, add: Bool, labels: [String]? = nil, flags: [String]? = nil) {
        lock.lock(); defer { lock.unlock() }
        for key in store.keys where key == mailbox || (flavor.isGmail && (mailbox == "INBOX" || key == Self.allMail)) {
            store[key] = store[key]?.map { message in
                guard uids.contains(message.uid) else { return message }
                var updated = message
                for label in labels ?? [] { if add { updated.labels.insert(label) } else { updated.labels.remove(label) } }
                for flag in flags ?? [] { if add { updated.flags.insert(flag) } else { updated.flags.remove(flag) } }
                return updated
            }
        }
    }

    /// Relocates messages and, like a real server, gives them fresh UIDs in
    /// the target. Returns those UIDs in source-UID order — the COPYUID contract.
    @discardableResult
    public func move(from mailbox: String, uids: Set<UInt32>, to target: String) -> [UInt32] {
        lock.lock(); defer { lock.unlock() }
        let moving = (store[mailbox] ?? []).filter { uids.contains($0.uid) }
        store[mailbox] = (store[mailbox] ?? []).filter { !uids.contains($0.uid) }
        var next = (store[target]?.last?.uid ?? 0) + 1
        var assigned: [UInt32] = []
        for var message in moving {
            message.uid = next; assigned.append(next); next += 1
            store[target, default: []].append(message)
        }
        return assigned
    }

    /// Deletes a mailbox from the demo server — used to simulate a provider
    /// that does not expose one (a server with no Trash, for instance).
    public func removeMailbox(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        store[name] = nil
    }

    public func create(_ mailbox: String) {
        lock.lock(); defer { lock.unlock() }
        if store[mailbox] == nil { store[mailbox] = [] }
    }

    // MARK: - Rendering shared with the IMAP front

    /// `gmail: false` reports no labels at all — a plain server has none, and
    /// "no labels" is what tells the indexer that INBOX membership is literal.
    static func header(_ message: DemoMailServer.Message, gmail: Bool = true) -> FetchedHeader {
        FetchedHeader(
            uid: message.uid,
            subject: message.subject,
            senderName: message.fromName,
            senderAddress: message.fromAddress.lowercased(),
            recipients: AddressParser.all(in: message.to),
            date: message.date,
            isUnread: !message.flags.contains("\\Seen"),
            isFlagged: message.flags.contains("\\Flagged"),
            gmailLabels: gmail ? message.labels.sorted() : nil,
            listUnsubscribe: message.listUnsubscribe,
            listUnsubscribePost: message.oneClick ? "List-Unsubscribe=One-Click" : nil,
            listID: nil,
            messageID: "<demo-\(message.uid)@grokbox.local>"
        )
    }

    /// The part of the header that says how to read the body.
    static func renderMIMEHeader(_ message: DemoMailServer.Message) -> String {
        message.isHTML
            ? "Content-Type: multipart/alternative; boundary=\"demo-boundary\"\r\n\r\n"
            : "Content-Type: text/plain; charset=utf-8\r\n\r\n"
    }

    static func renderBody(_ message: DemoMailServer.Message) -> String {
        message.isHTML
            ? "--demo-boundary\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(message.body)\r\n--demo-boundary\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<html><body><p>\(message.body)</p></body></html>\r\n--demo-boundary--\r\n"
            : message.body
    }
}

/// `MailProvider` backed by a `DemoMailbox` in the same process. What the app
/// uses for demo accounts — no socket, no entitlement, nothing listening.
public struct DemoMailProvider: MailProvider {
    private let mailbox: DemoMailbox
    private let selected: Selected

    private final class Selected: @unchecked Sendable {
        private let lock = NSLock()
        private var name: String?
        var current: String? {
            get { lock.lock(); defer { lock.unlock() }; return name }
            set { lock.lock(); name = newValue; lock.unlock() }
        }
    }

    public init(mailbox: DemoMailbox) {
        self.mailbox = mailbox
        self.selected = Selected()
    }

    public var capabilities: IMAPCapabilities { get async { mailbox.capabilities } }

    public func discoverMailboxes() async throws -> [IMAPMailbox] { mailbox.listMailboxes().filter(\.isSelectable) }

    public func openReadOnly(_ name: String) async throws -> MailboxStatus {
        try await mailbox.beforeOpen?(name)
        return try open(name)
    }
    public func openReadWrite(_ name: String) async throws -> MailboxStatus {
        try await mailbox.beforeOpen?(name)
        return try open(name)
    }

    private func open(_ name: String) throws -> MailboxStatus {
        guard mailbox.exists(name) else { throw IMAPError.commandFailed(command: "SELECT \(name)", response: "[NONEXISTENT] Unknown mailbox") }
        selected.current = name
        return mailbox.status(name)
    }

    private func requireSelected() throws -> String {
        guard let name = selected.current else { throw IMAPError.commandFailed(command: "FETCH", response: "No mailbox selected") }
        return name
    }

    public func headers(from start: Int, to end: Int) async throws -> [FetchedHeader] {
        mailbox.headers(in: try requireSelected(), from: start, to: end)
    }

    public func headers(uidsFrom start: UInt32) async throws -> [FetchedHeader] {
        mailbox.headers(in: try requireSelected(), uidsFrom: start)
    }

    public func flags(from start: Int, to end: Int) async throws -> [FlagUpdate] {
        mailbox.flags(in: try requireSelected(), from: start, to: end)
    }

    public func unreadUIDs(among uids: [UInt32]) async throws -> [UInt32] {
        try await mailbox.beforeUnreadCheck?(uids)
        let unread = Set(mailbox.messages(in: try requireSelected()).filter { !$0.flags.contains("\\Seen") }.map(\.uid))
        return uids.filter(unread.contains)
    }

    public func bodyExcerpt(uid: UInt32) async throws -> Data? {
        mailbox.body(in: try requireSelected(), uid: uid)
    }

    /// Demo mail never arrives on its own, so there is nothing to wait for.
    public func waitForNewMail(maxWait: Duration) async throws -> Bool {
        throw IMAPError.commandFailed(command: "IDLE", response: "The demo mailboxes do not receive new mail.")
    }

    public func setFlags(uids: [UInt32], _ change: IMAPClient.FlagChange, flags: [String]) async throws {
        try await mailbox.beforeWrite?(.init(operation: "\(change.sign)FLAGS", uids: uids, values: flags))
        mailbox.store(in: try requireSelected(), uids: Set(uids), add: change == .add, flags: flags)
    }

    public func setGmailLabels(uids: [UInt32], _ change: IMAPClient.FlagChange, labels: [String]) async throws {
        try await mailbox.beforeWrite?(.init(operation: "\(change.sign)X-GM-LABELS", uids: uids, values: labels))
        mailbox.store(in: try requireSelected(), uids: Set(uids), add: change == .add, labels: labels)
    }

    @discardableResult
    public func move(uids: [UInt32], to target: String) async throws -> MoveResult {
        try await mailbox.beforeWrite?(.init(operation: "MOVE", uids: uids, values: [target]))
        let source = try requireSelected()
        let present = mailbox.messages(in: source).map(\.uid).filter(Set(uids).contains)
        let assigned = mailbox.move(from: source, uids: Set(uids), to: target)
        guard mailbox.reportsNewUIDs else { return MoveResult(targetUIDValidity: nil, targetUIDs: nil) }
        return MoveResult(targetUIDValidity: mailbox.uidValidity, targetUIDs: assigned, sourceUIDs: present)
    }

    public func ensureMailbox(_ name: String) async throws { mailbox.create(name) }

    public func finish() async { selected.current = nil }

    public func abort() async { selected.current = nil }
}

/// Where the app keeps its live demo mailboxes, keyed by account.
@MainActor
public final class DemoRegistry {
    public static let shared = DemoRegistry()
    private var mailboxes: [UUID: DemoMailbox] = [:]

    private init() {}

    public func mailbox(for accountID: UUID) -> DemoMailbox? { mailboxes[accountID] }

    public func register(_ mailbox: DemoMailbox, for accountID: UUID) { mailboxes[accountID] = mailbox }

    public func remove(_ accountID: UUID) { mailboxes[accountID] = nil }
}

/// Picks the backend for an account: the in-process demo mailbox when one is
/// registered, IMAP otherwise.
public enum MailProviderFactory {
    @MainActor
    public static func connect(to account: MailAccount) async throws -> any MailProvider {
        if account.kind.isDemo, let mailbox = DemoRegistry.shared.mailbox(for: account.id) {
            return DemoMailProvider(mailbox: mailbox)
        }
        return try await IMAPMailProvider.connect(to: account)
    }
}


extension DemoMailbox.Flavor {
    /// A folder name the way this flavour of server spells it.
    func folderName(_ leaf: String) -> String {
        switch self {
        case .gmail: return leaf
        case .generic(let delimiter, let prefixed): return (prefixed ? "INBOX" + delimiter : "") + leaf
        }
    }
}
