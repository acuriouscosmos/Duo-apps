import Foundation

/// Where a target's SII/Hα ratio came from (spec, Target brightness inputs: first match wins).
public enum RatioSource: String, Codable, Sendable {
    case measured, survey, literature, typeDefault

    public var label: String {
        switch self {
        case .measured: "your measurement"
        case .survey: "the Northern Sky Narrowband Survey"
        case .literature: "published value"
        case .typeDefault: "estimate for this type"
        }
    }
}

/// SII/Hα ratios: the user's own measurement, then the survey measurement (when both lines are measured
/// well enough), then a published value, then a value by class (Jake, 2026-12-17: survey before literature).
public enum SIIRatio {
    /// Wolf-Rayet shells (class default 0.3).
    static let wolfRayetShells: Set<String> = ["NGC6888", "NGC2359", "Sh2-308", "NGC3199", "NGC6164"]

    /// By class: bright HII (Sharpless 3, LBN 1–2, i.e. Hα ≥ 300 R) 0.1, faint or diffuse HII 0.25,
    /// Wolf-Rayet shells 0.3, supernova remnants 0.7, planetary nebulae 0.1.
    public static func typeDefault(_ t: Target) -> Double {
        if wolfRayetShells.contains(t.id) || t.aliases.contains(where: wolfRayetShells.contains) { return 0.3 }
        switch t.kind {
        case .snr: return 0.7
        case .pn: return 0.1
        default: return (t.haR ?? 0) >= 300 ? 0.1 : 0.25
        }
    }

    /// The ratio and its source. `measured` holds the user's values by target id.
    public static func resolve(_ t: Target, measured: [String: Double] = [:]) -> (ratio: Double, source: RatioSource) {
        if let m = measured[t.id] { return (m, .measured) }
        if let s = t.survey?.siiRatio { return (s, .survey) }
        if let lit = SIILiterature.value(for: t) { return (lit.ratio, .literature) }
        return (typeDefault(t), .typeDefault)
    }
}

/// Which calibration factor applies: one per rig and filter family.
public struct CalibrationFamily: Hashable, Codable, Sendable {
    public var rigID: String
    public var narrowband: Bool

    public init(rigID: String, narrowband: Bool) {
        self.rigID = rigID
        self.narrowband = narrowband
    }

    public var label: String { "\(rigID), \(narrowband ? "narrowband (D1, D2)" : "broadband (L-Quad)")" }
}

/// One finished project the user logged (spec, Calibration).
public struct CalibrationEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var date: Date
    public var targetID: String
    public var targetName: String
    public var rigID: String
    public var filter: ImagingFilter
    public var hours: Double
    public var level: ResultLevel
    /// The model's hours for the same target, rig, filter and level under the reference sky
    /// (site zenith, no Moon, clear), worked out when the entry was saved.
    public var modelHours: Double

    public init(id: UUID = UUID(), date: Date, targetID: String, targetName: String, rigID: String,
                filter: ImagingFilter, hours: Double, level: ResultLevel, modelHours: Double) {
        self.id = id
        self.date = date
        self.targetID = targetID
        self.targetName = targetName
        self.rigID = rigID
        self.filter = filter
        self.hours = hours
        self.level = level
        self.modelHours = modelHours
    }

    public var family: CalibrationFamily { CalibrationFamily(rigID: rigID, narrowband: filter.isNarrowband) }
    public var ratio: Double { hours / modelHours }
}

public enum Calibration {
    /// Entries a family needs before its factor applies and the "uncalibrated" label goes.
    public static let minimumEntries = 3

    public struct Fit: Sendable, Equatable {
        /// Geometric mean of actual / model hours.
        public var k: Double
        public var count: Int
        /// Geometric standard deviation (1 = every entry agrees; 1.5 = typically off by ×/÷ 1.5).
        public var spread: Double
        public var isCalibrated: Bool { count >= Calibration.minimumEntries }
    }

    public static func fit(_ entries: [CalibrationEntry], family: CalibrationFamily) -> Fit? {
        let logs = entries.filter { $0.family == family && $0.modelHours > 0 && $0.hours > 0 }.map { log($0.ratio) }
        guard !logs.isEmpty else { return nil }
        let mean = logs.reduce(0, +) / Double(logs.count)
        let variance = logs.count > 1
            ? logs.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(logs.count - 1) : 0
        return Fit(k: exp(mean), count: logs.count, spread: exp(variance.squareRoot()))
    }

    /// k for every family with enough entries.
    public static func factors(_ entries: [CalibrationEntry]) -> [CalibrationFamily: Double] {
        var out: [CalibrationFamily: Double] = [:]
        for family in Set(entries.map(\.family)) {
            if let f = fit(entries, family: family), f.isCalibrated { out[family] = f.k }
        }
        return out
    }
}

/// Everything besides the sky that changes an estimate: overhead, measured ratios, calibration.
public struct EstimateOptions: Sendable, Equatable {
    /// Fraction of the time on target that ends up in the stack (spec 0.85 × 0.90).
    public var framesKept: Double
    public var measuredSII: [String: Double]
    public var calibration: [CalibrationFamily: Double]
    /// Rigs with mosaics turned on (spec, Rigs: Mosaics off by default). Their oversized targets are
    /// scored on the suggested mosaic's fill, with hours for every panel.
    public var mosaicRigIDs: Set<String>
    /// Filters in the wheel; estimates and the ranking use only these (nil: all).
    public var filters: Set<ImagingFilter>?

    public init(framesKept: Double = SNRModel.defaultFramesKept, measuredSII: [String: Double] = [:],
                calibration: [CalibrationFamily: Double] = [:], mosaicRigIDs: Set<String> = [],
                filters: Set<ImagingFilter>? = nil) {
        self.filters = filters
        self.framesKept = framesKept
        self.measuredSII = measuredSII
        self.calibration = calibration
        self.mosaicRigIDs = mosaicRigIDs
    }

    public func kCal(rigID: String, filter: ImagingFilter) -> Double {
        calibration[CalibrationFamily(rigID: rigID, narrowband: filter.isNarrowband)] ?? 1
    }

    public func isCalibrated(rigID: String, filter: ImagingFilter) -> Bool {
        calibration[CalibrationFamily(rigID: rigID, narrowband: filter.isNarrowband)] != nil
    }
}

extension Target {
    /// The model's input with the SII ratio resolved (measured, published, then by class).
    public func signal(options: EstimateOptions) -> TargetSignal {
        guard let ha = haR else { return signal }
        return TargetSignal(haR: ha, oiiiRatio: oiiiRatio ?? 0, siiRatio: SIIRatio.resolve(self, measured: options.measuredSII).ratio)
    }

    /// Kinds whose rows list hours for every filter (spec, Row display).
    public var showsFilterHours: Bool { haR != nil && (kind == .emission || kind == .snr || kind == .pn || kind == .clusterNebula) }
}

extension SNRModel {
    /// Hours for every filter that passes the target's light, at one level, with the options applied.
    public static func hoursByFilter(level: ResultLevel, rig: Rig, target: Target, skyMu: Double,
                                     signalTransmission: Double = 1, options: EstimateOptions) -> [ImagingFilter: Double] {
        let signal = target.signal(options: options)
        var out: [ImagingFilter: Double] = [:]
        for f in candidateFilters(emission: signal.isEmission, available: options.filters) {
            if let h = hours(level: level, rig: rig, filter: f, majorArcmin: target.majArcmin, signal: signal,
                             skyMu: skyMu, signalTransmission: signalTransmission,
                             kCal: options.kCal(rigID: rig.id, filter: f), framesKept: options.framesKept) {
                out[f] = h
            }
        }
        return out
    }

    /// Display order: D1, D2, UV/IR cut, IR pass, L-Quad.
    public static let displayOrder: [ImagingFilter] = [.d1, .d2, .uvIRCut, .irPass, .lQuad]
}
