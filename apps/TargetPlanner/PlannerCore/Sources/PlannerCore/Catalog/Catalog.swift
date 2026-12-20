import Foundation
import SQLite3

public enum TargetKind: String, Sendable, Codable, CaseIterable {
    case galaxy, emission, reflection, dark, snr, pn
    case openCluster = "open_cluster"
    case globular
    case clusterNebula = "cluster_neb"

    public var label: String {
        switch self {
        case .galaxy: "Galaxy"
        case .emission: "Emission nebula"
        case .reflection: "Reflection nebula"
        case .dark: "Dark nebula"
        case .snr: "Supernova remnant"
        case .pn: "Planetary nebula"
        case .openCluster: "Open cluster"
        case .globular: "Globular cluster"
        case .clusterNebula: "Cluster with nebula"
        }
    }

    public var isCluster: Bool { self == .openCluster || self == .globular }
}

/// One catalog object (targets.sqlite, built by tools/catalog/build_catalog.py).
public struct Target: Sendable, Identifiable, Hashable {
    public let id: String
    public let aliases: [String]
    public let commonName: String?
    public let otherNames: [String]
    public let kind: TargetKind
    public let raDeg: Double            // J2000
    public let decDeg: Double
    public let majArcmin: Double
    public let minArcmin: Double
    public let paDeg: Double?
    public let vmag: Double?
    public let bmag: Double?
    public let sbV: Double?
    public let haR: Double?
    public let oiiiRatio: Double?
    public let siiRatio: Double?
    public let brightClass: Int?
    public let confidence: String?
    public let constellation: String?
    /// Measured line brightness from an all-sky survey, when the catalog build had one.
    public let survey: SurveyEmission?
    /// Also a reflection nebula: it carries a broadband surface brightness (sbV) beside its line values
    /// (audit B10; Jake, 2026-12-17: a target may carry both).
    public let hasContinuum: Bool
    /// Where the position angle came from: nil for a catalog value, "survey fit" when the catalog had none and the
    /// outline fitted to the survey's Hα gave it (audit D1).
    public let paSource: String?
    /// The outline fitted to the survey's Hα, when the catalog build made one (targets of 10′ or more).
    public let fittedOutline: FittedOutline?
    /// Planck dust measured inside the outline, for dark and reflection nebulae (audit D5).
    public let dust: DustMeasure?

    public init(id: String, aliases: [String] = [], commonName: String? = nil, otherNames: [String] = [],
                kind: TargetKind, raDeg: Double, decDeg: Double, majArcmin: Double, minArcmin: Double? = nil,
                paDeg: Double? = nil, vmag: Double? = nil, bmag: Double? = nil, sbV: Double? = nil, haR: Double? = nil,
                oiiiRatio: Double? = nil, siiRatio: Double? = nil, brightClass: Int? = nil, confidence: String? = nil,
                constellation: String? = nil, survey: SurveyEmission? = nil, hasContinuum: Bool = false,
                paSource: String? = nil, fittedOutline: FittedOutline? = nil, dust: DustMeasure? = nil) {
        self.id = id
        self.aliases = aliases
        self.commonName = commonName
        self.otherNames = otherNames
        self.kind = kind
        self.raDeg = raDeg
        self.decDeg = decDeg
        self.majArcmin = majArcmin
        self.minArcmin = minArcmin ?? majArcmin
        self.paDeg = paDeg
        self.vmag = vmag
        self.bmag = bmag
        self.sbV = sbV
        self.haR = haR
        self.oiiiRatio = oiiiRatio
        self.siiRatio = siiRatio
        self.brightClass = brightClass
        self.confidence = confidence
        self.constellation = constellation
        self.survey = survey
        self.hasContinuum = hasContinuum
        self.paSource = paSource
        self.fittedOutline = fittedOutline
        self.dust = dust
    }

    /// The framing angle is the survey fit's, not a catalog's.
    public var isAngleFromSurvey: Bool { paSource == "survey fit" && paDeg != nil }

    /// "NGC6888" → "NGC 6888"; Messier, Sh2 and short prefixes stay as they are.
    public var displayName: String { Self.display(id) }

    public static func display(_ id: String) -> String {
        for prefix in ["NGC", "IC", "LBN", "LDN", "vdB", "Abell", "Mel", "Cr"] where id.hasPrefix(prefix) {
            let rest = id.dropFirst(prefix.count)
            if let first = rest.first, first.isNumber { return "\(prefix) \(rest)" }
        }
        return id
    }

    /// What the integration model needs. Emission kinds use line intensities; the rest use μV (a measured dark
    /// nebula's comes from its dust, audit D5). Targets with no brightness data are treated as faint (μV 24).
    public var signal: TargetSignal {
        if let ha = haR {
            return TargetSignal(haR: ha, oiiiRatio: oiiiRatio ?? 0, siiRatio: siiRatio ?? 0)
        }
        return TargetSignal(muV: rankingMuV ?? 24)
    }

    /// The brightness is a type default, not a catalog value or a measurement (a dark nebula with measured dust is
    /// not one, audit D5).
    public var isBrightnessEstimate: Bool { confidence == "default" && !isRankedOnDust }

    /// Hα comes from the survey measurement (confidence "measured", set by the catalog build).
    public var isSurveyMeasured: Bool { confidence == "measured" }
    /// A remnant from Green's catalogue with no optical catalog entry (id like "G73.9+0.9"). Its survey values
    /// are the excess over a ring around the outline, not the plain mean.
    public var isRadioRemnant: Bool {
        kind == .snr && id.wholeMatch(of: /G\d+\.\d[+-]\d+\.\d/) != nil
    }

    /// All names, for search.
    public var searchNames: [String] {
        [id, displayName] + aliases + [commonName].compactMap { $0 } + otherNames
    }
}

public enum CatalogError: Error, CustomStringConvertible {
    case open(String)
    case query(String)

    public var description: String {
        switch self {
        case .open(let m): "Couldn't open the catalog: \(m)"
        case .query(let m): "Catalog query failed: \(m)"
        }
    }
}

/// The bundled read-only catalog, loaded into memory (about 15,000 rows, a few MB).
public struct Catalog: Sendable {
    public let targets: [Target]
    public let attribution: String?
    /// Sorted brightness values for the percentile, built once here (audit B20).
    public let brightnessIndex: BrightnessIndex

    public init(targets: [Target], attribution: String? = nil) {
        self.targets = targets
        self.attribution = attribution
        brightnessIndex = BrightnessIndex(targets)
    }

    /// Reads every row whose declination is at least `minDec`.
    public init(url: URL, minDec: Double = -90) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw CatalogError.open(url.lastPathComponent)
        }
        defer { sqlite3_close(db) }
        // Columns after the fixed 19 are optional, so older catalog files still load (each build adds some).
        let have = Self.columns(db, table: "target")
        let optional = Self.optionalColumns.filter(have.contains)
        let at = Dictionary(uniqueKeysWithValues: optional.enumerated().map { ($1, Int32(19 + $0)) })
        let sql = """
        SELECT id, aliases, common_name, other_names, kind, ra_deg, dec_deg, maj_arcmin, min_arcmin, pa_deg,
               vmag, bmag, sb_v, ha_R, oiii_ratio, sii_ratio, bright_class, confidence, constellation\
        \(optional.isEmpty ? "" : ", " + optional.joined(separator: ", "))
        FROM target WHERE dec_deg >= ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw CatalogError.query(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, minDec)

        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: c)
        }
        func real(_ i: Int32) -> Double? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i)
        }
        func list(_ i: Int32) -> [String] {
            (text(i) ?? "").split(separator: "|").map(String.init)
        }

        func number(_ name: String) -> Double? { at[name].flatMap { real($0) } }
        func string(_ name: String) -> String? { at[name].flatMap { text($0) } }

        func survey() -> SurveyEmission? {
            guard let source = string("survey_source").flatMap(SurveyEmission.Source.init(rawValue:)) else { return nil }
            return SurveyEmission(source: source, haR: number("survey_ha_R"), oiiiR: number("survey_oiii_R"),
                                  siiR: number("survey_sii_R"), haSNR: number("survey_ha_snr"),
                                  oiiiSNR: number("survey_oiii_snr"), siiSNR: number("survey_sii_snr"),
                                  haFill: number("survey_ha_fill"), catalogHaR: number("catalog_ha_R"),
                                  haMedianR: number("survey_ha_median"),
                                  haBackgroundR: number("survey_ha_bg"), oiiiBackgroundR: number("survey_oiii_bg"),
                                  siiBackgroundR: number("survey_sii_bg"), haP90R: number("survey_ha_p90"),
                                  oiiiMedianR: number("survey_oiii_median"), siiMedianR: number("survey_sii_median"),
                                  siiP90R: number("survey_sii_p90"))
        }
        func fitted() -> FittedOutline? {
            guard let quality = string("fit_quality").flatMap(FittedOutline.Quality.init(rawValue:)),
                  let maj = number("fit_maj_arcmin") else { return nil }
            return FittedOutline(majArcmin: maj, minArcmin: number("fit_min_arcmin") ?? maj, paDeg: number("fit_pa_deg"),
                                 quality: quality)
        }
        func dust() -> DustMeasure? {
            guard let fir = number("dust_857"), let av = number("dust_av") else { return nil }
            return DustMeasure(farInfrared: fir, farInfraredBackground: number("dust_857_bg"),
                               farInfraredP90: number("dust_857_p90"), extinction: av,
                               extinctionBackground: number("dust_av_bg"), extinctionP90: number("dust_av_p90"))
        }

        var rows: [Target] = []
        rows.reserveCapacity(16_000)
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = text(0), let kind = text(4).flatMap(TargetKind.init(rawValue:)),
                  let ra = real(5), let dec = real(6), let maj = real(7) else { continue }
            rows.append(Target(id: id, aliases: list(1), commonName: text(2), otherNames: list(3), kind: kind,
                               raDeg: ra, decDeg: dec, majArcmin: maj, minArcmin: real(8), paDeg: real(9),
                               vmag: real(10), bmag: real(11), sbV: real(12), haR: real(13), oiiiRatio: real(14),
                               siiRatio: real(15), brightClass: real(16).map { Int($0) }, confidence: text(17),
                               constellation: text(18), survey: survey(), hasContinuum: (number("continuum") ?? 0) > 0,
                               paSource: string("pa_source"), fittedOutline: fitted(), dust: dust()))
        }

        var attribution: String?
        var meta: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = 'attribution'", -1, &meta, nil) == SQLITE_OK,
           let meta {
            if sqlite3_step(meta) == SQLITE_ROW, let c = sqlite3_column_text(meta, 0) { attribution = String(cString: c) }
            sqlite3_finalize(meta)
        }
        self.init(targets: rows, attribution: attribution)
    }

    public func target(id: String) -> Target? { targets.first { $0.id == id } }

    /// Optional catalog columns, read by name when the file has them.
    static let optionalColumns = [
        "survey_source", "survey_ha_R", "survey_oiii_R", "survey_sii_R", "survey_ha_snr", "survey_oiii_snr",
        "survey_sii_snr", "survey_ha_fill", "catalog_ha_R", "survey_ha_median",
        // Audit package 2 (D2, D1, B10).
        "survey_ha_bg", "survey_oiii_bg", "survey_sii_bg", "survey_ha_p90", "survey_oiii_median", "survey_sii_median",
        "pa_source", "continuum", "fit_maj_arcmin", "fit_min_arcmin", "fit_pa_deg", "fit_quality",
        // Audit D5 (2026-12-19): Planck dust in dark and reflection outlines.
        "dust_857", "dust_857_bg", "dust_857_p90", "dust_av", "dust_av_bg", "dust_av_p90",
        // Sulfur options A (2026-12-20): the brightest tenth of sulfur.
        "survey_sii_p90",
    ]

    /// Column names of a table, so older catalog files without the survey columns still load.
    static func columns(_ db: OpaquePointer, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 1) { out.insert(String(cString: c)) }
        }
        return out
    }

    /// Case- and space-insensitive match on every name.
    public func search(_ query: String, in list: [Target]? = nil) -> [Target] {
        let q = Self.fold(query)
        guard !q.isEmpty else { return list ?? targets }
        return (list ?? targets).filter { t in t.searchNames.contains { Self.fold($0).contains(q) } }
    }

    public static func fold(_ s: String) -> String {
        s.lowercased().filter { !$0.isWhitespace && $0 != "-" }
    }
}

/// An outline fitted to the survey's hydrogen-alpha (audit D1). Stored for every fitted target; only a good
/// fit's angle is used, and only where the catalogs gave none.
public struct FittedOutline: Sendable, Hashable {
    public enum Quality: String, Sendable { case good, poor }
    public let majArcmin: Double
    public let minArcmin: Double
    public let paDeg: Double?
    public let quality: Quality

    public init(majArcmin: Double, minArcmin: Double, paDeg: Double?, quality: Quality) {
        self.majArcmin = majArcmin
        self.minArcmin = minArcmin
        self.paDeg = paDeg
        self.quality = quality
    }
}
