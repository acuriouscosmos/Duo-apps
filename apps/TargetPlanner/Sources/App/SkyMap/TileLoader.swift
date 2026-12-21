import CoreGraphics
import Foundation
import ImageIO
import Metal
import PlannerCore

/// A decoded tile on the GPU: one 512 × 512 r8 texture array, a slice per emission line. Textures never change
/// after creation, so handing one to the main actor is safe; this wrapper is the feature's one unchecked crossing.
nonisolated final class TileTexture: @unchecked Sendable {
    let key: TileKey
    let texture: MTLTexture

    init(key: TileKey, texture: MTLTexture) {
        self.key = key
        self.texture = texture
    }
}

/// The Metal device, shared with the loader actor (MTLDevice is thread-safe).
nonisolated struct MetalDevice: @unchecked Sendable {
    let device: MTLDevice
}

/// One pack file to open: its path and, for a region pack, its order-1 pixel.
nonisolated struct PackRef: Sendable, Equatable {
    let url: URL
    let region: Int64?
}

/// What a tile request came to.
nonisolated enum TileLoad: Sendable {
    case texture(TileTexture)
    /// Drawn, but some of its AKARI gaps wait for Planck tiles that could not be fetched: load it again later.
    case provisional(TileTexture)
    /// No data for this tile (not in the pack, or not on the survey): remembered.
    case missing
    /// Network trouble (order 6 only): try again later.
    case failed
}

/// What the dot clip needs for an order-6 survey tile: the survey's rayleighs per code, the pack curve, the tile
/// orientation (for the guard mask) and the guard list.
nonisolated struct SurveyClip: Sendable {
    let lut: SurveyLUT
    let curve: EmissionCurve
    let orientation: TileOrientation
    let `guard`: ClipGuard?
}

/// What speck toning needs for a tile: the pack curve, the tile orientation (for the guard mask) and the guard list.
nonisolated struct SpeckJob: Sendable {
    let curve: EmissionCurve
    let orientation: TileOrientation
    let `guard`: ClipGuard?
}

/// Reads, decodes and uploads tiles off the main actor: pack or survey → ImageIO → texture. Owns the pack readers.
actor TileLoader {
    private let device: MetalDevice
    private var base: [(orders: Set<Int>, url: URL, reader: TilePackReader)] = []
    private var regions: [Int64: [(orders: Set<Int>, url: URL, reader: TilePackReader)]] = [:]
    private let fetcher = SurveyTileFetcher()
    private var cacheWrites: Int64 = 0
    /// Decoded Planck order-3 tiles (RGBA, 256 × 256) for the AKARI gap fill, newest last.
    private var planckTiles: [Int64: [UInt8]] = [:]
    private var planckOrder: [Int64] = []
    private static let planckKept = 24

    init(device: MetalDevice) {
        self.device = device
    }

    /// Makes the open packs exactly `refs`: keeps readers already open, opens new ones, closes the rest.
    func setPacks(_ refs: [PackRef]) {
        let wanted = Set(refs.map(\.url))
        base.removeAll { !wanted.contains($0.url) }
        for r in regions.keys { regions[r]?.removeAll { !wanted.contains($0.url) } }
        let open = Set(base.map(\.url) + regions.values.flatMap { $0.map(\.url) })
        for ref in refs where !open.contains(ref.url) {
            guard let reader = try? TilePackReader(url: ref.url) else { continue }
            let entry = (orders: Set(reader.orders()), url: ref.url, reader: reader)
            if let r = ref.region { regions[r, default: []].append(entry) } else { base.append(entry) }
        }
    }

    /// A pack tile (orders 0–5). With `tone`, the larger sulfur and oxygen specks are toned down (PlannerCore
    /// SpeckTone) in a detached task, so the loader stays free meanwhile.
    func load(_ key: TileKey, tone: SpeckJob? = nil) async -> TileLoad {
        let candidates = key.order < 3 ? base : (regions[key.ancestor(at: 1).pixel] ?? [])
        guard let entry = candidates.first(where: { $0.orders.contains(key.order) }),
              let data = entry.reader.tile(order: key.order, pixel: key.pixel) else { return .missing }
        if let tone {
            let w = HiPS.tileWidth
            guard let grey = Self.grey(data, width: w, height: 3 * w) else { return .missing }
            let lines = tone.curve.lines.compactMap(EmissionLine.init(packKey:))
            guard lines.count == 3 else { return .missing }
            let planes: [[UInt8]] = await Task.detached(priority: .userInitiated) {
                let mask = tone.guard?.mask(for: key, orientation: tone.orientation)
                return (0..<3).map { i in
                    let plane = Array(grey[(i * w * w)..<((i + 1) * w * w)])
                    return SpeckTone.codes(plane, line: lines[i], curve: tone.curve, guarded: mask, width: w)
                }
            }.value
            guard let tex = Self.texture(planes: planes, key: key, device: device.device) else { return .missing }
            return .texture(tex)
        }
        guard let tex = Self.texture(from: data, key: key, device: device.device) else { return .missing }
        return .texture(tex)
    }

    /// An order-6 tile from the survey: three 8-bit PNGs (one per line) through the lookup tables onto the pack
    /// curve, one slice each in `lines` order. A line the survey lacks stays "no data". With `clip`, each line goes
    /// through the dot clip (PlannerCore SurveyTileClip) in a detached task, so the loader stays free meanwhile.
    func loadSurvey(_ key: TileKey, lines: [EmissionLine], remap: [EmissionLine: [UInt8]], clip: SurveyClip?,
                    tone: SpeckJob? = nil, cacheCap: Int64) async -> TileLoad {
        let f = fetcher, pixel = key.pixel
        async let a = f.fetch(lines[0], pixel: pixel)
        async let b = f.fetch(lines[1], pixel: pixel)
        async let c = f.fetch(lines[2], pixel: pixel)
        let results = await [a, b, c]
        if results.contains(where: { if case .failed = $0 { true } else { false } }) { return .failed }
        let w = HiPS.tileWidth
        var greys: [[UInt8]?] = []
        for (i, r) in results.enumerated() {
            guard case .data(let data, let fetched) = r else {
                greys.append(nil)
                continue
            }
            // Only bytes written to the cache count toward the next trim, not reads from it (code audit C17).
            if fetched { cacheWrites += Int64(data.count) }
            guard let grey = Self.grey(data, width: w, height: w), remap[lines[i]] != nil else {
                greys.append(nil)
                continue
            }
            greys.append(grey)
        }
        let any = greys.contains { $0 != nil }
        let planes: [[UInt8]] = await Task.detached(priority: .userInitiated) { [greys] in
            let mask = (clip?.guard ?? tone?.guard)?.mask(for: key, orientation: clip?.orientation ?? tone?.orientation ?? .pack)
            return greys.enumerated().map { i, grey -> [UInt8] in
                guard let grey, let table = remap[lines[i]] else { return [UInt8](repeating: 0, count: w * w) }
                var codes = grey.map { table[Int($0)] }
                if let clip, let rayleigh = clip.lut.rayleigh[lines[i].packKey] {
                    codes = SurveyTileClip.codes(grey, line: lines[i], rayleigh: rayleigh, remap: table,
                                                 curve: clip.curve, guarded: mask, width: w)
                }
                if let tone, SpeckTone.applies(order: key.order, line: lines[i]) {
                    codes = SpeckTone.codes(codes, line: lines[i], curve: tone.curve, guarded: mask, width: w)
                }
                return codes
            }
        }.value
        guard any, let tex = Self.texture(planes: planes, key: key, device: device.device) else { return .missing }
        // Trim the cache now and then (every 20 MB fetched).
        if cacheWrites > 20 << 20 {
            cacheWrites = 0
            SurveyTileFetcher.trim(cap: cacheCap)
        }
        return .texture(tex)
    }

    /// A photo or dust tile (Phase E): the survey's JPEG from the cache or the network, decoded to RGBA.
    func loadImage(_ key: TileKey, survey: ImageSurvey, cacheCap: Int64) async -> TileLoad {
        switch await fetcher.fetch(survey, key: key) {
        case .missing: return .missing
        case .failed: return .failed
        case .data(let data, let fetched):
            if fetched { cacheWrites += Int64(data.count) }
            if cacheWrites > 20 << 20 {
                cacheWrites = 0
                SurveyTileFetcher.trim(cap: cacheCap)
            }
            if survey.layer == .akari { return await loadAKARI(data, key: key, survey: survey) }
            guard let tex = Self.colourTexture(data, width: survey.tileWidth, key: key, device: device.device) else {
                return .missing
            }
            return .texture(tex)
        }
    }

    /// An AKARI tile with its no-data strips filled from Planck (PlannerCore DustGapFill) before upload. A tile with
    /// nothing to repair uploads as it is; the cached file stays AKARI's own. The scan, the Planck lookup and the
    /// fill run in detached tasks, so the loader stays free meanwhile.
    private func loadAKARI(_ data: Data, key: TileKey, survey: ImageSurvey) async -> TileLoad {
        let w = survey.tileWidth, bits = survey.tileBits, orientation = survey.orientation
        guard let rgba = Self.rgba(data, width: w) else { return .missing }
        let prepared: (DustGapFill.Plan, DustGapFill.PlanckLookup?)? = await Task.detached(priority: .userInitiated) {
            guard let plan = DustGapFill.plan(rgba, width: w) else { return nil }
            let lookup = plan.hasGaps
                ? DustGapFill.planckLookup(plan, key: key, tileBits: bits, orientation: orientation) : nil
            return (plan, lookup)
        }.value
        guard let prepared else {
            guard let tex = Self.texture(rgba: rgba, width: w, key: key, device: device.device) else { return .missing }
            return .texture(tex)
        }
        let (plan, lookup) = prepared
        var tiles: [Int64: [UInt8]] = [:]
        var retry = false
        for t in lookup?.neededTiles ?? [] {
            switch await planckTile(t) {
            case .data(let tile): tiles[t] = tile
            case .failed: retry = true
            case .missing: break
            }
        }
        let width = DustGapFill.planckPixelWidth(order: key.order, tileBits: bits)
        let filled: [UInt8] = await Task.detached(priority: .userInitiated) { [tiles] in
            var out = rgba
            DustGapFill.fill(&out, plan: plan, planck: lookup?.brightness(from: tiles), planckPixelWidth: width)
            return out
        }.value
        guard let tex = Self.texture(rgba: filled, width: w, key: key, device: device.device) else { return .missing }
        return retry ? .provisional(tex) : .texture(tex)
    }

    nonisolated private enum PlanckTile {
        case data([UInt8])
        case missing
        case failed
    }

    /// A Planck order-3 tile for the gap fill: memory, then the disk cache (shared with the Planck layer), then CDS.
    private func planckTile(_ pixel: Int64) async -> PlanckTile {
        if let t = planckTiles[pixel] {
            planckOrder.removeAll { $0 == pixel }
            planckOrder.append(pixel)
            return .data(t)
        }
        let survey = ImageSurvey.planckDust
        switch await fetcher.fetch(survey, key: TileKey(survey.layer, order: DustGapFill.planckOrder, pixel: pixel)) {
        case .missing: return .missing
        case .failed: return .failed
        case .data(let data, let fetched):
            if fetched { cacheWrites += Int64(data.count) }
            guard let rgba = Self.rgba(data, width: survey.tileWidth) else { return .missing }
            planckTiles[pixel] = rgba
            planckOrder.removeAll { $0 == pixel }
            planckOrder.append(pixel)
            while planckOrder.count > Self.planckKept { planckTiles[planckOrder.removeFirst()] = nil }
            return .data(rgba)
        }
    }

    /// Fetches tiles into the disk cache only (dust on first use), four at a time; tiles already cached are skipped.
    func prefetch(_ keys: [TileKey], survey: ImageSurvey) async {
        let f = fetcher
        var start = 0
        while start < keys.count {
            let batch = keys[start..<min(start + 4, keys.count)]
            await withTaskGroup(of: Void.self) { group in
                for k in batch { group.addTask { _ = await f.fetch(survey, key: k) } }
            }
            start += 4
        }
    }

    /// A colour tile (JPEG or PNG) as an rgba8 texture.
    nonisolated static func colourTexture(_ data: Data, width w: Int, key: TileKey, device: MTLDevice) -> TileTexture? {
        guard let buf = rgba(data, width: w) else { return nil }
        return texture(rgba: buf, width: w, key: key, device: device)
    }

    /// RGBA bytes of a colour tile (JPEG or PNG), drawn into an sRGB context (the file's own tones), row 0 at the
    /// top as in the file.
    nonisolated static func rgba(_ data: Data, width w: Int) -> [UInt8]? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              img.width == w, img.height == w,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        // Starts black: a PNG's transparent pixels (outside a survey's footprint) stay dark sky.
        var buf = [UInt8](repeating: 0, count: w * w * 4)
        let drawn: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: w, bitsPerComponent: 8, bytesPerRow: 4 * w,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: w))
            return true
        }
        return drawn ? buf : nil
    }

    /// An rgba8 texture from RGBA bytes (width × width).
    nonisolated static func texture(rgba buf: [UInt8], width w: Int, key: TileKey, device: MTLDevice) -> TileTexture? {
        guard buf.count == w * w * 4 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: w, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        buf.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, w, w), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: 4 * w)
        }
        return TileTexture(key: key, texture: tex)
    }

    /// 8-bit grey bytes of an image, row by row (raw when ImageIO gives grey; else drawn in grey).
    nonisolated static func grey(_ data: Data, width w: Int, height h: Int) -> [UInt8]? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              img.width == w, img.height == h else { return nil }
        if img.bitsPerComponent == 8, img.bitsPerPixel == 8, img.colorSpace?.model == .monochrome,
           let cf = img.dataProvider?.data, let p = CFDataGetBytePtr(cf) {
            let row = img.bytesPerRow
            var out = [UInt8](repeating: 0, count: w * h)
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h { (dst.baseAddress! + y * w).update(from: p + y * row, count: w) }
            }
            return out
        }
        var buf = [UInt8](repeating: 0, count: w * h)
        let space = img.colorSpace?.model == .monochrome ? img.colorSpace! : CGColorSpaceCreateDeviceGray()
        let drawn: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? buf : nil
    }

    /// A three-slice r8 texture array from three 512 × 512 planes.
    nonisolated static func texture(planes: [[UInt8]], key: TileKey, device: MTLDevice) -> TileTexture? {
        let w = HiPS.tileWidth
        guard planes.count == 3, let tex = makeArray(device) else { return nil }
        let region = MTLRegionMake2D(0, 0, w, w)
        for (slice, plane) in planes.enumerated() {
            plane.withUnsafeBytes { raw in
                tex.replace(region: region, mipmapLevel: 0, slice: slice, withBytes: raw.baseAddress!,
                            bytesPerRow: w, bytesPerImage: w * w)
            }
        }
        return TileTexture(key: key, texture: tex)
    }

    nonisolated static func makeArray(_ device: MTLDevice) -> MTLTexture? {
        let w = HiPS.tileWidth
        let desc = MTLTextureDescriptor()
        desc.textureType = .type2DArray
        desc.pixelFormat = .r8Unorm
        desc.width = w
        desc.height = w
        desc.arrayLength = 3
        desc.usage = .shaderRead
        desc.storageMode = .shared
        return device.makeTexture(descriptor: desc)
    }

    /// Decodes a stacked 512 × 1536 greyscale tile straight into the three slices of a texture array.
    nonisolated static func texture(from data: Data, key: TileKey, device: MTLDevice) -> TileTexture? {
        let w = HiPS.tileWidth
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              img.width == w, img.height == 3 * w else { return nil }
        guard let tex = makeArray(device) else { return nil }
        let region = MTLRegionMake2D(0, 0, w, w)

        // Raw bytes when ImageIO hands back 8-bit grey (the measured case: exact to one code); otherwise draw
        // into a grey context of the image's own colour space so no tone conversion happens.
        if img.bitsPerComponent == 8, img.bitsPerPixel == 8, img.colorSpace?.model == .monochrome,
           let cf = img.dataProvider?.data, let p = CFDataGetBytePtr(cf) {
            let row = img.bytesPerRow
            for slice in 0..<3 {
                tex.replace(region: region, mipmapLevel: 0, slice: slice, withBytes: p + slice * w * row,
                            bytesPerRow: row, bytesPerImage: w * row)
            }
            return TileTexture(key: key, texture: tex)
        }
        var buf = [UInt8](repeating: 0, count: w * 3 * w)
        let space = img.colorSpace?.model == .monochrome ? img.colorSpace! : CGColorSpaceCreateDeviceGray()
        let drawn: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: 3 * w, bitsPerComponent: 8, bytesPerRow: w,
                                      space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: 3 * w))
            return true
        }
        guard drawn else { return nil }
        buf.withUnsafeBytes { raw in
            for slice in 0..<3 {
                tex.replace(region: region, mipmapLevel: 0, slice: slice, withBytes: raw.baseAddress! + slice * w * w,
                            bytesPerRow: w, bytesPerImage: w * w)
            }
        }
        return TileTexture(key: key, texture: tex)
    }
}
