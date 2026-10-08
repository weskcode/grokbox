import Foundation

/// The cut points of the three-band triage. They are starting values, not
/// calibrated probabilities: a small local model's number is a ranking
/// signal (ADR-0025).
public struct TriageThresholds: Codable, Sendable, Equatable {
    /// At or above this the message needs you.
    public var actionRequired: Double
    /// At or below this nothing is asked of the reader.
    public var actionNotRequired: Double
    /// A category answer below this confidence is treated as no answer.
    public var categoryConfidence: Double

    public init(actionRequired: Double = 0.55, actionNotRequired: Double = 0.20, categoryConfidence: Double = 0.60) {
        self.actionRequired = actionRequired
        self.actionNotRequired = actionNotRequired
        self.categoryConfidence = categoryConfidence
    }

    public static let standard = TriageThresholds()
}

extension TriageThresholds {
    /// A missing or unreadable value takes its default, so stored data from an
    /// older or newer build still loads; `CategoryTaxonomy.load` then validates.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = TriageThresholds.standard
        func value(_ key: CodingKeys, _ fallback: Double) -> Double {
            (try? container.decodeIfPresent(Double.self, forKey: key)) ?? fallback
        }
        self.init(actionRequired: value(.actionRequired, standard.actionRequired),
                  actionNotRequired: value(.actionNotRequired, standard.actionNotRequired),
                  categoryConfidence: value(.categoryConfidence, standard.categoryConfidence))
    }
}

/// Turns the model's action likelihood into an `Importance`. Pure, so the
/// band edges are testable without a model.
public enum Triage {
    /// - Parameter fallback: what the model (or the heuristics) already said.
    ///   It decides when there is no likelihood, and it is the answer for the
    ///   "not action" band, except that a `needsYou` the likelihood now
    ///   contradicts becomes `unsure`: two answers that disagree are not
    ///   enough to let `SweepGuard` stop holding the message.
    public static func importance(actionLikelihood: Double?, fallback: Importance, thresholds: TriageThresholds) -> Importance {
        guard let likelihood = actionLikelihood, !likelihood.isNaN else { return fallback }
        if likelihood >= thresholds.actionRequired { return .needsYou }
        if likelihood > thresholds.actionNotRequired { return .unsure }
        return fallback == .needsYou ? .unsure : fallback
    }

    /// A model's 0...100 number as a 0...1 fraction, clamped.
    public static func fraction(fromPercent percent: Double) -> Double {
        guard !percent.isNaN else { return 0 }
        return min(max(percent, 0), 100) / 100
    }

    /// A free-form number a model was asked for as "0 to 100" (Ollama's JSON).
    /// Apple's guided fields are integers in 0...100 and use
    /// `fraction(fromPercent:)` instead, since there 1 can only mean 1%.
    ///
    /// Small models sometimes answer 0.8 meaning 80%, so a value strictly
    /// between 0 and 1 is already a fraction. 0, 1 and anything above are
    /// percents: a bare 1 reads as 1%, the lower of its two readings, because
    /// a high number is what files a sender into a category or raises a
    /// message to "needs you". Negative values read as 0, values above 100 as
    /// 1, and NaN or infinity as no answer.
    public static func fraction(fromModelNumber value: Double) -> Double? {
        guard value.isFinite else { return nil }
        return value > 0 && value < 1 ? value : fraction(fromPercent: value)
    }
}
