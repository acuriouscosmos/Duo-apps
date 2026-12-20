import Foundation

extension EmissionLine {
    /// The line's name in pack manifests and tile files ("halpha", "oiii", "sii").
    public var packKey: String {
        switch self {
        case .hydrogen: "halpha"
        case .oxygen: "oiii"
        case .sulfur: "sii"
        }
    }

    public init?(packKey: String) {
        guard let l = EmissionLine.allCases.first(where: { $0.packKey == packKey }) else { return nil }
        self = l
    }
}

/// The pack's 8-bit curve (tools/skymap/tilecodec.py): code = base + span·asinh(R/knee)/asinh(top/knee), clamped
/// to 1…255, 0 = no data. The numbers come from the manifest and reach the shader as uniforms; nothing else
/// hard-codes them.
public struct EmissionCurve: Sendable, Equatable, Codable {
    public var base: Double
    public var span: Double
    public var top: Double
    public var knee: [String: Double]
    public var lines: [String]

    public init(base: Double, span: Double, top: Double, knee: [String: Double], lines: [String]) {
        self.base = base
        self.span = span
        self.top = top
        self.knee = knee
        self.lines = lines
    }

    /// NSNS DR0.2 packs (releases skytiles-nsns-dr0.2-v1 and -v2; the curve is unchanged).
    public static let nsns = EmissionCurve(base: 16, span: 239, top: 5000,
                                           knee: ["halpha": 2, "oiii": 1, "sii": 1], lines: ["halpha", "oiii", "sii"])

    public func knee(_ line: EmissionLine) -> Double { knee[line.packKey] ?? 1 }

    /// Row band of a line in the stacked image (0, 1, 2).
    public func band(_ line: EmissionLine) -> Int? { lines.firstIndex(of: line.packKey) }

    public func code(rayleighs r: Double, _ line: EmissionLine) -> UInt8 {
        guard r.isFinite else { return 0 }
        let k = knee(line)
        let c = base + span * asinh(r / k) / asinh(top / k)
        return UInt8(min(255, max(1, c.rounded(.toNearestOrEven))))
    }

    /// Rayleighs for a code; nil for 0 (no data).
    public func rayleighs(code: UInt8, _ line: EmissionLine) -> Double? {
        guard code > 0 else { return nil }
        let k = knee(line)
        return k * sinh((Double(code) - base) * asinh(top / k) / span)
    }

    /// asinh(top / knee) per line, the constant the shader needs.
    public func scale(_ line: EmissionLine) -> Double { asinh(top / knee(line)) }
}
