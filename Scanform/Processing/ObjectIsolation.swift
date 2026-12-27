import Foundation
import simd

/// Separates the scanned object from the surface it stands on.
enum ObjectIsolation {
    /// Height of the supporting surface measured on the model itself, from flat triangles near the
    /// edge of the box (the object is in the middle). Falls back to the height estimated when the box was placed.
    static func groundHeight(_ mesh: ScanMesh, region: TargetRegion) -> Float {
        var heights: [Float] = []
        let border: Float = 0.03
        for t in 0..<mesh.triangleCount {
            let c = mesh.centroid(t)
            guard abs(c.y - region.groundHeight) < 0.025, mesh.faceNormal(t).y > 0.9 else { continue }
            let local = region.toLocal(c)
            guard abs(local.x) > region.size.x / 2 - border || abs(local.z) > region.size.z / 2 - border else { continue }
            heights.append(c.y)
        }
        guard heights.count > 40 else { return region.groundHeight }
        heights.sort()
        return heights[heights.count / 2]
    }

    /// Keeps the part of a fused surface that belongs to the object.
    static func isolate(_ mesh: ScanMesh, region: TargetRegion, removeGround: Bool) -> ScanMesh {
        let ground = removeGround ? groundHeight(mesh, region: region) : region.groundHeight - 0.03
        var keep = [Bool](repeating: false, count: mesh.triangleCount)
        for t in 0..<mesh.triangleCount {
            let c = mesh.centroid(t)
            let local = region.toLocal(c)
            guard abs(local.x) <= region.size.x / 2 + 0.01, abs(local.z) <= region.size.z / 2 + 0.01, local.y <= region.size.y + 0.01 else { continue }
            if removeGround {
                let height = c.y - ground
                if height < 0.003 { continue }
                // Where the part touches the table the sensor sees a small ramp instead of a sharp
                // corner; leaving it would enlarge the overall dimensions by a few millimetres.
                if height < 0.008 && mesh.faceNormal(t).y > 0.3 { continue }
            }
            keep[t] = true
        }
        return mesh.keepingTriangles(keep)
    }
}
