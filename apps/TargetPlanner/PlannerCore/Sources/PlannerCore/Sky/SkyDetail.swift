import Foundation

/// Which tile orders the phone can draw where (sky map Phase C): the base pack everywhere, region packs where they
/// are installed, and nothing past the survey's coverage at order 3 and deeper.
public struct PackCoverage: Sendable, Equatable {
    /// Orders held by the all-sky base pack (0–2) when it is on the phone.
    public var baseOrders: Set<Int>
    /// Order-1 pixel → orders installed for that region.
    public var regions: [Int64: Set<Int>]
    /// The survey's footprint as order-3 pixels (manifest).
    public var surveyOrder3: Set<Int64>

    public init(baseOrders: Set<Int> = [], regions: [Int64: Set<Int>] = [:], surveyOrder3: Set<Int64> = []) {
        self.baseOrders = baseOrders
        self.regions = regions
        self.surveyOrder3 = surveyOrder3
    }

    /// From the manifest and the names of the files verified on disk.
    public init(manifest m: PackManifest, verified: Set<String>) {
        var base = Set<Int>()
        var regions: [Int64: Set<Int>] = [:]
        for f in m.files where verified.contains(f.name) {
            if let r = f.regionOrder1Pixel {
                regions[Int64(r), default: []].formUnion(f.orders)
            } else {
                base.formUnion(f.orders)
            }
        }
        self.init(baseOrders: base, regions: regions, surveyOrder3: Set(m.coverageOrder3))
    }

    public static let none = PackCoverage()

    /// Whether the survey has data for a tile (orders 0–2 cover the whole sky; Finkbeiner fills the south).
    public func surveyCovers(_ key: TileKey) -> Bool {
        key.order < 3 || surveyOrder3.contains(key.ancestor(at: 3).pixel)
    }

    /// The deepest order, at most `key.order`, that an installed pack holds for the key's area; -1 when none.
    public func deepestOrder(for key: TileKey) -> Int {
        var best = baseOrders.filter { $0 <= key.order }.max() ?? -1
        if key.order >= 3, surveyCovers(key), let r = regions[key.ancestor(at: 1).pixel] {
            best = max(best, r.filter { $0 <= key.order }.max() ?? -1)
        }
        return best
    }

    /// Deepest order any installed pack holds.
    public var deepestAnywhere: Int {
        max(baseOrders.max() ?? -1, regions.values.compactMap { $0.max() }.max() ?? -1)
    }
}

/// The detail download (Phase C): which region files to fetch and in what order. "Detail" files are the region
/// packs the manifest marks for the first download (orders 3–4); "fine" files are the rest (order 5, and order 6
/// from release v2), fetched by region as you zoom in (Jake's decision 2, 2026-12-17), order 5 first.
public enum DetailPlan {
    /// The order-1 region holding a direction.
    public static func region(of v: SkyVector) -> Int64 { HEALPix.pixel(of: v, order: 1) }

    public static func detailFiles(_ m: PackManifest) -> [PackManifest.File] {
        m.files.filter { $0.regionOrder1Pixel != nil && $0.firstDownload }
    }

    public static func fineFiles(_ m: PackManifest) -> [PackManifest.File] {
        m.files.filter { $0.regionOrder1Pixel != nil && !$0.firstDownload }
    }

    /// Region files whose deepest order is `order` (5: the order-5 files, 6: the order-6 files).
    public static func files(_ m: PackManifest, order: Int) -> [PackManifest.File] {
        m.files.filter { $0.regionOrder1Pixel != nil && ($0.orders.max() ?? -1) == order }
    }

    /// Files for one region (`fine` picks the order-5 and order-6 files, in that order, else the detail file).
    public static func files(_ m: PackManifest, region: Int64, fine: Bool) -> [PackManifest.File] {
        (fine ? fineFiles(m) : detailFiles(m)).filter { $0.regionOrder1Pixel.map(Int64.init) == region }
            .sorted { ($0.orders.max() ?? 0, $0.name) < ($1.orders.max() ?? 0, $1.name) }
    }

    /// Files still to fetch, the region under `centre` first, then the rest by distance (a killed app loses at most one region, and the part of the
    /// sky you are looking at fills first). `fine` adds the order-5 files after the detail ones.
    public static func queue(_ m: PackManifest, verified: Set<String>, near centre: SkyVector,
                             fine: Bool = false) -> [PackManifest.File] {
        let home = region(of: centre)
        func nearest(_ files: [PackManifest.File]) -> [PackManifest.File] {
            let pending = files.filter { !verified.contains($0.name) }
            let ranked: [(file: PackManifest.File, angle: Double)] = pending.map {
                ($0, $0.regionOrder1Pixel.map(Int64.init) == home ? -1 : distance($0, centre))
            }
            let sorted = ranked.sorted { a, b in a.angle != b.angle ? a.angle < b.angle : a.file.name < b.file.name }
            return sorted.map(\.file)
        }
        return nearest(detailFiles(m)) + (fine ? nearest(fineFiles(m)) : [])
    }

    /// Angle from a region's centre to `v`, radians.
    static func distance(_ f: PackManifest.File, _ v: SkyVector) -> Double {
        guard let r = f.regionOrder1Pixel else { return 0 }
        return HEALPix.cap(pixel: Int64(r), order: 1).angle(to: v)
    }

    public static func bytes(_ files: [PackManifest.File]) -> Int64 { files.reduce(0) { $0 + $1.bytes } }

    /// The fine files to fetch for a view: the regions under its centre and the four mid-edge points, nearest
    /// first. A view drawn at order 5 asks for the order-5 files; at order 6, each region's order-6 file follows its
    /// order-5 file.
    public static func fineQueue(_ m: PackManifest, verified: Set<String>, view: ViewState,
                                 order: Int) -> [PackManifest.File] {
        guard order >= 5 else { return [] }
        let w = view.size.x, h = view.size.y
        let points = [SIMD2(w / 2, h / 2), SIMD2(0, h / 2), SIMD2(w, h / 2), SIMD2(w / 2, 0), SIMD2(w / 2, h)]
        var seen = Set<Int64>()
        var out: [PackManifest.File] = []
        for p in points {
            let r = region(of: view.sky(at: p))
            guard seen.insert(r).inserted else { continue }
            out += files(m, region: r, fine: true)
                .filter { !verified.contains($0.name) && ($0.orders.max() ?? 0) <= order }
        }
        return out
    }
}

/// Progress across a run of pack files.
public struct DetailProgress: Sendable, Equatable {
    public var file: Int
    public var files: Int
    public var done: Int64
    public var total: Int64

    public init(file: Int, files: Int, done: Int64, total: Int64) {
        self.file = file
        self.files = files
        self.done = done
        self.total = total
    }

    public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
}

/// The on-demand tile cache (Library/Caches/SkyTiles/): oldest used goes first once the total passes the cap.
public enum TileCache {
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var bytes: Int64
        public var lastUsed: Date

        public init(name: String, bytes: Int64, lastUsed: Date) {
            self.name = name
            self.bytes = bytes
            self.lastUsed = lastUsed
        }
    }

    /// Cap choices in Storage, megabytes; 500 is the default (framework).
    public static let capChoices = [250, 500, 1000, 2000]
    public static let defaultCapMB = 500

    /// Entries to delete, oldest used first, so what stays fits `cap` bytes.
    public static func victims(_ entries: [Entry], cap: Int64) -> [Entry] {
        var total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > cap else { return [] }
        var out: [Entry] = []
        for e in entries.sorted(by: { $0.lastUsed != $1.lastUsed ? $0.lastUsed < $1.lastUsed : $0.name < $1.name }) {
            guard total > cap else { break }
            out.append(e)
            total -= e.bytes
        }
        return out
    }
}
