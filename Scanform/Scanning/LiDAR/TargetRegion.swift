import Foundation
import simd

/// Gravity-aligned box around the scanned object (Object Scan).
/// `center` is the bottom centre of the box, i.e. a point on the supporting surface.
struct TargetRegion: Codable, Hashable, Sendable {
    var center: SIMD3<Float>
    /// width (local X), height (Y), depth (local Z) in meters
    var size: SIMD3<Float>
    var yaw: Float

    var groundHeight: Float { center.y }
    var midCenter: SIMD3<Float> { center + SIMD3<Float>(0, size.y / 2, 0) }

    @inline(__always)
    func toLocal(_ point: SIMD3<Float>) -> SIMD3<Float> {
        let d = point - center
        let c = cos(-yaw), s = sin(-yaw)
        return SIMD3<Float>(c * d.x + s * d.z, d.y, -s * d.x + c * d.z)
    }

    /// `floorClearance` > 0 rejects points lying on the supporting surface.
    @inline(__always)
    func contains(_ point: SIMD3<Float>, margin: Float = 0, floorClearance: Float = 0) -> Bool {
        let local = toLocal(point)
        return abs(local.x) <= size.x / 2 + margin &&
            abs(local.z) <= size.z / 2 + margin &&
            local.y >= floorClearance &&
            local.y <= size.y + margin
    }

    static let minimumSize: Float = 0.08
    static let maximumSize: Float = 3.0

    /// Fits the box to the object under the tapped point using raw LiDAR points: finds the supporting
    /// surface, then grows a connected cluster of points above it so neighbouring objects stay outside.
    static func fit(hit: SIMD3<Float>, cameraTransform: simd_float4x4, points: [SIMD3<Float>]) -> TargetRegion? {
        let near = points.filter { abs($0.x - hit.x) < 1.2 && abs($0.z - hit.z) < 1.2 && abs($0.y - hit.y) < 1.2 }
        guard near.count > 200 else { return nil }
        var levels: [Int: Int] = [:]
        for p in near where p.y < hit.y + 0.02 { levels[Int((p.y * 100).rounded(.down)), default: 0] += 1 }
        guard let best = levels.max(by: { $0.value < $1.value }), best.value > 60 else { return nil }
        let members = near.map { $0.y }.filter { abs($0 - (Float(best.key) + 0.5) / 100) < 0.012 }.sorted()
        let ground = members[members.count / 2]

        let cell: Float = 0.025
        func id(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down))) }
        var cells: [SIMD3<Int32>: [SIMD3<Float>]] = [:]
        for p in near where p.y > ground + 0.012 { cells[id(p), default: []].append(p) }
        guard let seed = cells.min(by: { simd_distance($0.value[0], hit) < simd_distance($1.value[0], hit) }),
              simd_distance(seed.value[0], hit) < 0.12 else { return nil }
        var queue = [seed.key]
        var cluster = cells.removeValue(forKey: seed.key) ?? []
        while let current = queue.popLast() {
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                let next = SIMD3<Int32>(current.x + Int32(dx), current.y + Int32(dy), current.z + Int32(dz))
                if let found = cells.removeValue(forKey: next) {
                    cluster.append(contentsOf: found)
                    queue.append(next)
                }
            } } }
        }
        guard cluster.count > 15 else { return nil }
        let forward = -cameraTransform.columns.2.xyz
        let yaw = atan2(-forward.x, -forward.z)
        let frame = TargetRegion(center: SIMD3<Float>(hit.x, ground, hit.z), size: .one, yaw: yaw)
        let box = BoundingBox(points: cluster.map { frame.toLocal($0) })
        let margin: Float = 0.03
        let width = clampSize(box.size.x + margin * 2)
        // The far side is hidden from the camera, so leave extra room behind the object.
        let depth = clampSize(max(box.size.z * 1.25, box.size.x * 0.6) + margin * 2)
        let height = clampSize(box.upper.y + margin)
        let local = SIMD3<Float>((box.lower.x + box.upper.x) / 2, 0, box.upper.z + margin - depth / 2)
        let c = cos(yaw), s = sin(yaw)
        let offset = SIMD3<Float>(c * local.x + s * local.z, 0, -s * local.x + c * local.z)
        return TargetRegion(center: frame.center + offset, size: SIMD3<Float>(width, height, depth), yaw: yaw)
    }

    static func clampSize(_ value: Float) -> Float {
        min(maximumSize, max(minimumSize, value))
    }
}
