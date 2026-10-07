import Foundation
import Testing
@testable import GrokboxCore

struct SensitivityTests {
    @Test func fairlySureKeepsToday() {
        let t = SensitivityTable.thresholds(needsYou: .fairly, notAction: .fairly, categoryFit: .fairly)
        #expect(t == TriageThresholds.standard)
        #expect(t.actionRequired == 0.55 && t.actionNotRequired == 0.20 && t.categoryConfidence == 0.60)
    }

    @Test func onlyALittleSureIsMorePermissiveAndVerySureIsStricter() {
        // Needs-you and category fit: a lower cut point lets more through.
        for setting in [SensitivitySetting.needsYou, .categoryFit] {
            #expect(SensitivityTable.value(.little, for: setting) < SensitivityTable.value(.fairly, for: setting))
            #expect(SensitivityTable.value(.fairly, for: setting) < SensitivityTable.value(.very, for: setting))
        }
        // No-action: a higher cut point sets more mail aside, so "a little sure" is the high one.
        #expect(SensitivityTable.value(.little, for: .notAction) > SensitivityTable.value(.fairly, for: .notAction))
        #expect(SensitivityTable.value(.fairly, for: .notAction) > SensitivityTable.value(.very, for: .notAction))
    }

    @Test func everyCombinationIsAValidOrderedTaxonomy() throws {
        for needs in Sensitivity.allCases {
            for none in Sensitivity.allCases {
                for fit in Sensitivity.allCases {
                    let t = SensitivityTable.thresholds(needsYou: needs, notAction: none, categoryFit: fit)
                    #expect(t.actionRequired > t.actionNotRequired, "\(needs) \(none) \(fit)")
                    try CategoryTaxonomy(categories: [], thresholds: t).validate()
                }
            }
        }
    }

    @Test func aLevelRoundTripsThroughItsValue() {
        for setting in SensitivitySetting.allCases {
            for level in Sensitivity.allCases {
                #expect(SensitivityTable.level(of: SensitivityTable.value(level, for: setting), for: setting) == level)
            }
        }
    }

    @Test func aValueFromElsewhereReadsAsTheNearestWord() {
        #expect(SensitivityTable.level(of: 0.58, for: .needsYou) == .fairly)
        #expect(SensitivityTable.level(of: 0.95, for: .needsYou) == .very)
        #expect(SensitivityTable.level(of: 0.05, for: .notAction) == .very)
        #expect(SensitivityTable.level(of: .nan, for: .categoryFit) == .fairly)
    }

    @Test func theWordsMatchTheDesign() {
        #expect(SensitivityTable.label(.little, for: .needsYou) == "Only a little sure")
        #expect(SensitivityTable.label(.fairly, for: .categoryFit) == "Fairly sure")
        #expect(SensitivityTable.label(.fairly, for: .notAction) == "Fairly sure it needs nothing")
        #expect(SensitivityTable.label(.very, for: .notAction) == "Very sure it needs nothing")
    }

    /// The words change which band a mail lands in, through the same `Triage` the reader pass uses.
    @Test func theWordsMoveTheBandEdges() {
        let permissive = SensitivityTable.thresholds(needsYou: .little, notAction: .little, categoryFit: .fairly)
        let strict = SensitivityTable.thresholds(needsYou: .very, notAction: .very, categoryFit: .fairly)
        #expect(Triage.importance(actionLikelihood: 0.45, fallback: .worthKnowing, thresholds: permissive) == .needsYou)
        #expect(Triage.importance(actionLikelihood: 0.45, fallback: .worthKnowing, thresholds: .standard) == .unsure)
        #expect(Triage.importance(actionLikelihood: 0.45, fallback: .worthKnowing, thresholds: strict) == .unsure)
        #expect(Triage.importance(actionLikelihood: 0.60, fallback: .worthKnowing, thresholds: strict) == .unsure)
        #expect(Triage.importance(actionLikelihood: 0.60, fallback: .worthKnowing, thresholds: .standard) == .needsYou)
        #expect(Triage.importance(actionLikelihood: 0.25, fallback: .worthKnowing, thresholds: permissive) == .worthKnowing)
        #expect(Triage.importance(actionLikelihood: 0.25, fallback: .worthKnowing, thresholds: .standard) == .unsure)
    }
}
