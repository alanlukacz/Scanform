import Foundation
import simd

/// Geometry operations used by the 3D editor.
enum MeshEditor {
    static func deleteTriangles(_ mesh: ScanMesh, selection: [Bool]) -> ScanMesh {
        mesh.keepingTriangles(selection.map { !$0 })
    }

    static func keepTriangles(_ mesh: ScanMesh, selection: [Bool]) -> ScanMesh {
        mesh.keepingTriangles(selection)
    }

    /// Keeps triangles whose centroid lies inside the box.
    static func crop(_ mesh: ScanMesh, to box: BoundingBox) -> ScanMesh {
        var keep = [Bool](repeating: false, count: mesh.triangleCount)
        for t in 0..<mesh.triangleCount {
            keep[t] = box.contains(mesh.centroid(t))
        }
        return mesh.keepingTriangles(keep)
    }

    /// Selects the connected component containing the given triangle.
    static func connectedComponent(_ mesh: ScanMesh, containing triangle: Int) -> [Bool] {
        guard triangle >= 0, triangle < mesh.triangleCount else { return [Bool](repeating: false, count: mesh.triangleCount) }
        let (labels, _) = MeshCleanup.components(mesh, proximity: 0.01)
        let target = labels[triangle]
        return labels.map { $0 == target }
    }

    /// Removes fragments smaller than `fraction` of the largest connected part.
    static func removeFloatingFragments(_ mesh: ScanMesh, fraction: Float = 0.05) -> ScanMesh {
        MeshCleanup.removeSmallComponents(mesh, minTriangles: 20, minFraction: fraction)
    }
}

/// Screen-space projection used for lasso selection in the viewer.
struct ScreenProjector {
    let viewProjection: simd_float4x4
    let cameraPosition: SIMD3<Float>
    let viewportSize: SIMD2<Float>

    /// Screen point in UIKit coordinates (origin top-left) or nil when behind the camera.
    @inline(__always)
    func project(_ p: SIMD3<Float>) -> SIMD2<Float>? {
        let clip = viewProjection * SIMD4<Float>(p.x, p.y, p.z, 1)
        guard clip.w > 1e-6 else { return nil }
        let ndc = SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
        return SIMD2<Float>((ndc.x + 1) * 0.5 * viewportSize.x, (1 - ndc.y) * 0.5 * viewportSize.y)
    }
}

enum LassoSelection {
    /// Triangles whose projected centroid lies inside the polygon.
    /// With `throughModel == false` only triangles facing the camera are taken.
    static func select(mesh: ScanMesh, polygon: [SIMD2<Float>], projector: ScreenProjector, throughModel: Bool) -> [Bool] {
        var result = [Bool](repeating: false, count: mesh.triangleCount)
        guard polygon.count >= 3 else { return result }
        var minP = polygon[0], maxP = polygon[0]
        for p in polygon {
            minP = simd_min(minP, p)
            maxP = simd_max(maxP, p)
        }
        for t in 0..<mesh.triangleCount {
            let (a, b, c) = mesh.corners(t)
            let centroid = (a + b + c) / 3
            if !throughModel {
                let normal = simd_cross(b - a, c - a)
                if simd_dot(normal, projector.cameraPosition - centroid) <= 0 { continue }
            }
            guard let s = projector.project(centroid) else { continue }
            if s.x < minP.x || s.y < minP.y || s.x > maxP.x || s.y > maxP.y { continue }
            result[t] = pointInPolygon(s, polygon)
        }
        return result
    }

    static func pointInPolygon(_ p: SIMD2<Float>, _ polygon: [SIMD2<Float>]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i], pj = polygon[j]
            if (pi.y > p.y) != (pj.y > p.y) {
                let x = (pj.x - pi.x) * (p.y - pi.y) / (pj.y - pi.y) + pi.x
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }
}
