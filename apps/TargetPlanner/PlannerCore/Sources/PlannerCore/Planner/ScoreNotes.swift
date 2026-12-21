import Foundation

/// The four factors of the score (spec: Score = 100 · T^0.35 · F^0.25 · C^0.30 · S^0.10 · (1 + H)).
public enum ScoreFactor: String, Sendable, CaseIterable {
    case time, framing, brightness, seeing

    /// "Time", "Framing", "Brightness", "Seeing".
    public var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// The factor's weight in the score.
    public var weight: Double {
        switch self {
        case .time: Scorer.weights.t
        case .framing: Scorer.weights.f
        case .brightness: Scorer.weights.c
        case .seeing: Scorer.weights.s
        }
    }
}

/// Good, marginal or poor, for the score ring and the factor bars (the same limits for both).
public enum ScoreBand: String, Sendable {
    case good, marginal, poor

    /// `fraction`: a factor (0 to 1), or a score divided by 100.
    public init(fraction: Double) {
        self = fraction >= 0.7 ? .good : fraction >= 0.4 ? .marginal : .poor
    }
}

extension ScoredTarget {
    public func value(of factor: ScoreFactor) -> Double {
        switch factor {
        case .time: t
        case .framing: f
        case .brightness: c
        case .seeing: s
        }
    }

    /// The share of the score a factor costs: 1 − value^weight (0 when the factor is perfect).
    public func loss(to factor: ScoreFactor) -> Double {
        1 - pow(min(max(value(of: factor), 0), 1), factor.weight)
    }

    public var band: ScoreBand { ScoreBand(fraction: score / 100) }

    /// The one factor that holds the score down, for the row's "Limited by …" note (aesthetics audit B3): it costs
    /// a tenth of the score or more, and half again as much as any other factor. Nil when the score is spread
    /// over several factors or nothing costs much, and for hidden rows (their reason says why).
    public var limitingFactor: ScoreFactor? {
        guard hidden == nil else { return nil }
        let losses = ScoreFactor.allCases.map { ($0, loss(to: $0)) }.sorted { $0.1 > $1.1 }
        guard let worst = losses.first, worst.1 >= 0.10 else { return nil }
        let next = losses.dropFirst().first?.1 ?? 0
        return worst.1 >= next * 1.5 ? worst.0 : nil
    }

    /// Whether moonlight brightens the sky at the target by half a magnitude or more along its track.
    public var isMoonlit: Bool {
        guard let sky = track.skyMu, let dark = track.skyMuNoMoon else { return false }
        return dark - sky >= 0.5
    }

    /// Whether cloud takes over four tenths of the time the target is up (the rule the target page's reason uses).
    public var isCloudedOut: Bool { track.usableMinutes < track.upMinutes * 0.6 }

    /// "Limited by a short window", "Limited by cloud", "Limited by framing", "Limited by moonlight",
    /// "Limited by brightness", "Limited by seeing"; nil when no single factor limits the score.
    public var limitNote: String? {
        switch limitingFactor {
        case .time: isCloudedOut ? "Limited by cloud" : "Limited by a short window"
        case .framing: "Limited by framing"
        case .brightness: isMoonlit ? "Limited by moonlight" : "Limited by brightness"
        case .seeing: "Limited by seeing"
        case nil: nil
        }
    }
}

/// A long method note cut into its sentences, for a page of its own (aesthetics audit B7, B1).
public enum MethodNote {
    /// Splits after a full stop that is followed by a space and a capital letter or an opening quote, so "DR0.2" and
    /// "0.35 or more" stay whole. Each paragraph keeps its full stop.
    public static func paragraphs(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            current.append(c)
            if c == ".", i + 2 < chars.count, chars[i + 1] == " ",
               chars[i + 2].isUppercase || chars[i + 2] == "\"" || chars[i + 2] == "\u{201C}" {
                out.append(current)
                current = ""
                i += 2
                continue
            }
            i += 1
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }
}
