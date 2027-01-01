import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

/// Counts writes as the demo provider sees them.
private actor WriteCounter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
}

/// What the sweep does when it is stopped, refused, or cut short. Every one of
/// these used to be reported as a clean success, or to leave sweep rules behind
/// for senders that were never dealt with.
@MainActor
@Suite(.serialized)
struct SweepSafetyTests {
    private func setUp(persona: DemoPersona = .neglected, flavor: DemoMailbox.Flavor = .gmail) async throws
        -> (ModelContainer, MailAccount, DemoMailbox, CleanupPlan) {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let mailbox = DemoMailbox(persona: persona, flavor: flavor)
        let account = MailAccount(displayName: "Demo", username: mailbox.username, host: "127.0.0.1", port: 0, kind: .demo, security: .none)
        context.insert(account); try context.save()
        DemoRegistry.shared.register(mailbox, for: account.id)

        let engine = SyncEngine(modelContext: context)
        await engine.indexNow(account: account, mode: .full(limit: 10_000))
        guard case .finished = engine.phase else { throw IndexFailed(phase: engine.phase.label) }

        // Fixed flags so the test does not depend on the runner's saved policy:
        // file into folders, no mark-read, no unsubscribe.
        let suggested = CleanupPlan.suggested(from: SenderProfileBuilder.assessments(for: account, in: context))
        let items = suggested.enabledItems.prefix(4).map {
            CleanupPlan.Item(cluster: $0.cluster, archive: true, markRead: false, disposition: .fileIntoFolders)
        }
        return (container, account, mailbox, CleanupPlan(items: items))
    }

    private struct IndexFailed: Error { var phase: String }

    @Test func stopPartwayWritesNothingMoreAndLeavesNoRules() async throws {
        let (container, account, mailbox, plan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        try #require(plan.items.count >= 3)

        let executor = PlanExecutor(modelContext: context)
        let writes = WriteCounter()
        mailbox.beforeWrite = { _ in
            if await writes.next() == 1 { await MainActor.run { executor.cancel() } }
        }
        await executor.apply(plan, to: account, recordRules: true, guarded: false)

        guard case .finished(let message) = executor.phase else {
            Issue.record("expected a stopped finish, got \(executor.phase.label)"); return
        }
        #expect(message.hasPrefix("Stopped"))
        #expect(executor.lastOutcome.stopped)
        #expect(await writes.count == 1, "nothing is written after Stop")
        // No sender got as far as having its mail filed, so none has a rule
        // for the next tidy-up to act on.
        #expect(RuleStore.all(in: context).isEmpty)
        let touchedSenders = Set(try context.fetch(FetchDescriptor<CleanupAction>()).map(\.senderAddress))
        #expect(touchedSenders == [plan.items[0].cluster.address])
    }

    @Test func aRefusedLabelKeepsThatSendersMailInTheInboxAndSkipsItsUnsubscribe() async throws {
        let (container, account, mailbox, basePlan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        try #require(basePlan.items.count >= 2)

        var plan = basePlan
        plan.items[0].unsubscribe = true
        let victim = plan.items[0].cluster.address
        let victimUIDs = Set(plan.items[0].cluster.pendingUIDs)
        mailbox.beforeWrite = { write in
            if write.operation == "+X-GM-LABELS", Set(write.uids).isSubset(of: victimUIDs) {
                throw IMAPError.commandFailed(command: "UID STORE", response: "NO test refusal")
            }
        }

        let executor = PlanExecutor(modelContext: context)
        await executor.apply(plan, to: account, recordRules: true, guarded: false)

        guard case .failed(let why) = executor.phase else {
            Issue.record("a failed sender must not read as success: \(executor.phase.label)"); return
        }
        #expect(why.contains("1 sender failed"))
        #expect(executor.lastOutcome.failedSenders == 1)
        #expect(executor.lastOutcome.senders == plan.items.count - 1)

        // The victim's mail never left the inbox, locally or on the server.
        let inbox = Set(mailbox.messages(in: "INBOX").map(\.uid))
        #expect(victimUIDs.isSubset(of: inbox))
        let accountID = account.id
        let swept = try context.fetch(FetchDescriptor<MessageHeader>(predicate: #Predicate { $0.accountID == accountID && $0.isSweptLocally }))
        #expect(swept.allSatisfy { !victimUIDs.contains($0.uid) })

        let actions = try context.fetch(FetchDescriptor<CleanupAction>())
        let victimActions = actions.filter { $0.senderAddress == victim }
        #expect(victimActions.map(\.kind) == [.label], "no archive and no unsubscribe after a failed label")
        #expect(victimActions.first?.errorMessage?.contains("test refusal") == true)
        #expect(victimActions.first?.isUndoable == false)

        // Everyone else went through, is undoable, and has a rule.
        let rules = RuleStore.all(in: context)
        #expect(rules[victim] == nil)
        for item in plan.items.dropFirst() {
            #expect(rules[item.cluster.address] == .sweep)
            let archives = actions.filter { $0.senderAddress == item.cluster.address && $0.kind == .archive }
            #expect(archives.count == 1)
            #expect(archives.allSatisfy { $0.errorMessage == nil && $0.isUndoable })
        }
    }

    /// Undo has to give back what was there before, so mail that was already
    /// read must not be part of the record. The second half of the first
    /// sender's mail is read on "another device" after the index ran: only the
    /// server knows about it.
    @Test(arguments: [true, false])
    func undoingMarkReadLeavesMailThatWasAlreadyReadAlone(archive: Bool) async throws {
        let (container, account, mailbox, basePlan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        var plan = basePlan
        for index in plan.items.indices {
            plan.items[index].markRead = true
            plan.items[index].archive = archive
        }
        let box = plan.items[0].cluster.mailbox
        let first = plan.items[0].cluster.pendingUIDs
        try #require(first.count >= 2)
        mailbox.store(in: box, uids: Set(first), add: false, flags: ["\\Seen"])
        mailbox.store(in: box, uids: Set(first.suffix(first.count / 2)), add: true, flags: ["\\Seen"])
        // Another sender with nothing unread at all: no action, no write.
        let allRead = plan.items[1].cluster
        mailbox.store(in: box, uids: Set(allRead.pendingUIDs), add: true, flags: ["\\Seen"])
        let seen = { Set(mailbox.messages(in: box).filter { $0.flags.contains("\\Seen") }.map(\.uid)) }
        let before = seen()

        let executor = PlanExecutor(modelContext: container.mainContext)
        await executor.apply(plan, to: account, recordRules: false, guarded: false)
        guard case .finished = executor.phase else { Issue.record("sweep failed: \(executor.phase.label)"); return }
        #expect(Set(plan.items.flatMap(\.cluster.pendingUIDs)).isSubset(of: seen()), "the sweep marked all of it read")

        let marks = try container.mainContext.fetch(FetchDescriptor<CleanupAction>()).filter { $0.kind == .markRead }
        #expect(!marks.contains { $0.senderAddress == allRead.address })
        let recorded = marks.flatMap(\.uids)
        #expect(before.isDisjoint(with: recorded))
        if !archive { #expect(executor.lastOutcome.messages == recorded.count) }
        for action in marks { await executor.undo(action, on: account) }
        #expect(seen() == before)
    }

    enum MoveTo: CaseIterable { case folder, archive, trash, gmailTrash }

    /// Sweeps one sender with mark-read and a move, on a mailbox where half of
    /// that mail was read before. `unread` names the swept mail that is unread in
    /// a mailbox by sender, subject and date, because a move changes the UIDs.
    private func sweepWithMove(_ to: MoveTo, reportsNewUIDs: Bool = true) async throws
        -> (container: ModelContainer, account: MailAccount, mailbox: DemoMailbox, from: String, unread: (String) -> Set<String>, before: Set<String>,
            executor: PlanExecutor, mark: CleanupAction, move: CleanupAction) {
        let (container, account, mailbox, basePlan) = try await setUp(flavor: to == .gmailTrash ? .gmail : .generic(delimiter: "/", inboxPrefix: false))
        var item = try #require(basePlan.items.first { $0.cluster.pendingUIDs.count >= 4 })
        item.markRead = true
        item.disposition = switch to {
        case .folder: .fileIntoFolders
        case .archive: .archiveOnly
        case .trash, .gmailTrash: .trash
        }
        let from = item.cluster.mailbox
        let uids = item.cluster.pendingUIDs.sorted()
        mailbox.store(in: from, uids: Set(uids), add: true, flags: ["\\Seen"])
        mailbox.store(in: from, uids: Set(uids.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)), add: false, flags: ["\\Seen"])
        // The plan lists UIDs in no particular order.
        item.cluster.uids = uids.reversed()
        mailbox.reportsNewUIDs = reportsNewUIDs

        let name = { (message: DemoMailServer.Message) in "\(message.fromAddress) \(message.subject) \(message.date)" }
        let swept = Set(mailbox.messages(in: from).filter { uids.contains($0.uid) }.map(name))
        try #require(swept.count == uids.count, "each swept message can be told apart")
        let unread = { (place: String) in
            Set(mailbox.messages(in: place).filter { !$0.flags.contains("\\Seen") }.map(name)).intersection(swept)
        }
        let before = unread(from)
        let executor = PlanExecutor(modelContext: container.mainContext)
        await executor.apply(CleanupPlan(items: [item]), to: account, recordRules: false, guarded: false)
        guard case .finished = executor.phase else { throw IndexFailed(phase: executor.phase.label) }
        let actions = try container.mainContext.fetch(FetchDescriptor<CleanupAction>())
        let mark = try #require(actions.first { $0.kind == .markRead })
        let move = try #require(actions.first { $0.targetMailbox != nil })
        try #require(before.count >= 2 && mark.uids.count < move.uids.count)
        let target = try #require(move.targetMailbox)
        #expect(unread(from).isEmpty && unread(target).isEmpty)
        return (container, account, mailbox, from, unread, before, executor, mark, move)
    }

    /// The move gives the mail new UIDs in another mailbox, so undoing "Mark
    /// read" by the old ones changed nothing and still reported success.
    @Test(arguments: MoveTo.allCases)
    func undoingMarkReadFindsMailThatWasMoved(to: MoveTo) async throws {
        let s = try await sweepWithMove(to)
        defer { DemoRegistry.shared.remove(s.account.id) }
        await s.executor.undo(s.mark, on: s.account)
        #expect(s.mark.isUndone, "\(s.executor.phase.label)")
        let target = try #require(s.move.targetMailbox)
        #expect(s.unread(target) == s.before)
        await s.executor.undo(s.move, on: s.account)
        #expect(s.move.isUndone, "\(s.executor.phase.label)")
        #expect(s.unread(s.from) == s.before)
    }

    /// Moved back, the mail has new UIDs a second time.
    @Test(arguments: MoveTo.allCases)
    func undoingMarkReadFindsMailThatWasMovedBack(to: MoveTo) async throws {
        let s = try await sweepWithMove(to)
        defer { DemoRegistry.shared.remove(s.account.id) }
        // New mail takes the highest UID, so the old UIDs cannot come back.
        s.mailbox.store(in: s.from, uids: Set(s.mailbox.messages(in: s.from).map(\.uid)), add: true, flags: ["\\Seen"])
        await s.executor.undo(s.move, on: s.account)
        #expect(s.move.isUndone, "\(s.executor.phase.label)")
        await s.executor.undo(s.mark, on: s.account)
        #expect(s.mark.isUndone, "\(s.executor.phase.label)")
        #expect(s.unread(s.from) == s.before)
        #expect(s.mailbox.messages(in: s.from).filter { !$0.flags.contains("\\Seen") }.count == s.before.count, "nobody else's mail was touched")
    }

    @Test func undoingMarkReadSaysSoWhenTheMoveHidTheMail() async throws {
        let s = try await sweepWithMove(.archive, reportsNewUIDs: false)
        defer { DemoRegistry.shared.remove(s.account.id) }
        await s.executor.undo(s.mark, on: s.account)
        guard case .failed(let why) = s.executor.phase else { Issue.record("reported \(s.executor.phase.label)"); return }
        #expect(why.contains("no record of where they went"))
        #expect(!s.mark.isUndone)
    }

    @Test func undoingMarkReadIsWithdrawnWhenTheWayBackHidTheMail() async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mailbox.reportsNewUIDs = false
        await s.executor.undo(s.move, on: s.account)
        #expect(s.move.isUndone)
        #expect(!s.mark.isUndoable)
        #expect(s.mark.errorMessage?.contains("didn't say where") == true)
    }

    /// The way back can only fail to say where the mail is. A record that was
    /// already withdrawn keeps the reason that came first.
    @Test func aWithdrawnMarkReadKeepsItsFirstReason() async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mark.isUndoable = false
        s.mark.errorMessage = "first reason"
        s.mailbox.reportsNewUIDs = false
        await s.executor.undo(s.move, on: s.account)
        #expect(s.move.isUndone)
        #expect(s.mark.errorMessage == "first reason")
    }

    /// A server accepts a change to a UID it no longer has.
    @Test(arguments: MoveTo.allCases)
    func undoingMarkReadSaysSoWhenTheMailHasLeftSince(to: MoveTo) async throws {
        let s = try await sweepWithMove(to)
        defer { DemoRegistry.shared.remove(s.account.id) }
        let target = try #require(s.move.targetMailbox)
        let marked = s.mark.uids.compactMap { s.move.movedUIDs[$0] }
        s.mailbox.move(from: target, uids: Set(marked.dropLast()), to: "Elsewhere")
        await s.executor.undo(s.mark, on: s.account)
        #expect(s.mark.isUndone)
        let gone = marked.count - 1
        #expect(s.executor.phase.label.contains("\(gone) \(gone == 1 ? "message is" : "messages are") no longer where Grokbox left them"))

        s.mark.undoneAt = nil
        s.mailbox.move(from: target, uids: Set(marked), to: "Elsewhere")
        await s.executor.undo(s.mark, on: s.account)
        guard case .failed(let why) = s.executor.phase else { Issue.record("reported \(s.executor.phase.label)"); return }
        #expect(why.contains("no longer where Grokbox left them"))
        #expect(!s.mark.isUndone)
    }

    /// An older version undid the move and left the old UIDs on the record.
    @Test func undoingMarkReadSaysSoWhenItsUIDsAreOutOfDate() async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mailbox.store(in: s.from, uids: Set(s.mailbox.messages(in: s.from).map(\.uid)), add: true, flags: ["\\Seen"])
        let old = s.mark.uids
        await s.executor.undo(s.move, on: s.account)
        s.mark.uids = old
        await s.executor.undo(s.mark, on: s.account)
        guard case .failed = s.executor.phase else { Issue.record("reported \(s.executor.phase.label)"); return }
        #expect(!s.mark.isUndone)
    }

    /// Renumbered, the target holds other mail under the UIDs on the record.
    @Test func undoingMarkReadChangesNothingInARenumberedTarget() async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mailbox.uidValidity += 1
        await s.executor.undo(s.mark, on: s.account)
        guard case .failed = s.executor.phase else { Issue.record("reported \(s.executor.phase.label)"); return }
        #expect(!s.mark.isUndone)
        #expect(s.unread(try #require(s.move.targetMailbox)).isEmpty)
    }

    /// The mailbox the mail came from was renumbered while the mail was away.
    @Test(arguments: [false, true])
    func markReadFollowsMailBackIntoARenumberedMailbox(someStayed: Bool) async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mark.uidValidity = 7
        s.move.uidValidity = 7
        if someStayed { s.mark.uids.append(999_999) }
        await s.executor.undo(s.move, on: s.account)
        #expect(s.move.isUndone, "\(s.executor.phase.label)")
        #expect(s.mark.isUndoable == !someStayed)
        guard !someStayed else {
            #expect(s.mark.errorMessage?.contains("renumbered") == true)
            return
        }
        await s.executor.undo(s.mark, on: s.account)
        #expect(s.mark.isUndone, "\(s.executor.phase.label)")
        #expect(s.unread(s.from) == s.before)
    }

    /// The server names the messages it moved back, so one that has left does not
    /// hide where the others are.
    @Test(arguments: [false, true])
    func markReadFollowsTheMailThatDidComeBack(markedOneLeft: Bool) async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mailbox.store(in: s.from, uids: Set(s.mailbox.messages(in: s.from).map(\.uid)), add: true, flags: ["\\Seen"])
        let target = try #require(s.move.targetMailbox)
        let marked = Set(s.mark.uids.compactMap { s.move.movedUIDs[$0] })
        let gone = try #require(s.move.targetUIDs.first { marked.contains($0) == markedOneLeft })
        s.mailbox.move(from: target, uids: [gone], to: "Elsewhere")
        await s.executor.undo(s.move, on: s.account)
        #expect(s.move.isUndone)
        #expect(s.executor.phase.label.contains("1 message is no longer where Grokbox left them"))
        await s.executor.undo(s.mark, on: s.account)
        #expect(s.mark.isUndone, "\(s.executor.phase.label)")
        #expect(s.executor.phase.label.contains("1 message is no longer") == markedOneLeft)
        #expect(s.unread(s.from).isSubset(of: s.before))
        #expect(s.unread(s.from).count == s.before.count - (markedOneLeft ? 1 : 0))
    }

    /// Renumbered, an old UID can be somebody else's mail, so it cannot stay on the record.
    @Test func markReadIsWithdrawnWhenOneMessageIsLostToARenumberedMailbox() async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mark.uidValidity = 7
        s.move.uidValidity = 7
        let gone = try #require(s.move.movedUIDs[s.mark.uids[0]])
        s.mailbox.move(from: try #require(s.move.targetMailbox), uids: [gone], to: "Elsewhere")
        await s.executor.undo(s.move, on: s.account)
        #expect(!s.mark.isUndoable)
        #expect(s.mark.errorMessage?.contains("renumbered") == true)
    }

    enum OtherMark: CaseIterable { case otherAccount, elsewhere, renumbered, later, undone }

    /// Mail that comes back only changes the records that describe that mail.
    @Test(arguments: OtherMark.allCases)
    func aMoveBackLeavesOtherMarkReadRecordsAlone(other: OtherMark) async throws {
        let s = try await sweepWithMove(.archive)
        defer { DemoRegistry.shared.remove(s.account.id) }
        s.mailbox.store(in: s.from, uids: Set(s.mailbox.messages(in: s.from).map(\.uid)), add: true, flags: ["\\Seen"])
        let old = s.mark.uids
        let record = CleanupAction(accountID: other == .otherAccount ? UUID() : s.account.id, kind: .markRead, senderAddress: "", senderName: "",
                                   mailbox: other == .elsewhere ? "Sent" : s.from, uids: old, isUndoable: true,
                                   uidValidity: other == .renumbered ? 7 : s.mark.uidValidity)
        record.performedAt = other == .later ? s.move.performedAt.addingTimeInterval(60) : s.mark.performedAt
        if other == .undone { record.undoneAt = Date() }
        s.container.mainContext.insert(record)
        try s.container.mainContext.save()
        await s.executor.undo(s.move, on: s.account)
        try #require(s.mark.uids != old, "the record of this mail did change")
        #expect(record.uids == old && record.isUndoable)
    }

    enum OtherMove: CaseIterable { case earlier, undone, renumbered, elsewhere, otherAccount }

    /// Only a move that still stands, made since, from the same mailbox under
    /// the same numbering, says anything about where the marked mail is.
    @Test(arguments: OtherMove.allCases)
    func undoingMarkReadIgnoresMovesOfOtherMail(other: OtherMove) async throws {
        let (container, account, mailbox, basePlan) = try await setUp(flavor: .generic(delimiter: "/", inboxPrefix: false))
        defer { DemoRegistry.shared.remove(account.id) }
        var item = basePlan.items[0]
        item.markRead = true
        item.archive = false
        let uids = Set(item.cluster.pendingUIDs)
        mailbox.store(in: "INBOX", uids: uids, add: false, flags: ["\\Seen"])
        let context = container.mainContext
        let executor = PlanExecutor(modelContext: context)
        await executor.apply(CleanupPlan(items: [item]), to: account, recordRules: false, guarded: false)
        let mark = try #require(try context.fetch(FetchDescriptor<CleanupAction>()).first { $0.kind == .markRead })

        let move = CleanupAction(accountID: other == .otherAccount ? UUID() : account.id, kind: .archive, senderAddress: "", senderName: "",
                                 mailbox: other == .elsewhere ? "Sent" : "INBOX", uids: mark.uids, isUndoable: true,
                                 uidValidity: other == .renumbered ? 7 : mark.uidValidity)
        move.targetMailbox = "Archive"
        move.targetUIDs = mark.uids.indices.map { UInt32($0 + 1) }
        if other == .earlier { move.performedAt = mark.performedAt.addingTimeInterval(-60) }
        if other == .undone { move.undoneAt = Date() }
        context.insert(move)
        try context.save()

        await executor.undo(mark, on: account)
        #expect(mark.isUndone, "\(executor.phase.label)")
        #expect(mailbox.messages(in: "INBOX").filter { uids.contains($0.uid) }.allSatisfy { !$0.flags.contains("\\Seen") })
    }

    /// Records from before this version list their UIDs in the plan's order.
    @Test func aMovePairsItsUIDsInAscendingOrder() {
        let move = CleanupAction(accountID: UUID(), kind: .archive, senderAddress: "", senderName: "", mailbox: "INBOX", uids: [30, 10, 20], isUndoable: true)
        move.targetUIDs = [1, 2, 3]
        #expect(move.movedUIDs == [10: 1, 20: 2, 30: 3])
    }

    /// The refused move does not say where its mail is, but the later one does.
    @Test func undoingMarkReadWorksWhenALaterSweepMovedSomeOfTheMail() async throws {
        let (container, account, mailbox, basePlan) = try await setUp(flavor: .generic(delimiter: "/", inboxPrefix: false))
        defer { DemoRegistry.shared.remove(account.id) }
        var item = try #require(basePlan.items.first { $0.cluster.pendingUIDs.count >= 2 })
        item.markRead = true
        let uids = item.cluster.pendingUIDs
        mailbox.store(in: "INBOX", uids: Set(uids), add: false, flags: ["\\Seen"])
        mailbox.beforeWrite = { write in
            if write.operation == "MOVE" { throw IMAPError.commandFailed(command: "UID MOVE", response: "NO test refusal") }
        }
        let executor = PlanExecutor(modelContext: container.mainContext)
        await executor.apply(CleanupPlan(items: [item]), to: account, recordRules: false, guarded: false)
        mailbox.beforeWrite = nil
        item.markRead = false
        item.cluster.uids = [uids[0]]
        await executor.apply(CleanupPlan(items: [item]), to: account, recordRules: false, guarded: false)

        let actions = try container.mainContext.fetch(FetchDescriptor<CleanupAction>())
        let mark = try #require(actions.first { $0.kind == .markRead })
        let moved = try #require(actions.first { !$0.movedUIDs.isEmpty })
        #expect(moved.uids == [uids[0]])
        await executor.undo(mark, on: account)
        #expect(mark.isUndone, "\(executor.phase.label)")
        let target = try #require(moved.targetMailbox)
        let unread = { (place: String) in Set(mailbox.messages(in: place).filter { !$0.flags.contains("\\Seen") }.map(\.uid)) }
        #expect(unread(target).isSuperset(of: moved.targetUIDs))
        #expect(unread("INBOX").isSuperset(of: uids.dropFirst()))
    }

    /// A refused move leaves the mail in place, so its old UIDs still hold, also
    /// when another app has taken one message away since.
    @Test(arguments: [false, true])
    func undoingMarkReadWorksWhenTheMoveWasRefused(oneLeft: Bool) async throws {
        let (container, account, mailbox, basePlan) = try await setUp(flavor: .generic(delimiter: "/", inboxPrefix: false))
        defer { DemoRegistry.shared.remove(account.id) }
        var item = basePlan.items[0]
        item.markRead = true
        let uids = Set(item.cluster.pendingUIDs)
        mailbox.store(in: "INBOX", uids: uids, add: false, flags: ["\\Seen"])
        mailbox.beforeWrite = { write in
            if write.operation == "MOVE" { throw IMAPError.commandFailed(command: "UID MOVE", response: "NO test refusal") }
        }
        let executor = PlanExecutor(modelContext: container.mainContext)
        await executor.apply(CleanupPlan(items: [item]), to: account, recordRules: false, guarded: false)
        let mark = try #require(try container.mainContext.fetch(FetchDescriptor<CleanupAction>()).first { $0.kind == .markRead })
        try #require(mark.uids.count >= 2)
        if oneLeft { mailbox.move(from: "INBOX", uids: [mark.uids[0]], to: "Elsewhere") }
        await executor.undo(mark, on: account)
        #expect(mark.isUndone, "\(executor.phase.label)")
        #expect(executor.phase.label.contains("1 message is no longer") == oneLeft)
        #expect(mailbox.messages(in: "INBOX").filter { uids.contains($0.uid) }.allSatisfy { !$0.flags.contains("\\Seen") })
    }

    /// Two mailboxes can each have a message with the same UID. The guard must
    /// judge the one being swept, and only that one is marked swept.
    @Test func aUIDIsOnlyMatchedInItsOwnMailbox() async throws {
        let (container, account, mailbox, basePlan) = try await setUp(flavor: .generic(delimiter: "/", inboxPrefix: false))
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        var item = try #require(basePlan.items.first { $0.cluster.pendingUIDs.count >= 2 })
        let flagged = item.cluster.pendingUIDs[0], plain = item.cluster.pendingUIDs[1]
        item.cluster.uids = [flagged, plain]
        let accountID = account.id
        for row in try context.fetch(FetchDescriptor<MessageHeader>(predicate: #Predicate { $0.accountID == accountID })) where [flagged, plain].contains(row.uid) {
            row.subject = "Sale"
            row.isFlagged = row.uid == flagged
        }
        let others = [flagged, plain].map { uid in
            MessageHeader(accountID: account.id, uid: uid, mailbox: "Archive", subject: "Sale", senderName: "", senderAddress: "other@x.example",
                          receivedAt: .distantPast, isUnread: true, isFlagged: uid == plain, listUnsubscribe: nil, listUnsubscribePost: nil, listID: nil, messageID: nil)
        }
        others.forEach(context.insert)
        try context.save()

        let executor = PlanExecutor(modelContext: context)
        await executor.apply(CleanupPlan(items: [item]), to: account, recordRules: false, guarded: true, policy: .thorough)
        let inbox = Set(mailbox.messages(in: "INBOX").map(\.uid))
        #expect(inbox.contains(flagged), "held, whatever the other mailbox's message says")
        #expect(!inbox.contains(plain))
        #expect(others.allSatisfy { !$0.isSweptLocally })
        let action = try #require(try context.fetch(FetchDescriptor<CleanupAction>()).first)
        #expect(action.uids == [plain] && action.heldUIDs == [flagged])
    }

    private enum UnreadCheckFault: CaseIterable { case stop, refused, lostConnection }

    /// The sweep asks which mail is unread before it marks any. Whatever goes
    /// wrong there, nothing is marked read for that sender, and only a refusal
    /// lets the sweep go on to the next one. That sender's mail stays where it
    /// is too: moved now, it would be filed away without the mark it was to get.
    @Test(arguments: UnreadCheckFault.allCases, [false, true])
    private func aFailedUnreadCheckMarksAndMovesNothing(fault: UnreadCheckFault, archive: Bool) async throws {
        let (container, account, mailbox, basePlan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        var plan = basePlan
        try #require(plan.items.count >= 3)
        for index in plan.items.indices {
            plan.items[index].markRead = true
            plan.items[index].archive = archive
            mailbox.store(in: plan.items[index].cluster.mailbox, uids: Set(plan.items[index].cluster.pendingUIDs), add: false, flags: ["\\Seen"])
        }
        let victim = plan.items[1].cluster
        let executor = PlanExecutor(modelContext: container.mainContext)
        mailbox.beforeUnreadCheck = { uids in
            guard Set(uids) == Set(victim.pendingUIDs) else { return }
            switch fault {
            case .stop: await MainActor.run { executor.cancel() }
            case .refused: throw IMAPError.commandFailed(command: "UID FETCH flags", response: "NO test refusal")
            case .lostConnection: throw IMAPError.connectionClosed
            }
        }
        await executor.apply(plan, to: account, recordRules: true, guarded: false)

        let seen = Set(mailbox.messages(in: victim.mailbox).filter { $0.flags.contains("\\Seen") }.map(\.uid))
        #expect(seen.isDisjoint(with: victim.pendingUIDs))
        #expect(seen.isSuperset(of: plan.items[0].cluster.pendingUIDs))
        #expect(RuleStore.all(in: container.mainContext)[victim.address] == nil)
        let victimActions = try container.mainContext.fetch(FetchDescriptor<CleanupAction>()).filter { $0.senderAddress == victim.address }
        #expect(victimActions.allSatisfy { !$0.isUndoable && $0.kind == .markRead })
        #expect(Set(mailbox.messages(in: "INBOX").map(\.uid)).isSuperset(of: victim.pendingUIDs))
        let address = victim.address
        let rows = try container.mainContext.fetch(FetchDescriptor<MessageHeader>(predicate: #Predicate { $0.senderAddress == address }))
        #expect(rows.allSatisfy { !$0.isSweptLocally })
        let later = plan.items.dropFirst(2).flatMap(\.cluster.pendingUIDs)
        if fault == .refused {
            #expect(seen.isSuperset(of: later), "the other senders still go through")
            #expect(executor.lastOutcome.failedSenders == 1)
            #expect(victimActions.first?.errorMessage?.contains("test refusal") == true)
        } else {
            #expect(seen.isDisjoint(with: later))
            #expect(victimActions.isEmpty)
        }
        #expect(executor.lastOutcome.stopped == (fault == .stop))
    }

    /// The record is saved before the command goes out. Until the server
    /// confirms, it must say so rather than look like a finished action. A
    /// label change stays undoable meanwhile, because putting it back is safe
    /// whether or not it landed; a move does not (see the next test).
    @Test func aLabelInFlightIsRecordedAsInterruptedButUndoable() async throws {
        let (container, account, mailbox, plan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let seen = WriteCounter()
        final class Snapshot: @unchecked Sendable { var error: String?; var undoable = true }
        let snapshot = Snapshot()
        mailbox.beforeWrite = { _ in
            guard await seen.next() == 1 else { return }
            await MainActor.run {
                let action = try? container.mainContext.fetch(FetchDescriptor<CleanupAction>()).first
                snapshot.error = action?.errorMessage
                snapshot.undoable = action?.isUndoable ?? true
            }
        }

        let executor = PlanExecutor(modelContext: container.mainContext)
        await executor.apply(plan, to: account, recordRules: false, guarded: false)

        #expect(snapshot.error == PlanExecutor.interrupted)
        #expect(snapshot.undoable == true)
        let settled = try container.mainContext.fetch(FetchDescriptor<CleanupAction>())
        #expect(settled.allSatisfy { $0.errorMessage == nil && $0.isUndoable }, "confirmation clears the interruption")
    }

    @Test func aMoveInFlightIsNotUndoableUntilTheServerSaysWhereItWent() async throws {
        let (container, account, mailbox, plan) = try await setUp(flavor: .generic(delimiter: "/", inboxPrefix: false))
        defer { DemoRegistry.shared.remove(account.id) }
        final class Snapshot: @unchecked Sendable { var error: String?; var undoable = true }
        let snapshot = Snapshot()
        let seen = WriteCounter()
        mailbox.beforeWrite = { write in
            guard write.operation == "MOVE", await seen.next() == 1 else { return }
            await MainActor.run {
                let action = try? container.mainContext.fetch(FetchDescriptor<CleanupAction>()).first { $0.targetMailbox != nil }
                snapshot.error = action?.errorMessage
                snapshot.undoable = action?.isUndoable ?? true
            }
        }
        await PlanExecutor(modelContext: container.mainContext).apply(plan, to: account, recordRules: false, guarded: false)

        #expect(snapshot.error == PlanExecutor.interrupted)
        #expect(snapshot.undoable == false)
    }

    /// A write that fails on the way (not refused) may have happened. It is
    /// logged as unknown, a label change keeps its Undo, the local index is
    /// not marked swept, and the run stops instead of failing sender after
    /// sender on a dead connection.
    @Test func aLostConnectionIsLoggedAsUnknownAndEndsTheRun() async throws {
        let (container, account, mailbox, plan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        let first = plan.items[0].cluster.address
        mailbox.beforeWrite = { _ in throw IMAPError.connectionClosed }

        let executor = PlanExecutor(modelContext: context)
        await executor.apply(plan, to: account, recordRules: true, guarded: false)

        guard case .failed = executor.phase else { Issue.record("expected failure, got \(executor.phase.label)"); return }
        let actions = try context.fetch(FetchDescriptor<CleanupAction>())
        #expect(Set(actions.map(\.senderAddress)) == [first], "later senders were not attempted")
        let label = try #require(actions.first { $0.kind == .label })
        #expect(label.errorMessage?.contains("may or may not have happened") == true)
        #expect(label.isUndoable, "a label change can always be put back")
        #expect(RuleStore.all(in: context).isEmpty)
        let accountID = account.id
        let swept = try context.fetchCount(FetchDescriptor<MessageHeader>(predicate: #Predicate { $0.accountID == accountID && $0.isSweptLocally }))
        #expect(swept == 0)
    }

    /// A write cut short after some chunks: the record narrows to what the
    /// server confirmed, only those are marked swept, and the rest stay put.
    @Test func aPartialArchiveRecordsOnlyWhatWentThrough() async throws {
        let (container, account, mailbox, basePlan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        var plan = basePlan
        plan.items = [basePlan.items.first { $0.cluster.pendingUIDs.count >= 2 }].compactMap { $0 }
        try #require(!plan.items.isEmpty)
        plan.items[0].disposition = .archiveOnly
        let uids = plan.items[0].cluster.pendingUIDs.sorted()
        let applied = Array(uids.prefix(uids.count / 2))
        mailbox.beforeWrite = { write in
            if write.operation == "-X-GM-LABELS" {
                throw PartialWriteError(applied: applied, reason: "NO test refusal")
            }
        }

        let executor = PlanExecutor(modelContext: context)
        await executor.apply(plan, to: account, recordRules: true, guarded: false)

        let archive = try #require(try context.fetch(FetchDescriptor<CleanupAction>()).first { $0.kind == .archive })
        #expect(archive.uids == applied)
        #expect(archive.errorMessage?.hasPrefix("Only \(applied.count) of \(uids.count) went through") == true)
        #expect(archive.isUndoable, "what did go through can be put back")
        let accountID = account.id
        let swept = Set(try context.fetch(FetchDescriptor<MessageHeader>(predicate: #Predicate { $0.accountID == accountID && $0.isSweptLocally })).map(\.uid))
        #expect(swept == Set(applied))
        #expect(executor.lastOutcome.messages == applied.count)
        #expect(executor.lastOutcome.failedSenders == 1)
        #expect(RuleStore.all(in: context).isEmpty)
    }

    /// Stop during the rules sweep of an automatic pass ends the pass there:
    /// it does not go on to read mail or report a finished tidy-up.
    @Test func stoppingATidyUpEndsThePass() async throws {
        let (container, account, mailbox, plan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        for item in plan.items { RuleStore.set(.sweep, for: item.cluster.address, in: context) }

        let engine = SyncEngine(modelContext: context)
        let executor = PlanExecutor(modelContext: context)
        let maintainer = Maintainer(modelContext: context, engine: engine, executor: executor)
        final class Reports { var texts: [String] = [] }
        let reported = Reports()
        maintainer.onFinished = { reported.texts.append($0) }
        let writes = WriteCounter()
        mailbox.beforeWrite = { _ in
            if await writes.next() == 1 { await MainActor.run { maintainer.cancel() } }
        }

        let model = StubModel()
        await maintainer.run(accounts: [account], model: model, settings: .defaults, policy: .balanced)

        #expect(maintainer.phase == .idle)
        #expect(reported.texts.isEmpty, "a stopped pass is not a finished one")
        #expect(await writes.count == 1)
        #expect(await model.requests.isEmpty, "nothing was read after Stop")
    }

    /// A Stop button that only knows the engine (the Brief's, while a tidy-up
    /// is indexing) must still end the pass before it sweeps.
    @Test func stoppingTheIndexStepOfATidyUpSweepsNothing() async throws {
        let (container, account, mailbox, plan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        for item in plan.items { RuleStore.set(.sweep, for: item.cluster.address, in: context) }

        let engine = SyncEngine(modelContext: context)
        let maintainer = Maintainer(modelContext: context, engine: engine, executor: PlanExecutor(modelContext: context))
        let writes = WriteCounter()
        mailbox.beforeWrite = { _ in _ = await writes.next() }
        mailbox.beforeOpen = { _ in await MainActor.run { engine.cancel() } }

        let model = StubModel()
        await maintainer.run(accounts: [account], model: model, settings: .defaults, policy: .balanced)

        #expect(await writes.count == 0, "no rule was applied after Stop")
        #expect(await model.requests.isEmpty)
        #expect(maintainer.phase == .idle)
    }

    /// The same for the Sweep screen's Stop, which only knows the executor:
    /// the pass must not go on to read or to the next account.
    @Test func stoppingTheSweepStepOfATidyUpEndsThePass() async throws {
        let (container, account, mailbox, plan) = try await setUp()
        defer { DemoRegistry.shared.remove(account.id) }
        let context = container.mainContext
        for item in plan.items { RuleStore.set(.sweep, for: item.cluster.address, in: context) }

        let executor = PlanExecutor(modelContext: context)
        let maintainer = Maintainer(modelContext: context, engine: SyncEngine(modelContext: context), executor: executor)
        let writes = WriteCounter()
        mailbox.beforeWrite = { _ in
            if await writes.next() == 1 { await MainActor.run { executor.cancel() } }
        }

        let model = StubModel()
        await maintainer.run(accounts: [account], model: model, settings: .defaults, policy: .balanced)

        #expect(await writes.count == 1)
        #expect(await model.requests.isEmpty, "nothing was read after Stop")
        #expect(maintainer.phase == .idle)
    }

    /// RFC 8058 promises the one-click POST only for the URL on the message
    /// that carried the header. Mixing a URL from one message with the flag
    /// from another would POST somewhere that never agreed to it.
    @Test func unsubscribeLinkAndOneClickComeFromTheSameMessage() throws {
        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let account = MailAccount(displayName: "A", username: "a@x", host: "h", port: 1, kind: .generic, security: .tls)
        context.insert(account)
        func add(_ uid: UInt32, _ from: String, ageHours: Double, link: String?, post: String?) {
            context.insert(MessageHeader(
                accountID: account.id, uid: uid, mailbox: "INBOX", subject: "S\(uid)", senderName: "", senderAddress: from,
                receivedAt: Date(timeIntervalSinceNow: -ageHours * 3600), isUnread: true, isFlagged: false,
                listUnsubscribe: link, listUnsubscribePost: post, listID: nil, messageID: nil))
        }
        // Older mail offers one-click on link A; newer mail has link B only.
        add(1, "one@x.example", ageHours: 48, link: "<https://a.example/u>", post: "List-Unsubscribe=One-Click")
        add(2, "one@x.example", ageHours: 1, link: "<https://b.example/u>", post: nil)
        // The one-click header arrived on a message with no link at all.
        add(3, "two@x.example", ageHours: 48, link: "<https://c.example/u>", post: nil)
        add(4, "two@x.example", ageHours: 1, link: nil, post: "List-Unsubscribe=One-Click")
        try context.save()
        try SenderProfileBuilder.rebuild(for: account, in: context)

        let profiles = SenderProfileBuilder.assessments(for: account, in: context).map(\.cluster)
        let messages = try context.fetch(FetchDescriptor<MessageHeader>())
        let clusters = SenderClusterBuilder.build(messages: messages, contactedAddresses: [])
        for (label, set) in [("profile", profiles), ("cluster", clusters)] {
            let one = try #require(set.first { $0.address == "one@x.example" })
            #expect(one.unsubscribeValue == "<https://a.example/u>", "\(label)")
            #expect(one.supportsOneClickUnsubscribe, "\(label)")
            let two = try #require(set.first { $0.address == "two@x.example" })
            #expect(two.unsubscribeValue == "<https://c.example/u>", "\(label)")
            #expect(!two.supportsOneClickUnsubscribe, "\(label): no message carried both")
        }
    }
}
