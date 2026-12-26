import Foundation
import simd

/// Small z-buffer of the finished model seen from one keyframe. Tells whether a surface point is
/// hidden by another part of the object, so photos are never projected onto surfaces behind it.
struct VisibilityBuffer {
    let width: Int
    let height: Int
    private let scale: Float
    private var inverseDepth: [Float]

    init(mesh: ScanMesh, projector: MeshTexturer.FrameProjector, longSide: Int = 480) {
        scale = min(1, Float(longSide) / max(projector.width, projector.height))
        width = max(1, Int(projector.width * scale))
        height = max(1, Int(projector.height * scale))
        inverseDepth = [Float](repeating: 0, count: width * height)
        let projected = mesh.positions.map { projector.project($0) ?? SIMD3<Float>(0, 0, -1) }
        let w = width, h = height, s = scale
        inverseDepth.withUnsafeMutableBufferPointer { buffer in
            for t in 0..<mesh.triangleCount {
                let a = projected[Int(mesh.indices[t * 3])], b = projected[Int(mesh.indices[t * 3 + 1])], c = projected[Int(mesh.indices[t * 3 + 2])]
                guard a.z > 0, b.z > 0, c.z > 0 else { continue }
                let ax = a.x * s, ay = a.y * s, bx = b.x * s, by = b.y * s, cx = c.x * s, cy = c.y * s
                let left = min(ax, min(bx, cx)), right = max(ax, max(bx, cx))
                let top = min(ay, min(by, cy)), bottom = max(ay, max(by, cy))
                guard right >= 0, bottom >= 0, left < Float(w), top < Float(h) else { continue }
                let x0 = max(0, Int(left)), x1 = min(w - 1, Int(right)), y0 = max(0, Int(top)), y1 = min(h - 1, Int(bottom))
                let area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
                guard abs(area) > 1e-6 else { continue }
                let ia = 1 / a.z, ib = 1 / b.z, ic = 1 / c.z
                for y in y0...y1 {
                    for x in x0...x1 {
                        let px = Float(x) + 0.5, py = Float(y) + 0.5
                        let wa = ((bx - px) * (cy - py) - (by - py) * (cx - px)) / area
                        let wb = ((cx - px) * (ay - py) - (cy - py) * (ax - px)) / area
                        let wc = 1 - wa - wb
                        guard wa >= -0.01, wb >= -0.01, wc >= -0.01 else { continue }
                        let value = wa * ia + wb * ib + wc * ic
                        if value > buffer[y * w + x] { buffer[y * w + x] = value }
                    }
                }
            }
        }
    }

    /// `q` is a projected point (full-resolution pixels, depth).
    func isVisible(_ q: SIMD3<Float>) -> Bool {
        let x = Int(q.x * scale), y = Int(q.y * scale)
        guard x >= 0, y >= 0, x < width, y < height else { return false }
        let value = inverseDepth[y * width + x]
        return value <= 0 || q.z <= 1 / value + 0.006 + 0.005 * q.z
    }
}
