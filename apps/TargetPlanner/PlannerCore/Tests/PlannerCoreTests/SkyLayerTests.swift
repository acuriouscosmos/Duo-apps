import Foundation
import Testing
@testable import PlannerCore

/// Sky map Phase E: the photo and dust surveys (paths, coverage, frames), tile choice for 256-pixel and galactic
/// tiles, the dust stretch, the Phase E settings and dark nebula outlines.
@Suite struct SkyLayerTests {
    @Test func surveyPathsAndCacheNames() {
        let key = TileKey(.dss2, order: 3, pixel: 123)
        #expect(ImageSurvey.dss2.url(key).absoluteString == "https://alasky.cds.unistra.fr/DSS/DSSColor/Norder3/Dir0/Npix123.jpg")
        #expect(ImageSurvey.dss2.url(key, host: 1).absoluteString.hasPrefix("https://alaskybis.cds.unistra.fr/DSS/DSSColor/"))
        let deep = TileKey(.panSTARRS, order: 8, pixel: 512_345)
        #expect(ImageSurvey.panSTARRS.url(deep).absoluteString
                == "https://alasky.cds.unistra.fr/Pan-STARRS/DR1/color-z-zg-g/Norder8/Dir510000/Npix512345.jpg")
        #expect(ImageSurvey.planckDust.cacheName(TileKey(.dust, order: 2, pixel: 7)) == "dust-o2-7.jpg")
        // The emission survey's order-6 names stay distinct in the shared cache.
        #expect(SurveyTiles.cacheName(.hydrogen, pixel: 7) != ImageSurvey.dss2.cacheName(TileKey(.dss2, order: 6, pixel: 7)))
        #expect(PhotoLayer.allCases.map(\.survey?.layer) == [nil, .dss2, .panSTARRS, .nsnsColour])
        let nsns = TileKey(.nsnsColour, order: 5, pixel: 10_123)
        #expect(ImageSurvey.nsnsColour.url(nsns).absoluteString
                == "https://www.simg.de/nebulae3/dr0_2/rgb8/Norder5/Dir10000/Npix10123.png")
        #expect(ImageSurvey.nsnsColour.cacheName(nsns) == "nsnsColour-o5-10123.png")
        #expect(!ImageSurvey.nsnsColour.covers(HiPS.locate(SkyFrames.vector(ra: 80, dec: -60), order: 5).tile))
        #expect(DustLayer.allCases.map(\.survey.layer) == [.dust, .akari])
        #expect(ImageSurvey.akariDust.url(TileKey(.akari, order: 5, pixel: 42)).absoluteString
                == "https://alasky.cds.unistra.fr/AKARI-FIS/ColorLSN60/Norder5/Dir0/Npix42.jpg")
        // Every layer's cache names differ for the same tile.
        let names = Set([ImageSurvey.dss2, .panSTARRS, .planckDust, .akariDust, .nsnsColour]
            .map { $0.cacheName(TileKey($0.layer, order: 2, pixel: 9)) })
        #expect(names.count == 5)
    }

    @Test func dustIsTheWholeSkyAtOrdersOneAndTwo() {
        #expect(ImageSurvey.planckDust.maxOrder == 3)
        let all = ImageSurvey.planckDust.wholeSky(upTo: 2)
        #expect(all.count == 48 + 192)
        #expect(Set(all).count == all.count)
        #expect(all.allSatisfy { $0.layer == .dust && (1...2).contains($0.order) })
    }

    @Test func panSTARRSSkipsTilesSouthOfItsLimit() {
        let s = ImageSurvey.panSTARRS
        let north = HiPS.locate(SkyFrames.vector(ra: 10.68, dec: 41.27), order: 5, layer: .panSTARRS).tile
        let south = HiPS.locate(SkyFrames.vector(ra: 80, dec: -70), order: 5, layer: .panSTARRS).tile
        let edge = HiPS.locate(SkyFrames.vector(ra: 80, dec: -29.9), order: 5, layer: .panSTARRS).tile
        #expect(s.covers(north))
        #expect(!s.covers(south))
        #expect(s.covers(edge))
        #expect(ImageSurvey.dss2.covers(south))
    }

    @Test func smallerTilesGoOneOrderDeeper() {
        let size = SIMD2<Double>(466, 678)
        for field in [60.0, 20, 5, 1] {
            let v = SkyCamera(ra: 83.8, dec: -5.4, degreesPerPoint: field / size.x).view(size: size)
            let o9 = TileSelector.order(for: v, devicePixelsPerPoint: 3, maxOrder: 20)
            let o8 = TileSelector.order(for: v, devicePixelsPerPoint: 3, maxOrder: 20, tileBits: 8)
            #expect(o8 == o9 + 1 || (o9 == TileSelector.minimumOrder && o8 == o9))
            // Planck stops at order 3.
            #expect(TileSelector.order(for: v, devicePixelsPerPoint: 3, maxOrder: ImageSurvey.planckDust.maxOrder,
                                       tileBits: 8) <= 3)
        }
    }

    @Test func galacticTilesAreChosenInTheirOwnFrame() {
        // The galactic centre lands where astropy puts it.
        let gc = SkyFrames.equatorial(SkyFrames.galacticToJ2000 * SkyVector(1, 0, 0))
        #expect(abs(gc.ra - 266.405) < 0.01 && abs(gc.dec + 28.936) < 0.01)
        // A 5° view on l = 10°, b = 5° (inside a tile, off the HEALPix face corners): its galactic tile is drawn.
        let size = SIMD2<Double>(466, 678)
        let lb = SkyVector(AstroMath.cosd(5) * AstroMath.cosd(10), AstroMath.cosd(5) * AstroMath.sind(10), AstroMath.sind(5))
        let eq = SkyFrames.equatorial(SkyFrames.galacticToJ2000 * lb)
        let v = SkyCamera(ra: eq.ra, dec: eq.dec, degreesPerPoint: 5 / size.x).view(size: size)
        let dust = ImageSurvey.planckDust
        let keys = TileSelector.visible(v, order: 2, layer: .dust, toLayer: dust.toSurvey)
        let own = TileKey(.dust, order: 2, pixel: HEALPix.pixel(of: lb, order: 2))
        #expect(keys.contains(own))
        #expect(keys.count <= 4)
        #expect(keys.allSatisfy { $0.layer == .dust })
        // Each chosen tile, carried back to J2000, reaches the view.
        for k in keys {
            let cap = HEALPix.cap(pixel: k.pixel, order: k.order)
            #expect(SkyFrames.angle(dust.toJ2000 * cap.centre, v.centre) * AstroMath.d2r <= cap.radius + v.cone.radius + 1e-9)
        }
        // Picked in J2000 instead, the same view asks for other tiles.
        #expect(Set(TileSelector.visible(v, order: 2).map(\.pixel)) != Set(keys.map(\.pixel)))
    }

    @Test func dustStretchAndOpacity() {
        let s = ImageDisplay.dust
        #expect(ImageDisplay.dustValue(SIMD3(repeating: 0)) == 0)
        #expect(ImageDisplay.dustValue(SIMD3(repeating: s.black)) == 0)
        #expect(ImageDisplay.dustValue(SIMD3(repeating: 1)) == 1)
        var last = -1.0
        for i in 0...20 {
            let x = Double(i) / 20
            let d = ImageDisplay.dustValue(SIMD3(repeating: x))
            #expect(d >= last)
            last = d
        }
        // Faint cirrus lifted: a quarter of the way up the stretch shows at more than a quarter.
        let quarter = s.black + (s.white - s.black) / 4
        #expect(ImageDisplay.dustValue(SIMD3(repeating: quarter)) > 0.3)
        let half = ImageDisplay.dustColour(SIMD3(repeating: 1), opacity: 0.5)
        #expect(half.alpha == 0.5)
        #expect(half.rgb == ImageDisplay.dustTint * 0.5)
        #expect(ImageDisplay.dustColour(SIMD3(repeating: 1), opacity: 0).alpha == 0)
        // AKARI's grey floor stays dark: its median over the Polaris Flare (0.13) shows faintly, Taurus (0.3) clearly.
        let akari = ImageDisplay.stretch(.akari)
        #expect(ImageDisplay.dustValue(SIMD3(repeating: 0.1), stretch: akari) == 0)
        #expect(ImageDisplay.dustValue(SIMD3(repeating: 0.13), stretch: akari) < 0.1)
        #expect(ImageDisplay.dustValue(SIMD3(repeating: 0.3), stretch: akari) > 0.3)
    }

    @Test func phaseESettingsFileLoads() throws {
        // A Phase D file gets the Phase E defaults: no photo, no dust, outlines on for when they are.
        let d = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-d.json"))
        #expect(d.photo == .none && !d.showDust && d.darkNebulaOutlines)
        #expect(d.photoOpacity == ImageDisplay.defaultPhotoOpacity && d.dustOpacity == ImageDisplay.defaultDustOpacity)
        #expect(!d.showsDarkNebulae)
        let e = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-e.json"))
        #expect(e.photo == .panSTARRS)
        #expect(e.photoOpacity == 1)     // 1.7 in the file, clamped
        #expect(e.showDust && e.dustOpacity == 0.3)
        #expect(!e.darkNebulaOutlines && !e.showsDarkNebulae)
        #expect(e.dustSurvey == .akari)
        #expect(d.dustSurvey == .planck)
        let again = try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(e))
        #expect(again == e)
        // An unknown photo name falls back to none; the rest of the file still loads.
        let odd = Data(#"{"photo": "hubble", "showDust": true, "dustOpacity": "x", "version": 2}"#.utf8)
        let o = try JSONDecoder().decode(SkyMapSettings.self, from: odd)
        #expect(o.photo == .none && o.showDust && o.dustOpacity == ImageDisplay.defaultDustOpacity)
        #expect(o.showsDarkNebulae)
        var p = SkyMapSettings()
        #expect(!p.showsDarkNebulae)
        p.photo = .dss2
        #expect(p.showsDarkNebulae)
    }

    @Test func darkNebulaeShowWithThePhotoOrDust() {
        let size = SIMD2<Double>(466, 678)
        let v = SkyCamera(ra: 68, dec: 26, degreesPerPoint: 10 / size.x).view(size: size)
        func t(_ id: String, maj: Double, kind: TargetKind) -> Target {
            Target(id: id, commonName: nil, kind: kind, raDeg: 68, decDeg: 26, majArcmin: maj, minArcmin: nil, paDeg: nil)
        }
        let big = t("LDN1495", maj: 90, kind: .dark)
        let small = t("LDN1", maj: 5, kind: .dark)
        let bright = t("big", maj: 80, kind: .emission)
        let index = MapTargetIndex([big, small, bright])
        #expect(MapOverlay.candidates(MapOverlay.Input(set: .off), index: index, view: v).isEmpty)
        let on = MapOverlay.Input(set: .off, darkNebulae: true)
        #expect(MapOverlay.candidates(on, index: index, view: v).map(\.target.id) == ["LDN1495"])
        // With "All" (dark kind off) the other kinds come first, the dark nebula once.
        let all = MapOverlay.Input(set: .all, darkNebulae: true)
        #expect(MapOverlay.candidates(all, index: index, view: v).map(\.target.id) == ["big", "LDN1495"])
        var withDark = all
        withDark.kinds.insert(.dark)
        #expect(MapOverlay.candidates(withDark, index: index, view: v).map(\.target.id) == ["LDN1495", "big"])
    }
}
