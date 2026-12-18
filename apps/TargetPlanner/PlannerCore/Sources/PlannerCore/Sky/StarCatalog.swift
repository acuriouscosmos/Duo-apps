import Foundation

/// The bundled star file (Resources/Sky/sky-stars.bin, tools/skymap/stars.py): HYG v4.1 to magnitude 9, brightest
/// first. Little-endian: 16-byte header ("TPS1", UInt32 count, Float32 magnitude limit, UInt32 0), then 12 bytes a
/// star: Float32 RA and Dec (J2000 degrees), Int16 magnitude × 1000, Int16 B−V × 1000 (32767 = unknown).
public struct StarCatalog: Sendable {
    public struct Star: Sendable, Equatable {
        public var ra: Float
        public var dec: Float
        public var magnitude: Float
        /// B−V colour index; nil when HYG has none.
        public var colourIndex: Float?
    }

    public enum ReadError: Error { case header, truncated }

    public let stars: [Star]
    public let magnitudeLimit: Float

    public init(data: Data) throws {
        guard data.count >= 16, data.prefix(4) == Data("TPS1".utf8) else { throw ReadError.header }
        func u32(_ at: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        }
        let count = Int(u32(4))
        magnitudeLimit = Float(bitPattern: u32(8))
        guard data.count >= 16 + count * 12 else { throw ReadError.truncated }
        stars = data.withUnsafeBytes { raw in
            (0..<count).map { i in
                let o = 16 + i * 12
                let ra = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
                let dec = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self)))
                let mag = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: o + 8, as: Int16.self))
                let ci = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: o + 10, as: Int16.self))
                return Star(ra: ra, dec: dec, magnitude: Float(mag) / 1000,
                            colourIndex: ci == Int16.max ? nil : Float(ci) / 1000)
            }
        }
    }

    /// How many stars are at `magnitude` or brighter (the file is sorted, so the first N draw).
    public func count(toMagnitude magnitude: Double) -> Int {
        var lo = 0, hi = stars.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(stars[mid].magnitude) <= magnitude { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The faintest magnitude drawn for a field (degrees across the screen's width): about 6 for the whole sky,
    /// reaching the file's limit of 9 at a field near 12°.
    public static func limitingMagnitude(fieldDegrees: Double, fileLimit: Double = 9) -> Double {
        let m = 6.2 + 2.6 * log10(120 / max(fieldDegrees, 0.01))
        return min(fileLimit, max(5.5, m))
    }

    /// Point radius for a star, in points: brighter stars draw larger, the faintest drawn star about half a point.
    public static func radius(magnitude: Double, limit: Double) -> Double {
        min(6, 0.6 + 0.55 * max(0, limit - magnitude))
    }
}
