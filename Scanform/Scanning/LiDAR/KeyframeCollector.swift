import ARKit
import CoreImage
import ImageIO

/// A camera image (JPEG) with its pose, intrinsics and LiDAR depth, used for texturing.
struct Keyframe: Sendable {
    let index: Int
    let cameraTransform: simd_float4x4
    /// Intrinsics already scaled to the JPEG resolution.
    let intrinsics: simd_float3x3
    let width: Int
    let height: Int
    let jpeg: Data
    /// Depth in millimetres (0 = unknown), row-major, `depthWidth × depthHeight`.
    let depth: [UInt16]
    let depthWidth: Int
    let depthHeight: Int
    /// Angular speed at capture time, used to prefer sharp frames.
    let motionPenalty: Float
}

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
    }

    private var isInFlight: Bool {
        get { lock.lock(); defer { lock.unlock() }; return inFlight }
        set { lock.lock(); inFlight = newValue; lock.unlock() }
    }

    /// Called on the main thread for every AR frame while scanning.
    func consider(frame: ARFrame, correction: simd_float4x4 = matrix_identity_float4x4, angularSpeed: Float, linearSpeed: Float) {
        guard maxFrames > 0, !isInFlight else { return }
        let timestamp = frame.timestamp
        guard timestamp - lastTime > 0.25, angularSpeed < 0.9, linearSpeed < 0.45 else { return }
        let transform = frame.camera.transform
        if let last = lastTransform {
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
                motionPenalty: angularSpeed
            )
            self.insert(keyframe)
        }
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
        if frames[nearest].motionPenalty >= keyframe.motionPenalty * 0.8 {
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
