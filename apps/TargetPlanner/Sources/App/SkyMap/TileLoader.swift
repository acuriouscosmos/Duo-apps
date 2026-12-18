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

/// Reads, decodes and uploads tiles off the main actor: pack → ImageIO → texture. Owns the pack readers.
actor TileLoader {
    private let device: MetalDevice
    private var readers: [(orders: Set<Int>, reader: TilePackReader)] = []

    init(device: MetalDevice) {
        self.device = device
    }

    /// Opens verified pack files; returns the deepest order they hold.
    func open(_ urls: [URL]) -> Int {
        readers = urls.compactMap { url in
            guard let r = try? TilePackReader(url: url) else { return nil }
            return (Set(r.orders()), r)
        }
        return readers.flatMap(\.orders).max() ?? -1
    }

    func load(_ key: TileKey) -> TileTexture? {
        guard let entry = readers.first(where: { $0.orders.contains(key.order) }),
              let data = entry.reader.tile(order: key.order, pixel: key.pixel) else { return nil }
        return Self.texture(from: data, key: key, device: device.device)
    }

    /// Decodes a stacked 512 × 1536 greyscale tile straight into the three slices of a texture array.
    nonisolated static func texture(from data: Data, key: TileKey, device: MTLDevice) -> TileTexture? {
        let w = HiPS.tileWidth
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              img.width == w, img.height == 3 * w else { return nil }
        let desc = MTLTextureDescriptor()
        desc.textureType = .type2DArray
        desc.pixelFormat = .r8Unorm
        desc.width = w
        desc.height = w
        desc.arrayLength = 3
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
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
