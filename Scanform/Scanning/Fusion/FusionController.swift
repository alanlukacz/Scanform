import ARKit
import Foundation
import simd

/// Feeds ARKit depth frames into a `FusionVolume` on a background queue and produces preview meshes.
final class FusionController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "scanform.fusion", qos: .userInitiated)
    private let volume: FusionVolume
    private let lock = NSLock()
    private var busy = false
    private var lastPreview = Date.distantPast
    private var latestCorrection = matrix_identity_float4x4
    private var frameCount = 0
    private var lastTimestamp: TimeInterval = 0

    /// Called on the main queue with the surface reconstructed so far.
    var onPreview: (@MainActor (ScanMesh) -> Void)?

    init(region: TargetRegion, voxel: Float, maxVoxels: Int) {
        volume = FusionVolume(center: region.center, size: region.size, yaw: region.yaw, preferredVoxel: voxel, maxVoxels: maxVoxels)
    }

    var voxelSize: Float { volume.voxel }
    var frames: Int { lock.withLock { frameCount } }
    var worldCorrection: simd_float4x4 { lock.withLock { latestCorrection } }

    /// Called on the main thread for every AR frame while recording.
    func consider(_ frame: ARFrame, linearSpeed: Float, angularSpeed: Float) {
        guard frame.timestamp - lastTimestamp > 0.06, linearSpeed < 0.6, angularSpeed < 1.3 else { return }
        guard lock.withLock({ busy ? false : { busy = true; return true }() }) else { return }
        guard let input = Self.copy(frame) else {
            lock.withLock { busy = false }
            return
        }
        lastTimestamp = frame.timestamp
        queue.async { [self] in
            volume.integrate(input)
            var preview: ScanMesh?
            if Date().timeIntervalSince(lastPreview) > 1.2 {
                preview = volume.extractMesh(minWeight: 0.8)
                lastPreview = Date()
            }
            lock.withLock {
                latestCorrection = volume.worldCorrection
                frameCount = volume.integratedFrames
                busy = false
            }
            if let preview, let onPreview {
                DispatchQueue.main.async { MainActor.assumeIsolated { onPreview(preview) } }
            }
        }
    }

    /// Final surface; blocks until pending frames are integrated. Call off the main thread.
    func finalMesh() -> ScanMesh {
        queue.sync {
            let confident = volume.extractMesh(minWeight: 2)
            return confident.triangleCount > 500 ? confident : volume.extractMesh(minWeight: 0.8)
        }
    }

    static func copy(_ frame: ARFrame) -> DepthFrame? {
        guard let scene = frame.sceneDepth else { return nil }
        let map = scene.depthMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
        guard width > 8, height > 8 else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(map)
        var depth = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in 0..<width where row[x].isFinite { depth[y * width + x] = row[x] }
        }
        var confidence: [UInt8] = []
        if let conf = scene.confidenceMap, CVPixelBufferGetWidth(conf) == width, CVPixelBufferGetHeight(conf) == height {
            CVPixelBufferLockBaseAddress(conf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
            if let cBase = CVPixelBufferGetBaseAddress(conf) {
                let cRow = CVPixelBufferGetBytesPerRow(conf)
                confidence = [UInt8](repeating: 0, count: width * height)
                for y in 0..<height {
                    let row = cBase.advanced(by: y * cRow).assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width { confidence[y * width + x] = row[x] }
                }
            }
        }
        let k = frame.camera.intrinsics
        let sx = Float(width) / Float(frame.camera.imageResolution.width)
        let sy = Float(height) / Float(frame.camera.imageResolution.height)
        return DepthFrame(
            depth: depth, confidence: confidence, width: width, height: height,
            fx: k[0][0] * sx, fy: k[1][1] * sy,
            cx: (k[2][0] + 0.5) * sx - 0.5, cy: (k[2][1] + 0.5) * sy - 0.5,
            cameraTransform: frame.camera.transform
        )
    }

    /// World position measured by the LiDAR under a point of the (portrait) view.
    static func worldPoint(at point: CGPoint, viewport: CGSize, frame: ARFrame) -> SIMD3<Float>? {
        guard viewport.width > 0, viewport.height > 0, let depth = copy(frame) else { return nil }
        let toView = frame.displayTransform(for: .portrait, viewportSize: viewport)
        let image = CGPoint(x: point.x / viewport.width, y: point.y / viewport.height).applying(toView.inverted())
        let px = Int(image.x * CGFloat(depth.width)), py = Int(image.y * CGFloat(depth.height))
        var values: [Float] = []
        for y in max(0, py - 2)...max(0, min(depth.height - 1, py + 2)) where y < depth.height {
            for x in max(0, px - 2)...max(0, min(depth.width - 1, px + 2)) where x < depth.width {
                let d = depth.depth[y * depth.width + x]
                if d > 0.1 && d < 5 { values.append(d) }
            }
        }
        guard !values.isEmpty else { return nil }
        values.sort()
        let d = values[values.count / 2]
        let local = SIMD3<Float>((Float(px) - depth.cx) / depth.fx * d, -(Float(py) - depth.cy) / depth.fy * d, -d)
        return depth.cameraTransform.transformPoint(local)
    }

    /// Depth image as world points (used to fit the box around the object).
    static func worldPoints(_ frame: ARFrame) -> [SIMD3<Float>] {
        guard let depth = copy(frame) else { return [] }
        var out: [SIMD3<Float>] = []
        for y in stride(from: 0, to: depth.height, by: 2) {
            for x in stride(from: 0, to: depth.width, by: 2) {
                let i = y * depth.width + x
                let d = depth.depth[i]
                guard d > 0.1, d < 3, depth.confidence.isEmpty || depth.confidence[i] > 0 else { continue }
                out.append(depth.cameraTransform.transformPoint(SIMD3<Float>((Float(x) - depth.cx) / depth.fx * d, -(Float(y) - depth.cy) / depth.fy * d, -d)))
            }
        }
        return out
    }
}
