import Foundation
import simd

/// Canonical, editable triangle mesh of a scan. Positions are in meters, Y up (ARKit world space).
///
/// * `colors` – optional per-vertex RGB (0…1), same count as `positions`.
/// * `cornerUVs` – optional per-triangle-corner texture coordinates (USD convention, v up),
///   same count as `indices`. Being per corner, they stay valid when triangles are deleted.
struct ScanMesh: Sendable {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var colors: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    var cornerUVs: [SIMD2<Float>] = []

    var vertexCount: Int { positions.count }
    var triangleCount: Int { indices.count / 3 }
    var isEmpty: Bool { indices.isEmpty }
    var hasNormals: Bool { !positions.isEmpty && normals.count == positions.count }
    var hasColors: Bool { !positions.isEmpty && colors.count == positions.count }
    var hasUVs: Bool { !indices.isEmpty && cornerUVs.count == indices.count }

    func bounds() -> BoundingBox {
        BoundingBox(points: positions)
    }

    @inline(__always)
    func corners(_ triangle: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let base = triangle * 3
        return (positions[Int(indices[base])], positions[Int(indices[base + 1])], positions[Int(indices[base + 2])])
    }

    @inline(__always)
    func centroid(_ triangle: Int) -> SIMD3<Float> {
        let (a, b, c) = corners(triangle)
        return (a + b + c) / 3
    }

    @inline(__always)
    func faceNormal(_ triangle: Int) -> SIMD3<Float> {
        let (a, b, c) = corners(triangle)
        return simd_cross(b - a, c - a).safeNormalized()
    }

    func surfaceArea() -> Float {
        var area: Float = 0
        for t in 0..<triangleCount {
            let (a, b, c) = corners(t)
            area += triangleArea(a, b, c)
        }
        return area
    }

    /// Area-weighted vertex normals computed from the triangle winding.
    mutating func recomputeNormals() {
        var accumulated = [SIMD3<Float>](repeating: .zero, count: positions.count)
        positions.withUnsafeBufferPointer { p in
            indices.withUnsafeBufferPointer { idx in
                var i = 0
                while i + 2 < idx.count {
                    let a = Int(idx[i]), b = Int(idx[i + 1]), c = Int(idx[i + 2])
                    let n = simd_cross(p[b] - p[a], p[c] - p[a])
                    accumulated[a] += n
                    accumulated[b] += n
                    accumulated[c] += n
                    i += 3
                }
            }
        }
        normals = accumulated.map { $0.safeNormalized() }
    }

    /// Reverses the winding of every triangle (and keeps corner UVs aligned).
    mutating func flipWinding() {
        var i = 0
        while i + 2 < indices.count {
            indices.swapAt(i + 1, i + 2)
            if hasUVs { cornerUVs.swapAt(i + 1, i + 2) }
            i += 3
        }
        normals = normals.map { -$0 }
    }

    /// Returns a compacted mesh containing only triangles whose flag is `true`.
    func keepingTriangles(_ keep: [Bool]) -> ScanMesh {
        precondition(keep.count == triangleCount)
        var remap = [Int32](repeating: -1, count: positions.count)
        var out = ScanMesh()
        let carryNormals = hasNormals
        let carryColors = hasColors
        let carryUVs = hasUVs
        let kept = keep.reduce(0) { $0 + ($1 ? 1 : 0) }
        out.indices.reserveCapacity(kept * 3)
        if carryUVs { out.cornerUVs.reserveCapacity(kept * 3) }
        for t in 0..<triangleCount where keep[t] {
            for k in 0..<3 {
                let corner = t * 3 + k
                let old = Int(indices[corner])
                if remap[old] < 0 {
                    remap[old] = Int32(out.positions.count)
                    out.positions.append(positions[old])
                    if carryNormals { out.normals.append(normals[old]) }
                    if carryColors { out.colors.append(colors[old]) }
                }
                out.indices.append(UInt32(remap[old]))
                if carryUVs { out.cornerUVs.append(cornerUVs[corner]) }
            }
        }
        return out
    }

    /// Enclosed volume using the divergence theorem with respect to the plane `y = baseY`.
    /// Exact for closed meshes and also for meshes that are open only on that base plane
    /// (typical object scans with the ground removed).
    func enclosedVolume(baseY: Float) -> Float {
        var volume: Float = 0
        for t in 0..<triangleCount {
            let (a, b, c) = corners(t)
            let cross = simd_cross(b - a, c - a)
            let meanHeight = ((a.y - baseY) + (b.y - baseY) + (c.y - baseY)) / 3
            volume += meanHeight * cross.y * 0.5
        }
        return abs(volume)
    }

    static func merged(_ meshes: [ScanMesh]) -> ScanMesh {
        var out = ScanMesh()
        let allColors = meshes.allSatisfy { $0.hasColors }
        let allNormals = meshes.allSatisfy { $0.hasNormals }
        for mesh in meshes {
            let base = UInt32(out.positions.count)
            out.positions.append(contentsOf: mesh.positions)
            if allNormals { out.normals.append(contentsOf: mesh.normals) }
            if allColors { out.colors.append(contentsOf: mesh.colors) }
            out.indices.append(contentsOf: mesh.indices.map { $0 + base })
        }
        if !allNormals { out.recomputeNormals() }
        return out
    }
}
