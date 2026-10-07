import Foundation
import Testing
@testable import GrokboxCore

@MainActor
struct UserCategoryEvidenceTests {
    private let finance = UserCategory(key: "finance", label: "Finance", description: "Banks")

    @Test func readsThePercentTheEngineWrote() {
        let written = SyncEngine.userCategoryEvidence(for: finance, ClassifyResult(categoryKey: "finance", confidence: 0.82, reason: "statements"))
        #expect(written == "Matched “Finance” (82%): statements")
        #expect(UserCategoryEvidence.percent(in: written) == 82)
        #expect(UserCategoryEvidence.reason(in: written) == "statements")
    }

    @Test func aLabelWithParenthesesAndPercentSignsDoesNotConfuseIt() {
        let odd = UserCategory(key: "sale", label: "Sale (50%)", description: "Deals")
        let written = SyncEngine.userCategoryEvidence(for: odd, ClassifyResult(categoryKey: "sale", confidence: 0.9, reason: "mentions (100%) off"))
        #expect(UserCategoryEvidence.percent(in: written) == 90)
        #expect(UserCategoryEvidence.reason(in: written) == "mentions (100%) off")
    }

    @Test func noReasonAndMultilineReasons() {
        let bare = SyncEngine.userCategoryEvidence(for: finance, ClassifyResult(categoryKey: "finance", confidence: 0.6, reason: "  "))
        #expect(UserCategoryEvidence.percent(in: bare) == 60)
        #expect(UserCategoryEvidence.reason(in: bare) == nil)
        #expect(UserCategoryEvidence.percent(in: "Matched “Finance” (75%): line one\nline two") == 75)
    }

    @Test func anAbstainOrAnythingElseHasNoPercent() {
        #expect(UserCategoryEvidence.percent(in: SyncEngine.userCategoryAbstainEvidence) == nil)
        #expect(SyncEngine.userCategoryAbstainEvidence == "Not sure which of your categories fits")
        #expect(UserCategoryEvidence.percent(in: nil) == nil)
        #expect(UserCategoryEvidence.percent(in: "") == nil)
        #expect(UserCategoryEvidence.percent(in: "Matched “Finance” (140%)") == nil)
    }

    @Test func theProfileExposesItWithoutTheViewParsing() {
        let profile = SenderProfile(accountID: UUID(), address: "a@x.example")
        let taxonomy = CategoryTaxonomy(categories: [finance])
        #expect(!profile.isUnsureWhichCategory(taxonomy: taxonomy), "never asked")
        profile.userCategoryEvidence = SyncEngine.userCategoryAbstainEvidence
        #expect(profile.isUnsureWhichCategory(taxonomy: taxonomy))
        #expect(!profile.isUnsureWhichCategory(taxonomy: .empty), "no categories, nothing to be unsure about")
        profile.userCategoryKey = "finance"
        profile.userCategoryEvidence = "Matched “Finance” (82%): x"
        #expect(profile.userCategoryPercent == 82)
        #expect(!profile.isUnsureWhichCategory(taxonomy: taxonomy))
    }
}
