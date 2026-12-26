import ARKit
import CoreImage
import ImageIO

/// Selects well-spaced, sharp frames during scanning and stores them compressed in memory.
/// JPEG encoding runs on a background queue; at most one frame is in flight.
final class KeyframeCollector {
    private let queue = DispatchQueue(label: "scanform.keyframes", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var frames: [Keyframe] = []
    private var inFlight = false
    private var lastTransform: simd_float4x4?
    private var lastTime: TimeInterval = 0
    private var counter = 0
    private var averageSharpness: Float = 0
    private var rejected = 0
    private var retry = false

    let maxFrames: Int
    let longSide: Int

    init(maxFrames: Int, longSide: Int) {
        self.maxFrames = maxFrames
        self.longSide = longSide
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return frames.count
    }

    func snapshot() -> [Keyframe] {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }

    func reset() {
        lock.lock()
        frames.removeAll()
        lock.unlock()
        lastTransform = nil
        lastTime = 0
        lock.lock()
        averageSharpness = 0
        rejected = 0
        retry = false
        lock.unlock()
    }

    private var isInFlight: Bool {
        get { lock.lock(); defer { lock.unlock() }; return inFlight }
        set { lock.lock(); inFlight = newValue; lock.unlock() }
    }

    /// Called on the main thread for every AR frame while scanning.
    func consider(frame: ARFrame, correction: simd_float4x4 = matrix_identity_float4x4, angularSpeed: Float, linearSpeed: Float) {
        guard maxFrames > 0, !isInFlight else { return }
        let timestamp = frame.timestamp
        lock.lock()
        let again = retry
        lock.unlock()
        guard timestamp - lastTime > (again ? 0.08 : 0.25), angularSpeed < 0.9, linearSpeed < 0.45 else { return }
        let transform = frame.camera.transform
        if !again, let last = lastTransform {
            let moved = simd_distance(last.translation, transform.translation)
            let dot = simd_dot((-last.columns.2.xyz).safeNormalized(), (-transform.columns.2.xyz).safeNormalized())
            let rotated = acos(max(-1, min(1, dot)))
            guard moved > 0.06 || rotated > 0.17 || timestamp - lastTime > 2.5 else { return }
        }
        guard let sceneDepth = frame.sceneDepth else { return }
        let depthCopy = Self.copyDepth(sceneDepth.depthMap)
        lastTime = timestamp
        lastTransform = transform

        let pixelBuffer = frame.capturedImage
        let intrinsics = frame.camera.intrinsics
        counter += 1
        let index = counter
        isInFlight = true
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.isInFlight = false }
            let sharpness = Self.sharpness(pixelBuffer)
            guard self.accept(sharpness) else { return }
            guard let encoded = self.encode(pixelBuffer) else { return }
            var scaled = intrinsics
            scaled[0][0] *= encoded.scaleX
            scaled[1][1] *= encoded.scaleY
            scaled[2][0] *= encoded.scaleX
            scaled[2][1] *= encoded.scaleY
            let keyframe = Keyframe(
                index: index,
                cameraTransform: correction * transform,
                intrinsics: scaled,
                width: encoded.width,
                height: encoded.height,
                jpeg: encoded.data,
                depth: depthCopy.values,
                depthWidth: depthCopy.width,
                depthHeight: depthCopy.height,
                motionPenalty: angularSpeed,
                sharpness: sharpness
            )
            self.insert(keyframe)
        }
    }

    /// Blurred frames are skipped and another one is taken right away (at most four times in a row).
    private func accept(_ sharpness: Float) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if averageSharpness > 0, sharpness < averageSharpness * 0.65, rejected < 4 {
            rejected += 1
            retry = true
            return false
        }
        averageSharpness = averageSharpness == 0 ? sharpness : averageSharpness * 0.85 + sharpness * 0.15
        rejected = 0
        retry = false
        return true
    }

    /// Mean absolute Laplacian of the luma plane in the middle of the image.
    private static func sharpness(_ buffer: CVPixelBuffer) -> Float {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) > 0, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return 1 }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard width > 64, height > 64 else { return 1 }
        let p = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, count = 0
        for y in stride(from: height / 4, to: height * 3 / 4, by: 3) {
            for x in stride(from: width / 4, to: width * 3 / 4, by: 3) {
                let i = y * row + x
                sum += abs(4 * Int(p[i]) - Int(p[i - 2]) - Int(p[i + 2]) - Int(p[i - 2 * row]) - Int(p[i + 2 * row]))
                count += 1
            }
        }
        return max(0.01, Float(sum) / Float(max(1, count)))
    }

    private func insert(_ keyframe: Keyframe) {
        lock.lock()
        defer { lock.unlock() }
        if frames.count < maxFrames {
            frames.append(keyframe)
            return
        }
        // Buffer full: replace the frame with the most similar pose to keep views diverse.
        var nearest = 0
        var nearestScore = Float.greatestFiniteMagnitude
        let newForward = (-keyframe.cameraTransform.columns.2.xyz).safeNormalized()
        for (i, frame) in frames.enumerated() {
            let distance = simd_distance(frame.cameraTransform.translation, keyframe.cameraTransform.translation)
            let forward = (-frame.cameraTransform.columns.2.xyz).safeNormalized()
            let angle = acos(max(-1, min(1, simd_dot(forward, newForward))))
            let score = distance + angle * 0.3
            if score < nearestScore {
                nearestScore = score
                nearest = i
            }
        }
        if keyframe.sharpness >= frames[nearest].sharpness * 0.95 {
            frames[nearest] = keyframe
        }
    }

    private func encode(_ pixelBuffer: CVPixelBuffer) -> (data: Data, width: Int, height: Int, scaleX: Float, scaleY: Float)? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, Double(longSide) / Double(max(width, height)))
        let targetWidth = max(1, Int((Double(width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(height) * scale).rounded()))
        let scaleX = CGFloat(targetWidth) / CGFloat(width)
        let scaleY = CGFloat(targetHeight) / CGFloat(height)
        let image = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let qualityKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let data = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [qualityKey: 0.85]) else { return nil }
        return (data, targetWidth, targetHeight, Float(scaleX), Float(scaleY))
    }

    private static func copyDepth(_ map: CVPixelBuffer) -> (values: [UInt16], width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let rowBytes = CVPixelBufferGetBytesPerRow(map)
        guard let base = CVPixelBufferGetBaseAddress(map) else { return ([], 0, 0) }
        var values = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes)
            for x in 0..<width {
                let meters = row.load(fromByteOffset: x * 4, as: Float32.self)
                if meters.isFinite && meters > 0 {
                    values[y * width + x] = UInt16(min(65_535, meters * 1000))
                }
            }
        }
        return (values, width, height)
    }
}
