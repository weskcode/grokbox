import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

/// Says needsYou with a reply and a quick action for every message, but
/// attaches a different action likelihood to each one in turn.
private actor LikelihoodModel: TextModel {
    nonisolated let name = "Likelihood stub"
    private let script: [Double?]
    private var next = 0
    /// Summary text (which carries the subject) to the likelihood it was given.
    private(set) var given: [String: Double?] = [:]

    init(script: [Double?]) { self.script = script }

    func availability() async -> ModelAvailability { .available }

    func read(_ request: ReadRequest) async throws -> ReadResult {
        let likelihood = script[next % script.count]
        next += 1
        // Numbered, because the demo mailbox repeats subjects.
        let summary = "Stub \(next): \(request.subject)"
        // The engine stores the sanitised summary, so that is what the test can look up.
        given[ReaderPrompt.sanitize(summary)] = likelihood
        return ReadResult(summary: summary, importance: .needsYou, reason: "stub", actionType: .reply, dueHint: nil, isQuick: true,
                          actionLikelihood: likelihood)
    }

    func categorize(_ request: CategorizeRequest) async throws -> CategorizeResult {
        CategorizeResult(category: .unknown, reason: "stub")
    }
}

@MainActor
@Suite(.serialized)
struct ReadTriageTests {
    @Test func theReadPassAppliesTheThreeBandDecision() async throws {
        let server = try DemoMailServer(persona: .work)
        try await server.start()
        defer { server.stop() }

        let container = ModelContainer.grokboxTestContainer()
        let context = container.mainContext
        let account = MailAccount(displayName: "Demo", username: server.username, host: "127.0.0.1", port: Int(server.port), kind: .demo, security: .none)
        context.insert(account); try context.save()
        try KeychainStore.save(password: DemoMailServer.password, for: account.keychainAccount)
        defer { try? KeychainStore.delete(account: account.keychainAccount) }

        let engine = SyncEngine(modelContext: context)
        await engine.indexNow(account: account, mode: .full(limit: 10_000))
        let model = LikelihoodModel(script: [nil, 0.10, 0.40, 0.90])
        await engine.readNow(account: account, model: model, limit: 12)
        guard case .finished = engine.phase else { Issue.record("read failed: \(engine.phase.label)"); return }

        let given = await model.given
        let id = account.id
        let read = try context.fetch(FetchDescriptor<MessageHeader>(predicate: #Predicate { $0.accountID == id && $0.summary != nil }))
        #expect(read.count >= 4)
        var seen = Set<String>()
        for message in read {
            guard let summary = message.summary, let entry = given[summary] else {
                Issue.record("a stored summary the stub never produced: \(message.summary ?? "nil")")
                continue
            }
            guard let likelihood = entry else {
                // No likelihood: today's behaviour, the model's own call stands.
                #expect(message.importance == .needsYou)
                #expect(message.actionType == .reply && message.isQuick)
                seen.insert("nil")
                continue
            }
            switch likelihood {
            case 0.10:
                #expect(message.importance == .unsure, "a needsYou the likelihood contradicts fails closed to not sure")
                #expect(message.briefRank == 1)
                #expect(message.actionType == .none && !message.isQuick, "no action for a message that is not needsYou")
            case 0.40:
                #expect(message.importance == .unsure)
                #expect(message.briefRank == 1)
                #expect(message.actionType == .none && !message.isQuick, "action and quick stay tied to needsYou")
            default:
                #expect(message.importance == .needsYou)
                #expect(message.actionType == .reply && message.isQuick)
            }
            seen.insert("\(likelihood)")
        }
        #expect(seen == ["nil", "0.1", "0.4", "0.9"], "every band was exercised")
    }
}
