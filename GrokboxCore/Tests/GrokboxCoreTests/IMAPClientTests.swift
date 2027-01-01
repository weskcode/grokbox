import Foundation
import Testing
@testable import GrokboxCore

/// End-to-end: the real client against a scripted server on loopback.
@Suite(.serialized)
struct IMAPClientTests {
    /// Parallel suites each open loopback listeners; the kernel occasionally
    /// hands out a port still settling, so connecting gets one quick retry.
    private func connectedClient(_ server: FakeIMAPServer) async throws -> IMAPClient {
        let client = try await connect(to: Int(server.port))
        try await client.login(username: "me@gmail.example", password: "app-password")
        return client
    }

    private func connect(to port: Int) async throws -> IMAPClient {
        var lastError: Error?
        for attempt in 0..<3 {
            let client = IMAPClient()
            do {
                try await client.connect(host: "127.0.0.1", port: port, security: .none)
                return client
            } catch {
                lastError = error
                try await Task.sleep(for: .milliseconds(150 * (attempt + 1)))
            }
        }
        throw lastError!
    }

    @Test func logsInAndReadsCapabilities() async throws {
        let server = try FakeIMAPServer(script: GmailFixture.script)
        try await server.start()
        defer { server.stop() }

        let client = try await connectedClient(server)
        let caps = await client.capabilities
        #expect(caps.supportsGmailExtensions)
        #expect(caps.supportsMove)
        #expect(caps.supportsUIDPlus)
        await client.logout()

        #expect(server.commands.first?.hasPrefix("LOGIN \"me@gmail.example\" \"app-password\"") == true)
    }

    @Test func discoversSpecialUseMailboxes() async throws {
        let server = try FakeIMAPServer(script: GmailFixture.script)
        try await server.start()
        defer { server.stop() }

        let client = try await connectedClient(server)
        let mailboxes = try await client.listMailboxes().filter(\.isSelectable)
        await client.logout()

        #expect(mailboxes.primaryArchive?.name == "[Gmail]/All Mail")
        #expect(mailboxes.sentMailbox?.name == "[Gmail]/Sent Mail")
        #expect(mailboxes.contains { $0.name == "[Gmail]" } == false, "\\Noselect nodes are filtered")
    }

    @Test func fetchesHeadersThroughLiterals() async throws {
        let server = try FakeIMAPServer(script: GmailFixture.script)
        try await server.start()
        defer { server.stop() }

        let client = try await connectedClient(server)
        let status = try await client.examine("[Gmail]/All Mail")
        #expect(status.exists == 3)
        #expect(status.uidValidity == 1)

        let headers = try await client.fetchHeaders(from: 1, to: 3)
        await client.logout()

        #expect(headers.count == 3)

        let promo = try #require(headers.first { $0.uid == 10 })
        #expect(promo.subject == "50% off everything", "Q-encoded subject decoded")
        #expect(promo.senderName == "Schön News", "B-encoded display name decoded")
        #expect(promo.senderAddress == "news@shop.example")
        #expect(promo.isUnread)
        #expect(promo.listUnsubscribe?.contains("https://shop.example/unsub") == true)
        #expect(promo.listUnsubscribePost?.contains("One-Click") == true)

        let alice = try #require(headers.first { $0.uid == 20 })
        #expect(alice.senderName == "Alice Adams")
        #expect(alice.senderAddress == "alice@friend.example")

        let bill = try #require(headers.first { $0.uid == 30 })
        #expect(bill.isUnread == false, "\\Seen flag respected")
        #expect(bill.senderAddress == "billing@utility.example")
    }

    @Test func fetchesBodyExcerpt() async throws {
        let server = try FakeIMAPServer(script: GmailFixture.script)
        try await server.start()
        defer { server.stop() }

        let client = try await connectedClient(server)
        _ = try await client.examine("[Gmail]/All Mail")
        let body = try await client.fetchBodyExcerpt(uid: 20)
        await client.logout()

        let entity = try #require(body)
        #expect(String(decoding: entity, as: UTF8.self).hasPrefix("Content-Type: text/plain"), "carries the header that says how to read it")
        let text = BodyExtractor.plainText(from: entity)
        #expect(text.contains("Please reply by Friday"))
    }

    @Test func indexingIsStructurallyReadOnly() async throws {
        let server = try FakeIMAPServer(script: GmailFixture.script)
        try await server.start()
        defer { server.stop() }

        let client = try await connectedClient(server)
        _ = try await client.listMailboxes()
        _ = try await client.examine("[Gmail]/Sent Mail")
        _ = try await client.fetchHeaders(from: 1, to: 1)
        _ = try await client.examine("[Gmail]/All Mail")
        _ = try await client.fetchHeaders(from: 1, to: 3)
        _ = try await client.fetchBodyExcerpt(uid: 20)
        await client.logout()

        let sent = server.commands.map { $0.uppercased() }
        #expect(sent.contains { $0.hasPrefix("SELECT") } == false, "indexing must use EXAMINE")
        #expect(sent.contains { $0.contains("STORE") } == false)
        #expect(sent.contains { $0.contains("EXPUNGE") } == false)
        #expect(sent.contains { $0.contains("BODY[") && !$0.contains("BODY.PEEK[") } == false, "must never use non-PEEK BODY")
    }

    @Test func archiveSendsGmailLabelRemoval() async throws {
        let server = try FakeIMAPServer(script: GmailFixture.script)
        try await server.start()
        defer { server.stop() }

        let client = try await connectedClient(server)
        _ = try await client.select("[Gmail]/All Mail")
        try await client.storeGmailLabels(uids: [10, 20, 30, 50], .remove, labels: ["\\Inbox"])
        try await client.storeGmailLabels(uids: [10], .add, labels: ["Grokbox/Swept"])
        try await client.store(uids: [10, 20], .add, flags: ["\\Seen"])
        await client.logout()

        let sent = server.commands
        #expect(sent.contains("UID STORE 10,20,30,50 -X-GM-LABELS.SILENT (\\Inbox)"))
        #expect(sent.contains("UID STORE 10 +X-GM-LABELS.SILENT (\"Grokbox/Swept\")"))
        #expect(sent.contains("UID STORE 10,20 +FLAGS.SILENT (\\Seen)"))
        #expect(sent.contains { $0.uppercased().contains("DELETED") } == false, "never sets \\Deleted")
    }

    @Test func unreadUIDsAsksAboutTheGivenMessagesWithoutChangingThem() async throws {
        let server = try FakeIMAPServer(script: [
            ("CAPABILITY", "* CAPABILITY IMAP4rev1\r\n{tag} OK\r\n"),
            ("LOGIN", "{tag} OK\r\n"),
            // 10 is read elsewhere mid-command, and 11 comes back without its flags.
            ("UID FETCH 10:12 ", "* 1 FETCH (UID 10 FLAGS ())\r\n* 2 FETCH (UID 11 MODSEQ (77))\r\n* 1 FETCH (UID 10 FLAGS (\\Seen))\r\n* 3 FETCH (UID 12 FLAGS ())\r\n{tag} OK\r\n"),
            // The last line is unsolicited news about a message nobody asked about.
            ("UID FETCH", "* 1 FETCH (UID 10 FLAGS (\\Seen))\r\n* 2 FETCH (UID 11 FLAGS ())\r\n* 3 FETCH (UID 12 FLAGS (\\Flagged))\r\n* 9 FETCH (UID 90 FLAGS ())\r\n{tag} OK\r\n"),
        ])
        try await server.start()
        defer { server.stop() }
        let client = try await connectedClient(server)
        let unread = try await client.unreadUIDs(among: [12, 10, 11, 13])
        #expect(unread == [12, 11], "13 is gone from the server, so it is not unread")
        #expect(server.commands.last == "UID FETCH 10:13 (UID FLAGS)")
        #expect(try await client.unreadUIDs(among: [10, 11, 12]) == [12])
        await client.abort()
    }

    @Test func unreadUIDsReadsFlagsInAnyCase() async throws {
        let server = try FakeIMAPServer(script: [
            ("CAPABILITY", "* CAPABILITY IMAP4rev1\r\n{tag} OK\r\n"),
            ("LOGIN", "{tag} OK\r\n"),
            ("UID FETCH", "* 2 FETCH (UID 2 flags ())\r\n* 3 FETCH (UID 3 FLAGS ())\r\n* 3 FETCH (UID 3 flags (\\Seen))\r\n{tag} OK\r\n"),
        ])
        try await server.start()
        defer { server.stop() }
        let client = try await connectedClient(server)
        #expect(try await client.unreadUIDs(among: [2, 3]) == [2])
        await client.abort()
    }

    @Test func aRefusedUnreadCheckIsAnErrorNotNothingUnread() async throws {
        let server = try FakeIMAPServer(script: [
            ("CAPABILITY", "* CAPABILITY IMAP4rev1\r\n{tag} OK\r\n"),
            ("LOGIN", "{tag} OK\r\n"),
            ("UID FETCH", "* 1 FETCH (UID 10 FLAGS ())\r\n{tag} NO test refusal\r\n"),
        ])
        try await server.start()
        defer { server.stop() }
        let client = try await connectedClient(server)
        let error = await #expect(throws: IMAPError.self) { try await client.unreadUIDs(among: [10, 11]) }
        #expect(error?.isRefusal == true)
        await client.abort()
    }

    @Test(arguments: [99_999, 65_536, 0, -1], [IMAPSecurity.tls, .starttls])
    func aPortOutsideTheValidRangeIsAnErrorNotACrash(port: Int, security: IMAPSecurity) async {
        let error = await #expect(throws: IMAPError.self) {
            try await IMAPClient().connect(host: "127.0.0.1", port: port, security: security)
        }
        #expect(error?.localizedDescription.contains("\(port)") == true)
    }

    @Test func uidSetsCompressRanges() {
        #expect(IMAPClient.uidSets([1, 2, 3, 5, 7, 8]) == ["1:3,5,7:8"])
        #expect(IMAPClient.uidSets([9]) == ["9"])
        #expect(IMAPClient.uidSets([3, 1, 2, 2]) == ["1:3"], "sorted and de-duplicated")
        let big = Array(1...1200).map(UInt32.init)
        #expect(IMAPClient.uidSets(big).count == 3, "chunked at 500")
    }

    @Test func rejectsBadLogin() async throws {
        let server = try FakeIMAPServer(script: [("LOGIN", "{tag} NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)\r\n")])
        try await server.start()
        defer { server.stop() }

        let client = try await connect(to: Int(server.port))
        await #expect(throws: IMAPError.self) {
            try await client.login(username: "x", password: "wrong")
        }
    }
}

// MARK: - Writes that fail partway

/// Writes go out 500 UIDs per command. When a later command fails, the earlier
/// ones did change the mailbox, and the caller has to be told which.
extension IMAPClientTests {
    private func partialScript(_ first: (String, String), _ second: (String, String)) -> FakeIMAPServer.Script {
        [first, second] + GmailFixture.script
    }

    @Test func aStoreThatFailsPartwayReportsWhatWentThrough() async throws {
        let server = try FakeIMAPServer(script: partialScript(
            ("UID STORE 1:500 ", "{tag} OK Success\r\n"),
            ("UID STORE 501 ", "{tag} NO test refusal\r\n")))
        try await server.start()
        defer { server.stop() }
        let client = try await connectedClient(server)

        do {
            try await client.store(uids: Array(1...501), .add, flags: ["\\Seen"])
            Issue.record("expected a partial failure")
        } catch let partial as PartialWriteError {
            #expect(partial.applied == Array(1...500))
            #expect(partial.reason.contains("test refusal"))
        }
        await client.logout()
    }

    @Test func aStoreThatFailsOnItsFirstCommandIsAnOrdinaryFailure() async throws {
        let server = try FakeIMAPServer(script: partialScript(
            ("UID STORE 1:500 ", "{tag} NO test refusal\r\n"),
            ("UID STORE 501 ", "{tag} OK Success\r\n")))
        try await server.start()
        defer { server.stop() }
        let client = try await connectedClient(server)

        await #expect(throws: IMAPError.self) {
            try await client.store(uids: Array(1...501), .add, flags: ["\\Seen"])
        }
        #expect(!server.commands.contains { $0.hasPrefix("UID STORE 501 ") }, "stops at the first refusal")
        await client.logout()
    }

    @Test func aMoveNamesOnlyTheMailTheServerMoved() async throws {
        let server = try FakeIMAPServer(script: partialScript(
            ("UID MOVE 1:500 ", "{tag} OK [COPYUID 7 1:499 1001:1499] Moved\r\n"),
            ("UID MOVE 501 ", "{tag} OK [COPYUID 7 501 1500] Moved\r\n")))
        try await server.start()
        defer { server.stop() }
        let client = try await connectedClient(server)

        let moved = try await client.move(uids: Array(1...501), to: "Grokbox/Promotions")
        #expect(moved.sourceUIDs == Array(1...499) + [501], "message 500 was already gone")
        #expect(moved.targetUIDs == Array(1001...1500))
        await client.logout()
    }

    @Test func aMoveThatFailsPartwayKeepsTheNewUIDsItWasGiven() async throws {
        let server = try FakeIMAPServer(script: partialScript(
            ("UID MOVE 1:500 ", "{tag} OK [COPYUID 7 1:500 1001:1500] Moved\r\n"),
            ("UID MOVE 501 ", "{tag} NO test refusal\r\n")))
        try await server.start()
        defer { server.stop() }
        let client = try await connectedClient(server)

        do {
            try await client.move(uids: Array(1...501), to: "Grokbox/Promotions")
            Issue.record("expected a partial failure")
        } catch let partial as PartialWriteError {
            #expect(partial.applied == Array(1...500))
            #expect(partial.moved?.targetUIDs == Array(1001...1500))
            #expect(partial.moved?.sourceUIDs == partial.applied)
            #expect(partial.moved?.targetUIDValidity == 7)
        }
        await client.logout()
    }
}
