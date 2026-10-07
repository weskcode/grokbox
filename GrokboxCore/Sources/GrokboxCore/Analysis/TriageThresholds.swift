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

/// Turns the model's action likelihood into an `Importance`. Pure, so the
/// band edges are testable without a model.
public enum Triage {
    /// - Parameter fallback: what the model (or the heuristics) already said.
    ///   It decides when there is no likelihood, and it is the answer for the
    ///   "not action" band, except that a `needsYou` the likelihood now
    ///   contradicts is lowered to `worthKnowing` rather than kept.
    public static func importance(actionLikelihood: Double?, fallback: Importance, thresholds: TriageThresholds) -> Importance {
        guard let likelihood = actionLikelihood, !likelihood.isNaN else { return fallback }
        if likelihood >= thresholds.actionRequired { return .needsYou }
        if likelihood > thresholds.actionNotRequired { return .unsure }
        return fallback == .needsYou ? .worthKnowing : fallback
    }

    /// A model's 0...100 number as a 0...1 fraction, clamped.
    public static func fraction(fromPercent percent: Double) -> Double {
        guard !percent.isNaN else { return 0 }
        return min(max(percent, 0), 100) / 100
    }
}
