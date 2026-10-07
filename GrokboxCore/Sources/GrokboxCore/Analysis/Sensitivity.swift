import Foundation

/// How sure the local model has to be, in words. The settings screen shows
/// these instead of numbers because a small model's percentage is a ranking
/// signal, not a measurement (ADR-0025).
public enum Sensitivity: String, CaseIterable, Sendable, Identifiable {
    case little
    case fairly
    case very

    public var id: String { rawValue }
}

/// Which of the three cut points a `Sensitivity` stands for.
public enum SensitivitySetting: CaseIterable, Sendable {
    /// "Says needs you when": the likelihood at or above which mail needs you.
    case needsYou
    /// "Says not action when": the likelihood at or below which nothing is asked of you.
    case notAction
    /// "Files a sender in one of your categories when": the least confidence that files a sender.
    case categoryFit
}

/// The one table that turns the three words into `TriageThresholds`. Pure, so
/// the mapping and its invariant are tested without a screen.
///
/// "Fairly sure" is today's default for all three. "Only a little sure" is the
/// more permissive word: it needs less certainty to call something needs-you or
/// to file a sender, and it sets aside more mail as no action. "Very sure" is
/// the stricter one. Every needs-you value stays above every no-action value,
/// so no combination can make the bands overlap.
public enum SensitivityTable {
    public static func value(_ level: Sensitivity, for setting: SensitivitySetting) -> Double {
        switch (setting, level) {
        case (.needsYou, .little): 0.40
        case (.needsYou, .fairly): 0.55
        case (.needsYou, .very): 0.70
        // More mail counts as "nothing asked of you" when the cut point is higher.
        case (.notAction, .little): 0.30
        case (.notAction, .fairly): 0.20
        case (.notAction, .very): 0.10
        case (.categoryFit, .little): 0.45
        case (.categoryFit, .fairly): 0.60
        case (.categoryFit, .very): 0.75
        }
    }

    /// The level whose value is nearest, so a taxonomy saved by an older build
    /// or edited by hand still reads as something the menu can show.
    public static func level(of value: Double, for setting: SensitivitySetting) -> Sensitivity {
        guard !value.isNaN else { return .fairly }
        return Sensitivity.allCases.min {
            abs(Self.value($0, for: setting) - value) < abs(Self.value($1, for: setting) - value)
        } ?? .fairly
    }

    public static func thresholds(needsYou: Sensitivity, notAction: Sensitivity, categoryFit: Sensitivity) -> TriageThresholds {
        TriageThresholds(actionRequired: value(needsYou, for: .needsYou),
                         actionNotRequired: value(notAction, for: .notAction),
                         categoryConfidence: value(categoryFit, for: .categoryFit))
    }

    public static func levels(of thresholds: TriageThresholds) -> (needsYou: Sensitivity, notAction: Sensitivity, categoryFit: Sensitivity) {
        (level(of: thresholds.actionRequired, for: .needsYou),
         level(of: thresholds.actionNotRequired, for: .notAction),
         level(of: thresholds.categoryConfidence, for: .categoryFit))
    }

    /// What the pop-up menu shows. The "not action" menu says what the model is sure of.
    public static func label(_ level: Sensitivity, for setting: SensitivitySetting) -> String {
        let base = switch level {
        case .little: "Only a little sure"
        case .fairly: "Fairly sure"
        case .very: "Very sure"
        }
        return setting == .notAction ? base + " it needs nothing" : base
    }
}
