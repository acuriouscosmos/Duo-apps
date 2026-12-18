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

    public init(id: String, aliases: [String] = [], commonName: String? = nil, otherNames: [String] = [],
                kind: TargetKind, raDeg: Double, decDeg: Double, majArcmin: Double, minArcmin: Double? = nil,
                paDeg: Double? = nil, vmag: Double? = nil, bmag: Double? = nil, sbV: Double? = nil, haR: Double? = nil,
                oiiiRatio: Double? = nil, siiRatio: Double? = nil, brightClass: Int? = nil, confidence: String? = nil,
                constellation: String? = nil, survey: SurveyEmission? = nil) {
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
    }

    /// "NGC6888" → "NGC 6888"; Messier, Sh2 and short prefixes stay as they are.
    public var displayName: String { Self.display(id) }

    public static func display(_ id: String) -> String {
        for prefix in ["NGC", "IC", "LBN", "LDN", "vdB", "Abell", "Mel", "Cr"] where id.hasPrefix(prefix) {
            let rest = id.dropFirst(prefix.count)
            if let first = rest.first, first.isNumber { return "\(prefix) \(rest)" }
        }
        return id
    }

    /// What the integration model needs. Emission kinds use line intensities; the rest use μV.
    /// Targets with no brightness data are treated as faint (μV 24, low confidence).
    public var signal: TargetSignal {
        if let ha = haR {
            return TargetSignal(haR: ha, oiiiRatio: oiiiRatio ?? 0, siiRatio: siiRatio ?? 0)
        }
        return TargetSignal(muV: sbV ?? 24)
    }

    /// The brightness is a type default, not a catalog value.
    public var isBrightnessEstimate: Bool { confidence == "default" }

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
        let surveyColumns = ["survey_source", "survey_ha_R", "survey_oiii_R", "survey_sii_R", "survey_ha_snr",
                             "survey_oiii_snr", "survey_sii_snr", "survey_ha_fill", "catalog_ha_R", "survey_ha_median"]
        let hasSurvey = Self.columns(db, table: "target").contains("survey_ha_median")
        let sql = """
        SELECT id, aliases, common_name, other_names, kind, ra_deg, dec_deg, maj_arcmin, min_arcmin, pa_deg,
               vmag, bmag, sb_v, ha_R, oiii_ratio, sii_ratio, bright_class, confidence, constellation\
        \(hasSurvey ? ", " + surveyColumns.joined(separator: ", ") : "")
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

        func survey() -> SurveyEmission? {
            guard let source = text(19).flatMap(SurveyEmission.Source.init(rawValue:)) else { return nil }
            return SurveyEmission(source: source, haR: real(20), oiiiR: real(21), siiR: real(22), haSNR: real(23),
                                  oiiiSNR: real(24), siiSNR: real(25), haFill: real(26), catalogHaR: real(27),
                                  haMedianR: real(28))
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
                               constellation: text(18), survey: hasSurvey ? survey() : nil))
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
