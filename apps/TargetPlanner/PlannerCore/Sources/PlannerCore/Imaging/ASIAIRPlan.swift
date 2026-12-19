import Foundation

/// Plan text for the ASIAIR's Plan → Import box (Jake, 2026-12-19: "Paste the Plan text (Coord. in J2000) here"),
/// in the format its Share button writes:
///
///     Name,RA,DEC,Angle
///     M 42|M 42,05h 35m 26s,-05° 19′ 26″
///
/// The name field is two names joined by a pipe (Jake's own rows repeat the target name, or give the framing name
/// second); his rows leave the Angle column out, so these do too. Whole seconds, ASCII minus, J2000. A mosaic goes in
/// as one row per panel, in shooting order.
public enum ASIAIRPlan {
    public static let header = "Name,RA,DEC,Angle"

    public struct Row: Sendable, Equatable {
        public var name: String
        public var position: Equatorial

        public init(name: String, position: Equatorial) {
            self.name = name
            self.position = position
        }
    }

    /// "05h 35m 26s"
    public static func ra(_ degrees: Double) -> String {
        let secs = Int((AstroMath.norm360(degrees) / 15 * 3600).rounded()) % 86_400
        return String(format: "%02dh %02dm %02ds", secs / 3600, (secs / 60) % 60, secs % 60)
    }

    /// "-05° 19′ 26″" (ASCII minus, as the ASIAIR writes it).
    public static func dec(_ degrees: Double) -> String {
        let secs = Int((abs(degrees) * 3600).rounded())
        return (degrees < 0 && secs > 0 ? "-" : "+") + String(format: "%02d° %02d′ %02d″", secs / 3600, (secs / 60) % 60, secs % 60)
    }

    /// Commas and pipes would split the fields; line breaks the rows.
    static func clean(_ name: String) -> String {
        name.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "|", with: " ")
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    public static func line(_ row: Row) -> String {
        let n = clean(row.name)
        return "\(n)|\(n),\(ra(row.position.ra)),\(dec(row.position.dec))"
    }

    public static func text(_ rows: [Row]) -> String {
        ([header] + rows.map(line)).joined(separator: "\n") + "\n"
    }

    /// Rows for a target, or one per mosaic panel ("NGC 7000 panel 1", western first, numbered as in the app).
    /// `centre`: a single frame's moved centre (audit F15), used when there is no mosaic.
    public static func rows(name: String, target: Target, mosaic: MosaicSpec?, centre moved: Equatorial? = nil,
                            rig: Rig) -> [Row] {
        let center = mosaic?.centre(for: target) ?? moved ?? Equatorial(ra: target.raDeg, dec: target.decDeg)
        guard let spec = mosaic, spec.panels > 1 else { return [Row(name: name, position: center)] }
        return Mosaic.shootingOrder(Mosaic.panels(spec, rig: rig, center: center), center: center).enumerated().map { i, p in
            Row(name: "\(name) panel \(i + 1)", position: p.center)
        }
    }
}
