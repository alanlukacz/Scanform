import AVFoundation
import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum MediaImportError: LocalizedError {
    case tooFewImages(Int)

    var errorDescription: String? {
        switch self {
        case .tooFewImages(let count):
            return "Potrzeba co najmniej \(MediaImporter.minimumImages) zdjęć z różnych stron części, a jest \(count). Najlepiej 40–100 zdjęć albo film z powolnym obejściem dookoła."
        }
    }
}

/// Video copied out of the photo library.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let folder = try FileStorage.makeTempDirectory("movies")
            let copy = folder.appendingPathComponent(UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

/// Turns photos and videos from the library into a folder of images for photogrammetry.
enum MediaImporter {
    static let minimumImages = 20
    static let framesPerMovie = 120

    static func importItems(_ items: [PhotosPickerItem], progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let folder = try FileStorage.makeTempDirectory("import-\(UUID().uuidString)")
        var count = 0
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                if let movie = try await item.loadTransferable(type: PickedMovie.self) {
                    count += try await extractFrames(movie.url, to: folder, startIndex: count)
                    try? FileManager.default.removeItem(at: movie.url)
                }
            } else if let data = try await item.loadTransferable(type: Data.self) {
                let type = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                try data.write(to: folder.appendingPathComponent(String(format: "IMG_%05d.", count) + type))
                count += 1
            }
            await progress(Double(index + 1) / Double(items.count))
        }
        guard count >= minimumImages else {
            try? FileManager.default.removeItem(at: folder)
            throw MediaImportError.tooFewImages(count)
        }
        return folder
    }

    /// Evenly spaced frames; from each short window the sharpest one is kept.
    private static func extractFrames(_ url: URL, to folder: URL, startIndex: Int) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration > 1 else { return 0 }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
        let wanted = min(framesPerMovie, max(minimumImages, Int(duration * 3)))
        let window = duration / Double(wanted)
        var written = 0
        for i in 0..<wanted {
            try Task.checkCancellation()
            var sharpest: (image: CGImage, value: Float)?
            for part in [0.25, 0.5, 0.75] {
                let time = CMTime(seconds: (Double(i) + part) * window, preferredTimescale: 600)
                guard let image = try? await generator.image(at: time).image else { continue }
                let value = sharpness(image)
                if value > (sharpest?.value ?? -1) { sharpest = (image, value) }
            }
            guard let image = sharpest?.image, let data = ImageCoding.jpegData(from: image, quality: 0.95) else { continue }
            try data.write(to: folder.appendingPathComponent(String(format: "IMG_%05d.jpg", startIndex + written)))
            written += 1
        }
        return written
    }

    private static func sharpness(_ image: CGImage) -> Float {
        let width = 480, height = max(16, image.height * 480 / max(1, image.width))
        var gray = [UInt8](repeating: 0, count: width * height)
        let drawn = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var sum = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                sum += abs(4 * Int(gray[i]) - Int(gray[i - 1]) - Int(gray[i + 1]) - Int(gray[i - width]) - Int(gray[i + width]))
            }
        }
        return Float(sum) / Float(width * height)
    }
}
