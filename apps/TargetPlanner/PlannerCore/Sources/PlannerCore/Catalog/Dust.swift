import Foundation

/// Dust measured inside a dark or reflection nebula's outline (audit D5): Planck's 857 GHz sky, the data the sky map's
/// dust layer draws, averaged over the outline by the catalog build (`tools/skydata/measure_dust.py`), with the visual
/// extinction it implies (scale fitted against the SFD reddening map; approximate, and low in the coldest cores).
/// Dark nebulae are ranked on it (Jake, 2026-12-19); reflection nebulae show it only, since their light is starlight.
public struct DustMeasure: Sendable, Hashable {
    /// Mean far-infrared brightness at 857 GHz inside the outline, megajanskys per steradian.
    public let farInfrared: Double
    /// Median of a ring 1.25 to 1.75 times the outline.
    public let farInfraredBackground: Double?
    /// The brightest tenth inside the outline (90th percentile).
    public let farInfraredP90: Double?
    /// Visual extinction from `farInfrared`, magnitudes.
    public let extinction: Double
    public let extinctionBackground: Double?
    public let extinctionP90: Double?

    public init(farInfrared: Double, farInfraredBackground: Double? = nil, farInfraredP90: Double? = nil,
                extinction: Double, extinctionBackground: Double? = nil, extinctionP90: Double? = nil) {
        self.farInfrared = farInfrared
        self.farInfraredBackground = farInfraredBackground
        self.farInfraredP90 = farInfraredP90
        self.extinction = extinction
        self.extinctionBackground = extinctionBackground
        self.extinctionP90 = extinctionP90
    }

    /// How dense the dust is, in words.
    public enum Density: String, Sendable, CaseIterable {
        case dense, moderate, thin

        public var label: String {
            switch self {
            case .dense: "Dense dust"
            case .moderate: "Moderate dust"
            case .thin: "Thin dust"
            }
        }
    }

    /// On `rankingExtinction`: dense from 3 magnitudes (an opaque cloud), moderate from 1.2, thin below (cirrus).
    /// The catalog's dark nebulae split about a third dense, half moderate, a sixth thin (DUST.md, 2026-12-19).
    public static let denseFrom = 3.0
    public static let moderateFrom = 1.2

    public var density: Density {
        let a = rankingExtinction
        return a >= Self.denseFrom ? .dense : (a >= Self.moderateFrom ? .moderate : .thin)
    }

    /// The share of the surroundings' extinction taken off the outline's for ranking and the words.
    public static let surroundingsShare = 0.5

    /// The cloud's extinction with half its surroundings' taken off. Planck sees the whole sight line, so a cloud on
    /// the Milky Way's plane would otherwise be credited with all the dust behind it (LDN 443: 80 magnitudes in the
    /// outline and in the ring). Half, not all: the Lynds opacity classes track this best of the simple choices
    /// (rank correlation 0.28 over 1,745 clouds, 0.48 off the plane; the outline alone 0.26, the excess alone 0.14).
    public var rankingExtinction: Double {
        max(extinction - Self.surroundingsShare * max(extinctionBackground ?? 0, 0), 0)
    }

    /// The outline's extinction minus its surroundings'.
    public var extinctionAboveSurroundings: Double? { extinctionBackground.map { extinction - $0 } }

    /// "Dense dust: about 4.2 magnitudes of visual extinction, 1.3 around it"
    public var summary: String {
        "\(density.label): about \(Self.magnitudes(extinction)) of visual extinction"
            + (extinctionBackground.map { ", \(Self.number($0)) around it" } ?? "")
    }

    static func number(_ v: Double) -> String { abs(v) < 1 ? String(format: "%.2f", v) : String(format: "%.1f", v) }

    /// "4.2 magnitudes", "0.35 magnitudes"
    public static func magnitudes(_ v: Double) -> String {
        let n = number(v)
        return n + (n == "1.0" ? " magnitude" : " magnitudes")
    }

    // MARK: Ranking

    /// The surface brightness a measured dark nebula is ranked at. Ranking used to place every dark nebula on its
    /// Lynds opacity class (μV 24 for class 1 down to 22.5 for class 6, a type default, halved); measured dust keeps
    /// that same range and puts each cloud on it by `rankingExtinction`, logarithmically, from 0.8 magnitudes (24)
    /// to 9 (22.5): the 5th and 95th percentiles of the catalog's dark nebulae (DUST.md, 2026-12-19).
    public static let rankingThin = (extinction: 0.8, muV: 24.0)
    public static let rankingDense = (extinction: 9.0, muV: 22.5)

    public static func rankingMuV(extinction: Double) -> Double {
        let lo = log10(rankingThin.extinction), hi = log10(rankingDense.extinction)
        let x = (log10(max(extinction, 1e-6)) - lo) / (hi - lo)
        let t = min(max(x, 0), 1)
        return rankingThin.muV + (rankingDense.muV - rankingThin.muV) * t
    }
}

extension Target {
    /// A dark nebula with measured dust: ranked on it, no longer a type default (Jake, 2026-12-19).
    public var isRankedOnDust: Bool { kind == .dark && dust != nil }

    /// The surface brightness the model ranks continuum targets at: from the dust for a measured dark nebula,
    /// else the catalog's.
    public var rankingMuV: Double? {
        if isRankedOnDust, let d = dust { return DustMeasure.rankingMuV(extinction: d.rankingExtinction) }
        return sbV
    }
}
