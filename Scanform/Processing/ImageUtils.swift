import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// Decoded 8-bit RGBA image kept in a plain array (row 0 = top of the image).
struct RGBAImage: Sendable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, fill: UInt8 = 0) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: fill, count: width * height * 4)
    }

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Bilinear RGB sample at pixel coordinates (pixel centres at +0.5), values 0…255.
    @inline(__always)
    func sample(_ x: Float, _ y: Float) -> SIMD3<Float> {
        let fx = min(max(x - 0.5, 0), Float(width - 1))
        let fy = min(max(y - 0.5, 0), Float(height - 1))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let tx = fx - Float(x0), ty = fy - Float(y0)
        func pixel(_ px: Int, _ py: Int) -> SIMD3<Float> {
            let i = (py * width + px) * 4
            return SIMD3<Float>(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2]))
        }
        let top = pixel(x0, y0) * (1 - tx) + pixel(x1, y0) * tx
        let bottom = pixel(x0, y1) * (1 - tx) + pixel(x1, y1) * tx
        return top * (1 - ty) + bottom * ty
    }

    @inline(__always)
    mutating func set(_ x: Int, _ y: Int, _ color: SIMD3<Float>) {
        let i = (y * width + x) * 4
        let c = simd_clamp(color, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 255))
        pixels[i] = UInt8(c.x)
        pixels[i + 1] = UInt8(c.y)
        pixels[i + 2] = UInt8(c.z)
        pixels[i + 3] = 255
    }

    @inline(__always)
    func get(_ x: Int, _ y: Int) -> SIMD3<Float> {
        let i = (y * width + x) * 4
        return SIMD3<Float>(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2]))
    }
}

enum ImageCoding {
    static func decode(_ data: Data) -> RGBAImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return rgba(from: image)
    }

    static func rgba(from image: CGImage) -> RGBAImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? RGBAImage(width: width, height: height, pixels: pixels) : nil
    }

    static func cgImage(from image: RGBAImage) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(image.pixels) as CFData) else { return nil }
        return CGImage(
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: image.width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func jpegData(from image: CGImage, quality: Double = 0.9) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func jpegData(from image: RGBAImage, quality: Double = 0.9) -> Data? {
        guard let cg = cgImage(from: image) else { return nil }
        return jpegData(from: cg, quality: quality)
    }
}
