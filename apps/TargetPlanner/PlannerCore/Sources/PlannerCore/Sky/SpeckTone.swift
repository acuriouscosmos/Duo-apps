import Foundation

/// Tones down the larger sulfur and oxygen specks at the finest zoom (Jake on 211.1, Sh2-124 in SHO: "tone it down
/// a bit"). The dot clip takes out one-pixel star specks; the pink and red specks left are residues of brighter
/// stars, positive in all three lines and two to three order-5 pixels (30–40″) across, too wide for its ±1–2 px
/// neighbours. This runs the same rule (SpikeClip) on sulfur and oxygen with the neighbour ring at 3 and 4 pixels,
/// high side only, two passes, at orders 5 and 6, with the guard list. Hydrogen-alpha is not touched: its specks
/// are small against the nebula, and it carries the fine structure. Reference: tools/skymap/speck_tone.py
/// (fixture Fixtures/sky/speck-tone.json).
public enum SpeckTone {
    public static let near = 3
    public static let far = 4
    public static let passes = 2
    /// Orders it applies to: the packs' finest (5) and the survey's on-demand tiles (6).
    public static let minimumOrder = 5

    public static func applies(order: Int, line: EmissionLine) -> Bool { order >= minimumOrder && line != .hydrogen }

    /// One plane of pack codes (width × width, on `curve`) toned for `line`; unchanged for a line left alone.
    /// Code 0 is no data.
    public static func codes(_ plane: [UInt8], line: EmissionLine, curve: EmissionCurve, guarded: [Bool]? = nil,
                             width: Int = HiPS.tileWidth) -> [UInt8] {
        guard line != .hydrogen, plane.count == width * width else { return plane }
        let table: [Float] = (0..<256).map { $0 == 0 ? .nan : Float(curve.rayleighs(code: UInt8($0), line) ?? .nan) }
        var values = plane.map { table[Int($0)] }
        let before = values
        SpikeClip.clip(&values, width: width, height: width, threshold: SpikeClip.threshold(line), guarded: guarded,
                       passes: passes, near: near, far: far, clipLow: false)
        var out = plane
        for i in 0..<plane.count where values[i] != before[i] && values[i].isFinite {
            out[i] = curve.code(rayleighs: Double(values[i]), line)
        }
        return out
    }
}
