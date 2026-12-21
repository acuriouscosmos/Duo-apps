import Metal
import MetalKit
import PlannerCore
import UIKit

/// Uniform layouts shared with Shaders.metal (float4 only, so no padding rules differ).
struct FrameUniforms {
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var forward: SIMD4<Float>
    var scale: SIMD4<Float>
}

struct TileVertex {
    var position: SIMD4<Float>
    var uv: SIMD2<Float>
    var pad: SIMD2<Float> = .zero
}

struct EmissionUniforms {
    var knee: SIMD4<Float>
    var asinhTop: SIMD4<Float>
    var baseSpan: SIMD4<Float>
    var black: SIMD4<Float>
    var white: SIMD4<Float>
    var soft: SIMD4<Float>
    var colour0: SIMD4<Float>
    var colour1: SIMD4<Float>
    var colour2: SIMD4<Float>
    var mode: SIMD4<Float>
}

/// Photo and dust passes (Shaders.metal `ImageUniforms`).
struct ImageUniforms {
    var params: SIMD4<Float>
    var tint: SIMD4<Float>
    var weights: SIMD4<Float>
}

/// Orientation overlay (Shaders.metal `OverlayUniforms`).
struct OverlayUniforms {
    var viewToHorizon0: SIMD4<Float>
    var viewToHorizon1: SIMD4<Float>
    var viewToHorizon2: SIMD4<Float>
    var viewToJ20000: SIMD4<Float>
    var viewToJ20001: SIMD4<Float>
    var viewToJ20002: SIMD4<Float>
    var screen: SIMD4<Float>
    var steps: SIMD4<Float>
    var flags: SIMD4<Float>
}

struct StarVertex {
    var position: SIMD4<Float>
    var colour: SIMD4<Float>
}

/// What one frame drew, for the alignment diagnostic.
struct MapFrameInfo: Equatable {
    var order = 0
    var tiles: [TileKey] = []
    var drawn = 0
    var fallback = 0
    var loading = 0
    /// Order-6 tiles drawn from the survey this frame.
    var survey = 0
    /// Photo and dust tiles drawn (Phase E), and their orders.
    var photo = 0
    var photoOrder = 0
    var dust = 0
    var milliseconds = 0.0
}

/// One per process: Metal device, pipelines, tile and mesh caches, the tile loader and the star buffer. Every map
/// view (and later the framing previews) shares it.
@MainActor
final class SkyMapEngine {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let tilePipeline: MTLRenderPipelineState
    private let photoPipeline: MTLRenderPipelineState
    private let dustPipeline: MTLRenderPipelineState
    private let starPipeline: MTLRenderPipelineState
    private let overlayPipeline: MTLRenderPipelineState
    private var horizonBuffer: MTLBuffer?
    private var horizonProfile: HorizonProfile?
    private let sampler: MTLSamplerState
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let starBuffer: MTLBuffer?
    private let stars: StarCatalog?
    let loader: TileLoader

    /// Mesh cells per tile edge (framework: a 16 × 16 mesh on the true HEALPix boundary).
    static let meshCells = 16
    /// Textures kept per layer (framework "Memory": emission 96, photo 64, dust 32); halved on a memory warning.
    private(set) var textureBudget = 96
    private var budgetScale = 1.0

    private var textures: [TileKey: TileTexture] = [:]
    private var lastUsed: [TileKey: UInt64] = [:]
    private var meshes: [TileKey: MTLBuffer] = [:]
    private var meshUsed: [TileKey: UInt64] = [:]
    private var pending: Set<TileKey> = []
    private var missing: Set<TileKey> = []
    /// Order-6 tiles that failed on the network, and when to try again.
    private var retryAfter: [TileKey: Date] = [:]
    /// AKARI tiles drawn before Planck could fill all their gaps (offline): loaded again after `retryAfter`.
    private var provisional: Set<TileKey> = []
    private var frameCounter: UInt64 = 0

    /// What the packs on the phone hold, by region.
    private(set) var coverage = PackCoverage.none
    var orientation: TileOrientation = .pack
    var curve: EmissionCurve = .nsns {
        didSet { if curve != oldValue { surveyRemap = surveyLUT.map(Self.remapTables(curve)) } }
    }
    /// Order 6 from the survey when zoomed in past the packs (Storage switch).
    var surveyEnabled = true
    /// The dot clip on order-6 survey tiles (Storage switch "Remove star specks", on by default; the v2 packs are
    /// clipped when built). A change drops the order-6 tiles so they load again the other way.
    var clipSpecks = true {
        didSet { if clipSpecks != oldValue { resetFine(from: SurveyTiles.order) } }
    }
    /// Larger sulfur and oxygen specks toned down at orders 5 and 6 (SpeckTone; Storage switch, on by default). A
    /// change drops those tiles so they load again the other way.
    var toneSpecks = true {
        didSet { if toneSpecks != oldValue { resetFine(from: SpeckTone.minimumOrder) } }
    }
    /// Small catalog objects the clip leaves alone; set once the catalog is in.
    var clipGuard: ClipGuard?
    /// Bumped when the finest tiles are dropped; a load started before is ignored when it arrives.
    private var fineGeneration = 0
    /// On-demand cache cap, bytes.
    var cacheCap: Int64 = Int64(TileCache.defaultCapMB) << 20
    /// Called when a tile arrives, so the paused view draws again.
    var onTileArrived: (() -> Void)?
    /// Called with true when order-6 tiles fail on the network, false when one arrives again.
    var onSurveyTrouble: ((Bool) -> Void)?
    /// The same for photo and dust tiles.
    var onImageTrouble: ((Bool) -> Void)?
    /// Photo or dust tiles asked for at once, per layer (the session allows four connections a host).
    static let imageInFlight = 6
    /// Order-6 tiles requested at once (three requests each; the session allows four connections a host).
    static let surveyInFlight = 4
    private let surveyLUT: SurveyLUT?
    private var surveyRemap: [EmissionLine: [UInt8]]?

    static let shared: SkyMapEngine? = SkyMapEngine()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue

        func pipeline(_ vertex: String, _ fragment: String, additive: Bool,
                      over: Bool = false, lighten: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            let c = d.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm
            if additive {
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add
                c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .one
            }
            if lighten {
                // Emission over the photo and dust: the brighter of the two, so an empty emission pixel leaves what is
                // below and a seam drawn twice does not brighten.
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .max
                c.alphaBlendOperation = .max
            }
            if over {
                // Premultiplied colour over what is drawn.
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add
                c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let tp = pipeline("tileVertex", "emissionFragment", additive: false, lighten: true),
              let pp = pipeline("tileVertex", "photoFragment", additive: false),
              let dp = pipeline("tileVertex", "dustFragment", additive: false, over: true),
              let sp = pipeline("starVertex", "starFragment", additive: true),
              let op = pipeline("overlayVertex", "overlayFragment", additive: false, over: true) else { return nil }
        tilePipeline = tp
        photoPipeline = pp
        dustPipeline = dp
        starPipeline = sp
        overlayPipeline = op

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: sd) else { return nil }
        self.sampler = sampler

        let n = Self.meshCells
        var idx: [UInt16] = []
        for j in 0..<n {
            for i in 0..<n {
                let a = UInt16(j * (n + 1) + i), b = a + 1, c = a + UInt16(n + 1), d = c + 1
                idx += [a, b, c, b, d, c]
            }
        }
        indexCount = idx.count
        guard let ib = device.makeBuffer(bytes: idx, length: idx.count * 2) else { return nil }
        indexBuffer = ib

        let cat = Bundle.main.url(forResource: "sky-stars", withExtension: "bin")
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? StarCatalog(data: $0) }
        stars = cat
        if let cat {
            let verts = cat.stars.map { s in
                let v = SkyFrames.vector(ra: Double(s.ra), dec: Double(s.dec))
                let c = Self.starColour(s.colourIndex)
                return StarVertex(position: SIMD4(Float(v.x), Float(v.y), Float(v.z), s.magnitude),
                                  colour: SIMD4(c.x, c.y, c.z, 1))
            }
            starBuffer = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<StarVertex>.stride)
        } else {
            starBuffer = nil
        }
        loader = TileLoader(device: MetalDevice(device: device))
        let lut = Bundle.main.url(forResource: "sky-survey-lut", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SurveyLUT.self, from: $0) }
        surveyLUT = lut
        surveyRemap = lut.map(Self.remapTables(.nsns))
    }

    /// Survey code → pack code, per line.
    static func remapTables(_ curve: EmissionCurve) -> (SurveyLUT) -> [EmissionLine: [UInt8]] {
        { lut in Dictionary(uniqueKeysWithValues: EmissionLine.allCases.map { ($0, lut.remap($0, to: curve)) }) }
    }

    /// Approximate star colour from B−V: blue-white, white, yellow, orange.
    static func starColour(_ bv: Float?) -> SIMD3<Float> {
        let stops: [(Float, SIMD3<Float>)] = [(-0.3, SIMD3(0.65, 0.75, 1)), (0.3, SIMD3(1, 1, 1)),
                                               (1.0, SIMD3(1, 0.88, 0.65)), (1.8, SIMD3(1, 0.7, 0.45))]
        let x = min(1.8, max(-0.3, bv ?? 0.6))
        for k in 1..<stops.count where x <= stops[k].0 {
            let (x0, c0) = stops[k - 1], (x1, c1) = stops[k]
            let t = (x - x0) / (x1 - x0)
            return c0 + (c1 - c0) * t
        }
        return stops.last!.1
    }

    // MARK: Packs and tiles

    /// Opens exactly these packs (readers already open stay open, so textures stay valid) and redraws.
    func setPacks(_ refs: [PackRef], coverage: PackCoverage) async {
        await loader.setPacks(refs)
        self.coverage = coverage
        missing = missing.filter { $0.layer != .emission || $0.order == SurveyTiles.order }
        onTileArrived?()
    }

    func memoryWarning() {
        budgetScale = max(0.25, budgetScale / 2)
        textureBudget = max(24, textureBudget / 2)
        for layer in SkyLayer.allCases { evict(layer, keep: []) }
        meshes.removeAll()
        meshUsed.removeAll()
    }

    /// Drops emission tiles at `order` and finer, and ignores loads of them already under way.
    private func resetFine(from order: Int) {
        fineGeneration += 1
        let fine = { (k: TileKey) in k.layer == .emission && k.order >= order }
        for k in textures.keys where fine(k) {
            textures[k] = nil
            lastUsed[k] = nil
        }
        // A load that started before this reset is ignored when it arrives (request, below), at every order the
        // speck toning touches. So those orders leave the waiting set here even when only order 6 is dropped;
        // otherwise an order-5 tile on its way stayed "waiting" for good and that patch of sky stayed coarse.
        let ignored = min(order, SpeckTone.minimumOrder)
        pending = pending.filter { !($0.layer == .emission && $0.order >= ignored) }
        missing = missing.filter { !fine($0) }
        retryAfter = retryAfter.filter { !fine($0.key) }
        onTileArrived?()
    }

    private var surveyPending: Int { pending.lazy.filter { $0.layer == .emission && $0.order == SurveyTiles.order }.count }

    private func budget(_ layer: SkyLayer) -> Int {
        switch layer {
        case .emission: textureBudget
        case .dss2, .panSTARRS, .nsnsColour: max(16, Int(64 * budgetScale))
        case .dust, .akari: max(8, Int(32 * budgetScale))
        }
    }

    /// Loads a tile: orders 0–5 from the packs, order 6 from the survey.
    private func request(_ key: TileKey) {
        guard !pending.contains(key), !missing.contains(key), textures[key] == nil else { return }
        let survey = key.order == SurveyTiles.order
        if survey {
            guard let remap = surveyRemap, surveyPending < Self.surveyInFlight else { return }
            if let t = retryAfter[key], t > Date() { return }
            pending.insert(key)
            let lines = curve.lines.compactMap(EmissionLine.init(packKey:))
            let cap = cacheCap
            let clip = clipSpecks ? surveyLUT.map { SurveyClip(lut: $0, curve: curve, orientation: orientation, guard: clipGuard) } : nil
            let tone = toneSpecks ? SpeckJob(curve: curve, orientation: orientation, guard: clipGuard) : nil
            let generation = fineGeneration
            Task { [weak self, loader] in
                let result = await loader.loadSurvey(key, lines: lines.count == 3 ? lines : [.hydrogen, .oxygen, .sulfur],
                                                     remap: remap, clip: clip, tone: tone, cacheCap: cap)
                guard let self, generation == self.fineGeneration else { return }
                self.arrived(key, result)
            }
        } else {
            pending.insert(key)
            let tone = toneSpecks && key.order >= SpeckTone.minimumOrder
                ? SpeckJob(curve: curve, orientation: orientation, guard: clipGuard) : nil
            let generation = fineGeneration
            Task { [weak self, loader] in
                let result = await loader.load(key, tone: tone)
                guard let self else { return }
                if key.order >= SpeckTone.minimumOrder, generation != self.fineGeneration { return }
                self.arrived(key, result)
            }
        }
    }

    /// Loads a photo or dust tile from its survey (disk cache first).
    private func requestImage(_ key: TileKey, survey: ImageSurvey) {
        guard !pending.contains(key), !missing.contains(key), textures[key] == nil || provisional.contains(key) else { return }
        guard pending.lazy.filter({ $0.layer == key.layer }).count < Self.imageInFlight else { return }
        if let t = retryAfter[key], t > Date() { return }
        pending.insert(key)
        let cap = cacheCap
        Task { [weak self, loader] in
            let result = await loader.loadImage(key, survey: survey, cacheCap: cap)
            self?.arrived(key, result)
        }
    }

    /// Fetches every dust tile into the disk cache once (framework: dust comes whole on first use, about 240 tiles).
    func prefetchDust() {
        let survey = ImageSurvey.planckDust
        Task { [loader] in await loader.prefetch(survey.wholeSky(upTo: 2), survey: survey) }
    }

    private func arrived(_ key: TileKey, _ result: TileLoad) {
        pending.remove(key)
        if key.layer != .emission {
            switch result {
            case .texture(let tex):
                textures[key] = tex
                lastUsed[key] = frameCounter
                retryAfter[key] = nil
                provisional.remove(key)
                onImageTrouble?(false)
            case .provisional(let tex):
                // Drawn with its gaps still open; the Planck tiles come on a later try.
                textures[key] = tex
                lastUsed[key] = frameCounter
                retryAfter[key] = Date().addingTimeInterval(20)
                provisional.insert(key)
            case .missing:
                missing.insert(key)
            case .failed:
                retryAfter[key] = Date().addingTimeInterval(20)
                onImageTrouble?(true)
            }
            onTileArrived?()
            return
        }
        switch result {
        case .texture(let tex), .provisional(let tex):
            textures[key] = tex
            lastUsed[key] = frameCounter
            if key.order == SurveyTiles.order {
                retryAfter[key] = nil
                onSurveyTrouble?(false)
            }
        case .missing:
            missing.insert(key)
        case .failed:
            retryAfter[key] = Date().addingTimeInterval(20)
            onSurveyTrouble?(true)
        }
        onTileArrived?()
    }

    private func evict(_ layer: SkyLayer, keep: Set<TileKey>) {
        let mine = textures.keys.filter { $0.layer == layer }
        let cap = budget(layer)
        guard mine.count > cap else { return }
        let victims = mine.filter { !keep.contains($0) }
            .sorted { (lastUsed[$0] ?? 0) < (lastUsed[$1] ?? 0) }
        for k in victims.prefix(mine.count - cap) {
            textures[k] = nil
            lastUsed[k] = nil
            provisional.remove(k)
        }
    }

    /// What to draw for `key`: the survey's own tile at order 6, else the deepest pack tile on the phone for its
    /// area, else the deepest loaded ancestor while those load. Requests what is missing, nearest first.
    private func source(for key: TileKey, info: inout MapFrameInfo) -> (TileTexture?, TextureRect) {
        // Order 6 from the survey, inside its footprint.
        if key.order == SurveyTiles.order, surveyEnabled, coverage.surveyCovers(key), !missing.contains(key) {
            if let t = textures[key] {
                info.survey += 1
                return (t, .whole)
            }
            request(key)
        }
        // The deepest pack order held for this area, stepping past tiles a pack lacks.
        var o = coverage.deepestOrder(for: key)
        while o >= 0, missing.contains(key.ancestor(at: o)) { o -= 1 }
        if o >= 0 {
            let src = key.ancestor(at: o)
            if let t = textures[src] {
                return (t, src == key ? .whole : HiPS.rect(of: key, in: src, orientation: orientation))
            }
            request(src)
        }
        if let fb = TileSelector.fallback(for: key, orientation: orientation, isLoaded: { textures[$0] != nil }) {
            info.fallback += 1
            return (textures[fb.tile], fb.rect)
        }
        // Nothing loaded above it yet: ask for its order-1 ancestor too, so the area fills fast.
        if key.order > 1 { request(key.ancestor(at: 1)) }
        return (nil, .whole)
    }

    /// The tile's 17 × 17 vertices on its true boundary: J2000 unit vectors and its own texture coordinates. A
    /// photo or dust tile is laid out in its survey's frame and orientation (Planck: galactic).
    private func mesh(_ key: TileKey) -> MTLBuffer? {
        let survey = Self.survey(for: key.layer)
        if let m = meshes[key] {
            meshUsed[key] = frameCounter
            return m
        }
        let n = Self.meshCells
        let (face, ix, iy) = HEALPix.faceXY(pixel: key.pixel, order: key.order)
        let ns = Double(HEALPix.nside(key.order))
        var verts: [TileVertex] = []
        verts.reserveCapacity((n + 1) * (n + 1))
        for j in 0...n {
            for i in 0...n {
                let x = Double(i) / Double(n), y = Double(j) / Double(n)
                var v = HEALPix.vector(face: face, x: (Double(ix) + x) / ns, y: (Double(iy) + y) / ns)
                if let survey, survey.frame != .equatorial { v = survey.toJ2000 * v }
                let uv = (survey?.orientation ?? orientation).texture(x: x, y: y)
                verts.append(TileVertex(position: SIMD4(Float(v.x), Float(v.y), Float(v.z), 0),
                                        uv: SIMD2(Float(uv.x), Float(uv.y))))
            }
        }
        guard let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<TileVertex>.stride) else {
            return nil
        }
        meshes[key] = buf
        meshUsed[key] = frameCounter
        if meshes.count > 400 {
            for k in meshes.keys.sorted(by: { (meshUsed[$0] ?? 0) < (meshUsed[$1] ?? 0) }).prefix(100) {
                meshes[k] = nil
                meshUsed[k] = nil
            }
        }
        return buf
    }

    static func survey(for layer: SkyLayer) -> ImageSurvey? {
        switch layer {
        case .emission: nil
        case .dss2: .dss2
        case .panSTARRS: .panSTARRS
        case .dust: .planckDust
        case .akari: .akariDust
        case .nsnsColour: .nsnsColour
        }
    }

    // MARK: Drawing

    struct Layers {
        var lines: Set<EmissionLine> = [.hydrogen, .oxygen]
        var photo: ImageSurvey?
        var photoOpacity = ImageDisplay.defaultPhotoOpacity
        var dust: DustLayer?
        var dustOpacity = ImageDisplay.defaultDustOpacity
        var brightness = EmissionDisplay.defaultBrightness
        var palette = EmissionPalette.hoo
        var levels: [EmissionLine: Double] = [:]
        var stars = true
        var ground = true
        var meridian = true
        var altAzGrid = false
        var equatorialGrid = false

        var anyOverlay: Bool { ground || meridian || altAzGrid || equatorialGrid }
    }

    /// Draws one frame into `view`'s drawable. Returns what was drawn.
    @discardableResult
    func draw(in view: MTKView, camera: SkyCamera, viewpoint: SkyViewpoint, horizon: HorizonProfile,
              layers: Layers) -> MapFrameInfo {
        let t0 = CACurrentMediaTime()
        frameCounter &+= 1
        var info = MapFrameInfo()
        let size = SIMD2(Double(view.bounds.width), Double(view.bounds.height))
        guard size.x > 1, size.y > 1, let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable, let cb = queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return info }
        let state = camera.clamped(size: size).view(size: size, viewpoint: viewpoint)
        let scale = Double(view.contentScaleFactor)
        let k = state.pointsPerRadian
        let m = state.matrix
        func f4(_ v: SkyVector) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
        var frame = FrameUniforms(right: f4(m.r0), up: f4(m.r1), forward: f4(m.r2),
                                  scale: SIMD4(Float(2 * k / size.x), Float(2 * k / size.y), Float(scale), 0))

        // Photo, then dust over it, then emission lightening both (framework "Passes").
        if let photo = layers.photo, layers.photoOpacity > 0.01 {
            var u = ImageUniforms(params: SIMD4(Float(layers.photoOpacity), 0, 0, 0), tint: .zero, weights: .zero)
            let (n, order) = drawImages(photo, pipeline: photoPipeline, uniforms: &u, state: state, scale: scale,
                                        frame: &frame, enc: enc)
            info.photo = n
            info.photoOrder = order
        }
        if let dust = layers.dust, layers.dustOpacity > 0.01 {
            let s = ImageDisplay.stretch(dust), t = ImageDisplay.dustTint, w = ImageDisplay.dustWeights
            var u = ImageUniforms(params: SIMD4(Float(layers.dustOpacity), Float(s.black), Float(s.white), Float(s.gamma)),
                                  tint: SIMD4(Float(t.x), Float(t.y), Float(t.z), 0),
                                  weights: SIMD4(Float(w.x), Float(w.y), Float(w.z), 0))
            info.dust = drawImages(dust.survey, pipeline: dustPipeline, uniforms: &u, state: state, scale: scale,
                                   frame: &frame, enc: enc).drawn
        }

        let packDeepest = coverage.deepestAnywhere
        if !layers.lines.isEmpty, packDeepest >= 0 {
            let maxOrder = surveyEnabled && surveyRemap != nil ? SurveyTiles.order : packDeepest
            let order = TileSelector.order(for: state, devicePixelsPerPoint: scale, maxOrder: maxOrder,
                                           minOrder: min(TileSelector.minimumOrder, packDeepest))
            let keys = TileSelector.visible(state, order: order)
            info.order = order
            info.tiles = keys
            var emission = emissionUniforms(layers)
            enc.setRenderPipelineState(tilePipeline)
            enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentBytes(&emission, length: MemoryLayout<EmissionUniforms>.stride, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            var used = Set<TileKey>()
            for key in keys {
                let (tex, rect) = source(for: key, info: &info)
                guard let tex, let mesh = mesh(key) else { continue }
                used.insert(tex.key)
                lastUsed[tex.key] = frameCounter
                var tu = SIMD4<Float>(Float(rect.offset.x), Float(rect.offset.y), Float(rect.scale), 0)
                enc.setVertexBuffer(mesh, offset: 0, index: 0)
                enc.setVertexBytes(&tu, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                enc.setFragmentTexture(tex.texture, index: 0)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                          indexBuffer: indexBuffer, indexBufferOffset: 0)
                info.drawn += 1
            }
            evict(.emission, keep: used)
        }

        if layers.stars, let starBuffer, let stars {
            let limit = StarCatalog.limitingMagnitude(fieldDegrees: camera.fieldWidth(size: size),
                                                      fileLimit: Double(stars.magnitudeLimit))
            let count = stars.count(toMagnitude: limit)
            var su = SIMD4<Float>(Float(limit), Float(scale), 1, 0)
            enc.setRenderPipelineState(starPipeline)
            enc.setVertexBuffer(starBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setVertexBytes(&su, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
            if count > 0 { enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count) }
        }

        if layers.anyOverlay, let hb = horizonBuffer(for: horizon) {
            let vt = m.transposed                     // view → J2000
            let vh = viewpoint.toHorizon * vt         // view → horizon
            let dpp = state.degreesPerPoint
            let angleStep = Float(SkyGrid.step(degreesPerPoint: dpp, from: SkyGrid.angleSteps) * .pi / 180)
            let hourStep = Float(SkyGrid.step(degreesPerPoint: dpp, from: SkyGrid.hourSteps) * .pi / 180)
            var ou = OverlayUniforms(
                viewToHorizon0: f4(vh.r0), viewToHorizon1: f4(vh.r1), viewToHorizon2: f4(vh.r2),
                viewToJ20000: f4(vt.r0), viewToJ20001: f4(vt.r1), viewToJ20002: f4(vt.r2),
                screen: SIMD4(Float(size.x), Float(size.y), Float(k), Float(scale)),
                steps: SIMD4(angleStep, angleStep, angleStep, hourStep),
                flags: SIMD4(layers.ground ? 1 : 0, layers.meridian ? 1 : 0, layers.altAzGrid ? 1 : 0,
                             layers.equatorialGrid ? 1 : 0))
            enc.setRenderPipelineState(overlayPipeline)
            enc.setFragmentBytes(&ou, length: MemoryLayout<OverlayUniforms>.stride, index: 0)
            enc.setFragmentBuffer(hb, offset: 0, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        enc.endEncoding()
        // presentsWithTransaction: present in the same main-thread pass as the SwiftUI overlay.
        cb.commit()
        cb.waitUntilScheduled()
        drawable.present()
        info.loading = pending.count
        info.milliseconds = (CACurrentMediaTime() - t0) * 1000
        return info
    }

    /// One photo or dust pass: tiles at the survey's order for this view, chosen in its own frame; each draws its own
    /// texture or its deepest loaded ancestor while it loads. Returns tiles drawn and the order.
    private func drawImages(_ survey: ImageSurvey, pipeline: MTLRenderPipelineState, uniforms: inout ImageUniforms,
                            state: ViewState, scale: Double, frame: inout FrameUniforms,
                            enc: MTLRenderCommandEncoder) -> (drawn: Int, order: Int) {
        let order = TileSelector.order(for: state, devicePixelsPerPoint: scale, maxOrder: survey.maxOrder,
                                       minOrder: survey.minOrder, tileBits: survey.tileBits)
        let keys = TileSelector.visible(state, order: order, layer: survey.layer, toLayer: survey.toSurvey,
                                        covered: survey.covers)
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<ImageUniforms>.stride, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)
        var used = Set<TileKey>()
        var drawn = 0
        for key in keys {
            var tex: TileTexture?
            var rect = TextureRect.whole
            if let t = textures[key] {
                tex = t
                if provisional.contains(key) { requestImage(key, survey: survey) }
            } else {
                requestImage(key, survey: survey)
                if let fb = TileSelector.fallback(for: key, orientation: survey.orientation,
                                                  isLoaded: { textures[$0] != nil }) {
                    tex = textures[fb.tile]
                    rect = fb.rect
                } else if key.order > survey.minOrder {
                    // Nothing above it yet: the coarsest tile fills the area fast.
                    requestImage(key.ancestor(at: survey.minOrder), survey: survey)
                }
            }
            guard let tex, let mesh = mesh(key) else { continue }
            used.insert(tex.key)
            lastUsed[tex.key] = frameCounter
            var tu = SIMD4<Float>(Float(rect.offset.x), Float(rect.offset.y), Float(rect.scale), 0)
            enc.setVertexBuffer(mesh, offset: 0, index: 0)
            enc.setVertexBytes(&tu, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
            enc.setFragmentTexture(tex.texture, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                      indexBuffer: indexBuffer, indexBufferOffset: 0)
            drawn += 1
        }
        evict(survey.layer, keep: used)
        return (drawn, order)
    }

    /// Your horizon profile per degree of azimuth, radians (the shader interpolates between degrees).
    private func horizonBuffer(for profile: HorizonProfile) -> MTLBuffer? {
        if profile == horizonProfile, let horizonBuffer { return horizonBuffer }
        let values = (0..<360).map { Float(profile.altitude(atAzimuth: Double($0)) * (Double.pi / 180)) }
        horizonBuffer = device.makeBuffer(bytes: values, length: values.count * MemoryLayout<Float>.stride)
        horizonProfile = profile
        return horizonBuffer
    }

    /// Curve from the manifest, the stretch from Brightness and each line's slider, and the palette's mixing for the
    /// lines that are on (EmissionMixing.mix; the shader's Foraxx mode takes one-hot selectors).
    private func emissionUniforms(_ layers: Layers) -> EmissionUniforms {
        let lines: [EmissionLine] = [.hydrogen, .oxygen, .sulfur]
        // Slices follow the manifest's line order; uniforms are indexed by slice.
        let order = curve.lines.compactMap(EmissionLine.init(packKey:))
        let bySlice = order.count == 3 ? order : lines
        let stretch = Dictionary(uniqueKeysWithValues: lines.map {
            ($0, EmissionDisplay.stretch($0, brightness: layers.brightness,
                                         level: layers.levels[$0] ?? EmissionDisplay.defaultLevel))
        })
        let mix = EmissionMixing.mix(layers.palette, on: layers.lines)
        func slice(_ f: (EmissionLine) -> Double) -> SIMD4<Float> {
            SIMD4(Float(f(bySlice[0])), Float(f(bySlice[1])), Float(f(bySlice[2])), 0)
        }
        let selector: [EmissionLine: SIMD3<Double>] = [.hydrogen: SIMD3(1, 0, 0), .oxygen: SIMD3(0, 1, 0), .sulfur: SIMD3(0, 0, 1)]
        func colour(_ i: Int) -> SIMD4<Float> {
            let line = bySlice[i]
            guard mix.drawn.contains(line),
                  let c = mix.foraxx ? selector[line] : mix.columns[line] else { return .zero }
            return SIMD4(Float(c.x), Float(c.y), Float(c.z), 1)
        }
        return EmissionUniforms(knee: slice { curve.knee($0) }, asinhTop: slice { curve.scale($0) },
                                baseSpan: SIMD4(Float(curve.base), Float(curve.span), 0, 0),
                                black: slice { stretch[$0]!.black }, white: slice { stretch[$0]!.white },
                                soft: slice { stretch[$0]!.soft },
                                colour0: colour(0), colour1: colour(1), colour2: colour(2),
                                mode: SIMD4(mix.foraxx ? 1 : 0, mix.foraxxSulfur ? 1 : 0, 0, 0))
    }
}
