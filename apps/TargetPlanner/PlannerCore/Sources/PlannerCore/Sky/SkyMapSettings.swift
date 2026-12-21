import Foundation

/// The map's saved state (Application Support/skymap.json): last camera and switches. Kept out of
/// PlannerSettings so a pan never re-ranks the target list (settings changes re-score). Every field is optional
/// on read, so older and newer files load.
public struct SkyMapSettings: Sendable, Equatable, Codable {
    public var camera: SkyCamera = .start
    public var showStars = true
    /// Line switches (Phase C). Hydrogen-alpha and oxygen on: HOO, the default palette.
    public var showHydrogen = true
    public var showOxygen = true
    public var showSulfur = false
    /// Brightness, the overall slider for every line, 0…1 (EmissionDisplay.stretch).
    public var brightness = EmissionDisplay.defaultBrightness
    /// Palette (2026-12-20 framework): HOO by default. A file from before palettes gets the one its switches gave.
    public var palette = EmissionPalette.hoo
    /// Each line's own slider, 0…1, the same law as Brightness; one set for every palette.
    public var hydrogenLevel = EmissionDisplay.defaultLevel
    public var oxygenLevel = EmissionDisplay.defaultLevel
    public var sulfurLevel = EmissionDisplay.defaultLevel
    /// The detail download card's answer.
    public var detailDownload = DetailChoice.notAsked
    /// Pack downloads on cellular (off: Wi-Fi only). On-demand tiles use any connection.
    public var cellularPacks = false
    /// Order-6 tiles from the survey when zoomed in past the packs.
    public var surveyDetail = true
    /// Dot clip (SpikeClip) on those order-6 tiles: faint star residuals the survey left in. The packs are clipped
    /// when they are built, so this only changes the finest zoom.
    public var removeStarSpecks = true
    /// Larger sulfur and oxygen specks (bright-star residues) toned down at the finest zoom (SpeckTone).
    public var toneDownSpecks = true
    /// On-demand tile cache cap, megabytes.
    public var cacheCapMB = TileCache.defaultCapMB
    /// Ground below the horizon, the horizon line, your horizon profile and the cardinal points.
    public var showGround = true
    public var showMeridian = true
    public var showAltAzGrid = false
    public var showEquatorialGrid = true
    /// Bumped when the defaults change in a way that should reach a saved map once (2: facing north with the
    /// equatorial grid, Jake 2026-12-18; 3: star specks removed, 2026-12-20).
    public var version = SkyMapSettings.currentVersion
    public static let currentVersion = 3
    /// Targets on the map (Phase D): which set, the kinds "All" draws, constellation figures and bright star names.
    public var targetSet = MapTargetSet.tonightsBest
    public var targetKinds = MapOverlay.defaultKinds
    public var showConstellations = true
    public var showStarNames = true
    /// Photo and dust under the emission (Phase E): a colour survey with its opacity, Planck dust with its opacity,
    /// and Lynds dark nebula outlines, drawn while either is on.
    public var photo = PhotoLayer.none
    public var photoOpacity = ImageDisplay.defaultPhotoOpacity
    public var showDust = false
    public var dustOpacity = ImageDisplay.defaultDustOpacity
    public var dustSurvey = DustLayer.planck
    public var darkNebulaOutlines = true
    /// The Moon at the map's time (Phase G).
    public var showMoon = true
    /// Settings, Diagnostics, Map alignment: tile borders and numbers, frame time, tile counts.
    public var alignmentDiagnostics = false

    /// notAsked: the map offers the download once the whole sky is in. accepted: orders 3–4 everywhere, order 5 by
    /// region as you zoom in. everything: order 5 everywhere too (for dark sites without a signal). declined: Not now.
    public enum DetailChoice: String, Sendable, Codable {
        case notAsked, accepted, everything, declined

        public var downloads: Bool { self == .accepted || self == .everything }
    }

    public init() {}

    /// Dark nebula outlines show with the photo or the dust, where the dark patches are.
    public var showsDarkNebulae: Bool { darkNebulaOutlines && (photo != .none || showDust) }

    /// A line's own slider.
    public func level(_ line: EmissionLine) -> Double {
        switch line {
        case .hydrogen: hydrogenLevel
        case .oxygen: oxygenLevel
        case .sulfur: sulfurLevel
        }
    }

    public mutating func setLevel(_ line: EmissionLine, _ value: Double) {
        let v = value.isFinite ? min(1, max(0, value)) : EmissionDisplay.defaultLevel
        switch line {
        case .hydrogen: hydrogenLevel = v
        case .oxygen: oxygenLevel = v
        case .sulfur: sulfurLevel = v
        }
    }

    /// Picking a palette switches on every line it uses and off the rest (HOO: sulfur off), so one tap always gives
    /// the palette's full picture. Sliders stay where they are.
    public mutating func pick(_ palette: EmissionPalette) {
        self.palette = palette
        lines = palette.lines
    }

    /// True when Brightness or a line slider is off the middle (the Reset brightness button shows).
    public var levelsMoved: Bool {
        brightness != EmissionDisplay.defaultBrightness || EmissionLine.allCases.contains { level($0) != EmissionDisplay.defaultLevel }
    }

    /// Reset brightness: Brightness and the three line sliders back to the middle.
    public mutating func resetLevels() {
        brightness = EmissionDisplay.defaultBrightness
        for line in EmissionLine.allCases { setLevel(line, EmissionDisplay.defaultLevel) }
    }

    /// Every line's own slider, for the renderer.
    public var levels: [EmissionLine: Double] {
        Dictionary(uniqueKeysWithValues: EmissionLine.allCases.map { ($0, level($0)) })
    }

    /// What the shader is told for the palette and the switches.
    public var mix: EmissionMix { EmissionMixing.mix(palette, on: lines) }

    public var lines: Set<EmissionLine> {
        get {
            var s = Set<EmissionLine>()
            if showHydrogen { s.insert(.hydrogen) }
            if showOxygen { s.insert(.oxygen) }
            if showSulfur { s.insert(.sulfur) }
            return s
        }
        set {
            showHydrogen = newValue.contains(.hydrogen)
            showOxygen = newValue.contains(.oxygen)
            showSulfur = newValue.contains(.sulfur)
        }
    }

    enum CodingKeys: String, CodingKey {
        case camera, showStars, showGround, showMeridian, showAltAzGrid, showEquatorialGrid, alignmentDiagnostics, version
        case showHydrogen, showOxygen, showSulfur, brightness, palette, hydrogenLevel, oxygenLevel, sulfurLevel, detailDownload, cellularPacks, surveyDetail, cacheCapMB, removeStarSpecks, toneDownSpecks
        case targetSet, targetKinds, showConstellations, showStarNames
        case photo, photoOpacity, showDust, dustOpacity, darkNebulaOutlines, dustSurvey, showMoon
        case showEmission   // Phase B's single emission switch; read only
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SkyMapSettings()
        camera = (try? c.decodeIfPresent(SkyCamera.self, forKey: .camera)) ?? d.camera
        showStars = (try? c.decodeIfPresent(Bool.self, forKey: .showStars)) ?? d.showStars
        showHydrogen = (try? c.decodeIfPresent(Bool.self, forKey: .showHydrogen)) ?? d.showHydrogen
        showOxygen = (try? c.decodeIfPresent(Bool.self, forKey: .showOxygen)) ?? d.showOxygen
        showSulfur = (try? c.decodeIfPresent(Bool.self, forKey: .showSulfur)) ?? d.showSulfur
        // A Phase B file with emission switched off keeps it off: every line off.
        if (try? c.decodeIfPresent(Bool.self, forKey: .showEmission)) == false, c.contains(.showHydrogen) == false {
            lines = []
        }
        let b = (try? c.decodeIfPresent(Double.self, forKey: .brightness)) ?? d.brightness
        brightness = b.isFinite ? min(1, max(0, b)) : d.brightness
        // No palette saved (or one this build does not know): the one the switches gave before palettes.
        let paletteName = (try? c.decodeIfPresent(String.self, forKey: .palette)) ?? nil
        palette = paletteName.flatMap(EmissionPalette.init(rawValue:)) ?? EmissionPalette.derived(sulfurOn: showSulfur)
        hydrogenLevel = Self.unit((try? c.decodeIfPresent(Double.self, forKey: .hydrogenLevel)) ?? nil, d.hydrogenLevel)
        oxygenLevel = Self.unit((try? c.decodeIfPresent(Double.self, forKey: .oxygenLevel)) ?? nil, d.oxygenLevel)
        sulfurLevel = Self.unit((try? c.decodeIfPresent(Double.self, forKey: .sulfurLevel)) ?? nil, d.sulfurLevel)
        detailDownload = (try? c.decodeIfPresent(DetailChoice.self, forKey: .detailDownload)) ?? d.detailDownload
        cellularPacks = (try? c.decodeIfPresent(Bool.self, forKey: .cellularPacks)) ?? d.cellularPacks
        surveyDetail = (try? c.decodeIfPresent(Bool.self, forKey: .surveyDetail)) ?? d.surveyDetail
        removeStarSpecks = (try? c.decodeIfPresent(Bool.self, forKey: .removeStarSpecks)) ?? d.removeStarSpecks
        toneDownSpecks = (try? c.decodeIfPresent(Bool.self, forKey: .toneDownSpecks)) ?? d.toneDownSpecks
        let cap = (try? c.decodeIfPresent(Int.self, forKey: .cacheCapMB)) ?? d.cacheCapMB
        cacheCapMB = cap > 0 ? cap : d.cacheCapMB
        showGround = (try? c.decodeIfPresent(Bool.self, forKey: .showGround)) ?? d.showGround
        showMeridian = (try? c.decodeIfPresent(Bool.self, forKey: .showMeridian)) ?? d.showMeridian
        showAltAzGrid = (try? c.decodeIfPresent(Bool.self, forKey: .showAltAzGrid)) ?? d.showAltAzGrid
        showEquatorialGrid = (try? c.decodeIfPresent(Bool.self, forKey: .showEquatorialGrid)) ?? d.showEquatorialGrid
        targetSet = (try? c.decodeIfPresent(MapTargetSet.self, forKey: .targetSet)) ?? d.targetSet
        // Kinds by name, so a kind this build does not know is skipped rather than failing the file.
        if let names = try? c.decodeIfPresent([String].self, forKey: .targetKinds) {
            targetKinds = Set(names.compactMap(TargetKind.init(rawValue:)))
        }
        showConstellations = (try? c.decodeIfPresent(Bool.self, forKey: .showConstellations)) ?? d.showConstellations
        showStarNames = (try? c.decodeIfPresent(Bool.self, forKey: .showStarNames)) ?? d.showStarNames
        photo = (try? c.decodeIfPresent(PhotoLayer.self, forKey: .photo)) ?? d.photo
        photoOpacity = Self.unit((try? c.decodeIfPresent(Double.self, forKey: .photoOpacity)) ?? nil, d.photoOpacity)
        showDust = (try? c.decodeIfPresent(Bool.self, forKey: .showDust)) ?? d.showDust
        dustOpacity = Self.unit((try? c.decodeIfPresent(Double.self, forKey: .dustOpacity)) ?? nil, d.dustOpacity)
        darkNebulaOutlines = (try? c.decodeIfPresent(Bool.self, forKey: .darkNebulaOutlines)) ?? d.darkNebulaOutlines
        dustSurvey = (try? c.decodeIfPresent(DustLayer.self, forKey: .dustSurvey)) ?? d.dustSurvey
        showMoon = (try? c.decodeIfPresent(Bool.self, forKey: .showMoon)) ?? d.showMoon
        alignmentDiagnostics = (try? c.decodeIfPresent(Bool.self, forKey: .alignmentDiagnostics))
            ?? d.alignmentDiagnostics
        // An older file gets the new opening view and grid once; its other switches stay.
        let saved = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        if saved < 2 {
            camera = d.camera
            showEquatorialGrid = d.showEquatorialGrid
        }
        // The speck clip arrives switched on once, whatever an older file says.
        if saved < 3 { removeStarSpecks = d.removeStarSpecks }
        version = Self.currentVersion
        // A camera saved with a bad value, or from before the horizon mode (no mode), falls back to the start view.
        if !camera.longitude.isFinite || !camera.latitude.isFinite || !(camera.degreesPerPoint > 0) { camera = d.camera }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(camera, forKey: .camera)
        try c.encode(showStars, forKey: .showStars)
        try c.encode(showGround, forKey: .showGround)
        try c.encode(showMeridian, forKey: .showMeridian)
        try c.encode(showAltAzGrid, forKey: .showAltAzGrid)
        try c.encode(showEquatorialGrid, forKey: .showEquatorialGrid)
        try c.encode(alignmentDiagnostics, forKey: .alignmentDiagnostics)
        try c.encode(version, forKey: .version)
        try c.encode(showHydrogen, forKey: .showHydrogen)
        try c.encode(showOxygen, forKey: .showOxygen)
        try c.encode(showSulfur, forKey: .showSulfur)
        try c.encode(brightness, forKey: .brightness)
        try c.encode(palette, forKey: .palette)
        try c.encode(hydrogenLevel, forKey: .hydrogenLevel)
        try c.encode(oxygenLevel, forKey: .oxygenLevel)
        try c.encode(sulfurLevel, forKey: .sulfurLevel)
        try c.encode(detailDownload, forKey: .detailDownload)
        try c.encode(cellularPacks, forKey: .cellularPacks)
        try c.encode(surveyDetail, forKey: .surveyDetail)
        try c.encode(removeStarSpecks, forKey: .removeStarSpecks)
        try c.encode(toneDownSpecks, forKey: .toneDownSpecks)
        try c.encode(cacheCapMB, forKey: .cacheCapMB)
        try c.encode(targetSet, forKey: .targetSet)
        try c.encode(targetKinds.map(\.rawValue).sorted(), forKey: .targetKinds)
        try c.encode(showConstellations, forKey: .showConstellations)
        try c.encode(showStarNames, forKey: .showStarNames)
        try c.encode(photo, forKey: .photo)
        try c.encode(photoOpacity, forKey: .photoOpacity)
        try c.encode(showDust, forKey: .showDust)
        try c.encode(dustOpacity, forKey: .dustOpacity)
        try c.encode(darkNebulaOutlines, forKey: .darkNebulaOutlines)
        try c.encode(dustSurvey, forKey: .dustSurvey)
        try c.encode(showMoon, forKey: .showMoon)
    }

    /// A saved 0…1 value, or the default when missing or not a number.
    private static func unit(_ v: Double?, _ fallback: Double) -> Double {
        guard let v, v.isFinite else { return fallback }
        return min(1, max(0, v))
    }

    public static func load(from url: URL) -> SkyMapSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(SkyMapSettings.self, from: data) else { return SkyMapSettings() }
        return s
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: url, options: .atomic)
    }
}
