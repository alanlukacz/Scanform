import ARKit
import RealityKit
import simd
import UIKit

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

    /// Estimates the supporting surface and the object extents around a tapped point
    /// from the current LiDAR mesh. The user can refine the result with sliders.
    static func autoFit(hit: SIMD3<Float>, cameraTransform: simd_float4x4, snapshots: [MeshAnchorSnapshot]) -> TargetRegion {
        let forward = -cameraTransform.columns.2.xyz
        let yaw = atan2(-forward.x, -forward.z)
        let searchRadius: Float = 0.75

        var nearby: [SIMD3<Float>] = []
        var upwardHeights: [Float] = []
        for snapshot in snapshots {
            let anchorPosition = snapshot.transform.translation
            if simd_distance(SIMD2<Float>(anchorPosition.x, anchorPosition.z), SIMD2<Float>(hit.x, hit.z)) > 4 { continue }
            let rotation = snapshot.transform.upperLeft3x3
            for i in 0..<snapshot.vertices.count {
                let world = snapshot.transform.transformPoint(snapshot.vertices[i])
                let dx = world.x - hit.x, dz = world.z - hit.z
                guard dx * dx + dz * dz < searchRadius * searchRadius, abs(world.y - hit.y) < 2 else { continue }
                nearby.append(world)
                if i < snapshot.normals.count {
                    let normal = (rotation * snapshot.normals[i]).safeNormalized()
                    if normal.y > 0.88 && world.y <= hit.y + 0.02 { upwardHeights.append(world.y) }
                }
            }
        }

        // Supporting surface = most populated horizontal level below the tapped point.
        var ground = hit.y
        if upwardHeights.count > 20 {
            var histogram: [Int: Int] = [:]
            for h in upwardHeights { histogram[Int((h * 100).rounded(.down)), default: 0] += 1 }
            if let best = histogram.max(by: { $0.value < $1.value }) {
                let level = Float(best.key) / 100
                let members = upwardHeights.filter { abs($0 - level) < 0.02 }.sorted()
                ground = members.isEmpty ? level : members[members.count / 2]
            }
        }

        let template = TargetRegion(center: SIMD3<Float>(hit.x, ground, hit.z), size: SIMD3<Float>(0.4, 0.4, 0.4), yaw: yaw)
        let objectPoints = nearby.compactMap { point -> SIMD3<Float>? in
            let local = template.toLocal(point)
            return (local.y > 0.015 && local.y < 2.0) ? local : nil
        }
        guard objectPoints.count > 60 else {
            let height = max(0.25, min(1.0, (hit.y - ground) * 2 + 0.1))
            return TargetRegion(center: SIMD3<Float>(hit.x, ground, hit.z), size: SIMD3<Float>(0.45, height, 0.45), yaw: yaw)
        }

        func percentile(_ values: [Float], _ p: Float) -> Float {
            let sorted = values.sorted()
            let index = Int((Float(sorted.count - 1) * p).rounded())
            return sorted[max(0, min(sorted.count - 1, index))]
        }
        let xs = objectPoints.map { $0.x }, zs = objectPoints.map { $0.z }, ys = objectPoints.map { $0.y }
        let minX = percentile(xs, 0.03), maxX = percentile(xs, 0.97)
        let minZ = percentile(zs, 0.03), maxZ = percentile(zs, 0.97)
        let maxY = percentile(ys, 0.98)
        let margin: Float = 0.04
        let width = clampSize(maxX - minX + margin * 2)
        let depth = clampSize(maxZ - minZ + margin * 2)
        let height = clampSize(maxY + margin)
        let localCenter = SIMD3<Float>((minX + maxX) / 2, 0, (minZ + maxZ) / 2)
        let c = cos(yaw), s = sin(yaw)
        let worldOffset = SIMD3<Float>(c * localCenter.x + s * localCenter.z, 0, -s * localCenter.x + c * localCenter.z)
        return TargetRegion(center: template.center + worldOffset, size: SIMD3<Float>(width, height, depth), yaw: yaw)
    }

    private static func clampSize(_ value: Float) -> Float {
        min(maximumSize, max(minimumSize, value))
    }
}

/// RealityKit wireframe box showing the target region in the camera view.
@MainActor
final class TargetRegionEntity {
    private let anchor: AnchorEntity
    private let edgeMaterial: UnlitMaterial
    private let plateMaterial: UnlitMaterial

    init(arView: ARView) {
        anchor = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
        var edge = UnlitMaterial(color: Theme.uiAccent)
        edge.blending = .transparent(opacity: .init(floatLiteral: 0.95))
        edgeMaterial = edge
        var plate = UnlitMaterial(color: Theme.uiAccent)
        plate.blending = .transparent(opacity: .init(floatLiteral: 0.18))
        plateMaterial = plate
        arView.scene.addAnchor(anchor)
    }

    func update(_ region: TargetRegion) {
        anchor.children.removeAll()
        anchor.transform = Transform(
            scale: SIMD3<Float>(repeating: 1),
            rotation: simd_quatf(angle: region.yaw, axis: SIMD3<Float>(0, 1, 0)),
            translation: region.center
        )
        let t: Float = 0.005
        let w = region.size.x, h = region.size.y, d = region.size.z
        let ys: [Float] = [0, h]
        let zs: [Float] = [-d / 2, d / 2]
        let xs: [Float] = [-w / 2, w / 2]
        for y in ys {
            for z in zs { addEdge(size: SIMD3<Float>(w, t, t), position: SIMD3<Float>(0, y, z)) }
        }
        for x in xs {
            for z in zs { addEdge(size: SIMD3<Float>(t, h, t), position: SIMD3<Float>(x, h / 2, z)) }
        }
        for x in xs {
            for y in ys { addEdge(size: SIMD3<Float>(t, t, d), position: SIMD3<Float>(x, y, 0)) }
        }
        let plate = ModelEntity(mesh: .generatePlane(width: w, depth: d), materials: [plateMaterial])
        plate.position = SIMD3<Float>(0, 0.002, 0)
        anchor.addChild(plate)
    }

    func setVisible(_ visible: Bool) {
        anchor.isEnabled = visible
    }

    func remove() {
        anchor.removeFromParent()
    }

    private func addEdge(size: SIMD3<Float>, position: SIMD3<Float>) {
        let entity = ModelEntity(mesh: .generateBox(size: size), materials: [edgeMaterial])
        entity.position = position
        anchor.addChild(entity)
    }
}
