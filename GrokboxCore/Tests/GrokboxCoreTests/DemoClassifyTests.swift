import Foundation
import Testing
import SwiftData
@testable import GrokboxCore

@MainActor
@Suite(.serialized)
struct DemoClassifyTests {
    private let taxonomy = CategoryTaxonomy(categories: [
        UserCategory(key: "finance", label: "Finance", description: "Invoices, payment confirmations, and accounting notices"),
        UserCategory(key: "travel", label: "Travel", description: "Flights, hotel stays, and rental bookings"),
        UserCategory(key: "school", label: "School", description: "Notes from my kids' school and teachers"),
    ])

    private func request(_ name: String, _ address: String, _ subjects: [String]) -> CategorizeRequest {
        CategorizeRequest(displayName: name, address: address, sampleSubjects: subjects, messageCount: 10, unreadRatio: 0.5, hasUnsubscribeLink: false)
    }

    @Test func classifyIsDeterministicAndFilesTheObviousSenders() async throws {
        let model = DemoReaderModel()
        let bank = request("Northbank", "alerts@northbank.example", ["Your statement is available", "Large transaction alert"])
        let first = try await model.classify(bank, taxonomy: taxonomy)
        let second = try await model.classify(bank, taxonomy: taxonomy)
        #expect(first == second)
        #expect(first.categoryKey == "finance")
        #expect(TaxonomyDecision.resolve(first, in: taxonomy)?.label == "Finance")

        let airline = try await model.classify(request("SkyJet Airways", "deals@skyjet.example", ["Fares from $49 — book by Sunday"]), taxonomy: taxonomy)
        #expect(airline.categoryKey == "travel")
        let school = try await model.classify(request("Lincoln Elementary", "office@lincoln.example", ["Picture day form"]), taxonomy: taxonomy)
        #expect(school.categoryKey == "school")
    }

    @Test func aSenderWithNoMatchAbstainsSoTheNotSureStateIsReachable() async throws {
        let result = try await DemoReaderModel().classify(request("Recipe of the Day", "daily@recipeoftheday.example", ["One-pan chicken"]), taxonomy: taxonomy)
        #expect(result.categoryKey == TaxonomyDecision.reviewKey)
        #expect(TaxonomyDecision.resolve(result, in: taxonomy) == nil)
        #expect(result != .notSupported, "an answer, not 'cannot classify'")
    }

    @Test func theSensitivityWordChangesWhatIsFiled() async throws {
        // One matching word gives 0.72, which "Fairly sure" (0.60) files and "Very sure" (0.75) does not.
        let one = request("Acme", "x@acme.example", ["Your invoice"])
        let result = try await DemoReaderModel().classify(one, taxonomy: taxonomy)
        #expect(result.categoryKey == "finance")
        var strict = taxonomy
        strict.thresholds.categoryConfidence = SensitivityTable.value(.very, for: .categoryFit)
        #expect(TaxonomyDecision.resolve(result, in: taxonomy) != nil)
        #expect(TaxonomyDecision.resolve(result, in: strict) == nil)
    }

    @Test func theOfflineDemoReaderReportsItselfUnavailableSoSortingFailsCleanly() async throws {
        #expect(await DemoReaderModel().availability() == .available)
        #expect(await DemoReaderModel(isOffline: true).availability().isAvailable == false)
    }

    @Test func theDemoReaderProducesNotSureAndTheThresholdsStillApply() async throws {
        let model = DemoReaderModel()
        let soft = try await model.read(ReadRequest(subject: "Re: Thursday", senderName: "Noor Haddad", senderAddress: "noor@haddad.example",
                                                    senderIsKnownContact: true, receivedAt: .now,
                                                    bodyExcerpt: "Thursday could work. Does that work for you? No rush."))
        #expect(soft.importance == .unsure)
        #expect(soft.actionType == .none && !soft.isQuick)
        #expect(Triage.importance(actionLikelihood: soft.actionLikelihood, fallback: soft.importance, thresholds: .standard) == .unsure)

        let form = try await model.read(ReadRequest(subject: "Picture day form", senderName: "Lincoln Elementary", senderAddress: "office@lincoln.example",
                                                    senderIsKnownContact: false, receivedAt: .now,
                                                    bodyExcerpt: "A form is attached. It may need your signature, or it may only be for your records."))
        #expect(form.importance == .unsure)

        let clear = try await model.read(ReadRequest(subject: "Invoice for March", senderName: "Ben", senderAddress: "ben@x.example",
                                                     senderIsKnownContact: true, receivedAt: .now, bodyExcerpt: "Please review the invoice, due Friday."))
        #expect(clear.importance == .needsYou)
        #expect(Triage.importance(actionLikelihood: clear.actionLikelihood, fallback: clear.importance, thresholds: .standard) == .needsYou)

        let promo = try await model.read(ReadRequest(subject: "50% off", senderName: "Shop", senderAddress: "offers@shop.example",
                                                     senderIsKnownContact: false, receivedAt: .now, bodyExcerpt: "Sale today only."))
        #expect(promo.importance == .noise)
    }

    @Test func theDemoMailboxHoldsNotSureMessagesAfterARead() async throws {
        let server = try DemoMailServer(persona: .personal)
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
        await engine.readNow(account: account, model: DemoReaderModel(), limit: 100)
        let id = account.id
        let all = try context.fetch(FetchDescriptor<MessageHeader>(predicate: #Predicate { $0.accountID == id && $0.summary != nil }))
        let unsure = all.filter { $0.importance == .unsure }
        #expect(!unsure.isEmpty, "demo mode can show the Not sure band")
        #expect(unsure.allSatisfy { $0.briefRank == 1 })
        #expect(all.contains { $0.importance == .needsYou }, "and still shows Now")
    }
}
