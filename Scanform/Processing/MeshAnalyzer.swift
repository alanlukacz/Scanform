import Foundation
import simd

/// Geometry statistics computed after processing or editing.
struct MeshAnalysisReport: Codable, Hashable, Sendable {
    var vertexCount: Int
    var triangleCount: Int
    var bounds: BoundingBox
    var surfaceArea: Float
    /// Enclosed volume relative to the lowest point (see `ScanMesh.enclosedVolume`).
    var volume: Float
    var isWatertight: Bool
    var boundaryEdgeCount: Int
    /// Number of open boundary loops (holes / missing fragments). The biggest loop is usually
    /// the natural border of the scan (e.g. the removed ground), so it is reported separately.
    var boundaryLoopCount: Int
    var largestLoopPerimeter: Float
    var holeCount: Int
    /// Minimal-area footprint rectangle on the ground plane (true width/length regardless of rotation).
    var footprintWidth: Float
    var footprintLength: Float
    var footprintAngle: Float

    var size: SIMD3<Float> { bounds.size }
}

enum MeshTopology {
    /// Number of triangles using each undirected edge.
    static func edgeUse(_ mesh: ScanMesh) -> [UInt64: UInt8] {
        var counts = [UInt64: UInt8](minimumCapacity: mesh.indices.count / 2 + 1)
        func bump(_ key: UInt64) {
            let value = counts[key, default: 0]
            counts[key] = value == UInt8.max ? value : value + 1
        }
        for t in 0..<mesh.triangleCount {
            let a = mesh.indices[t * 3], b = mesh.indices[t * 3 + 1], c = mesh.indices[t * 3 + 2]
            bump(edgeKey(a, b))
            bump(edgeKey(b, c))
            bump(edgeKey(c, a))
        }
        return counts
    }

    /// Edges used by exactly one triangle – borders of holes and of the scan.
    static func boundaryEdges(_ mesh: ScanMesh) -> [(UInt32, UInt32)] {
        edgeUse(mesh).compactMap { key, count in
            count == 1 ? (UInt32(truncatingIfNeeded: key >> 32), UInt32(truncatingIfNeeded: key & 0xFFFF_FFFF)) : nil
        }
    }

    static func boundaryVertexMask(_ mesh: ScanMesh) -> [Bool] {
        var mask = [Bool](repeating: false, count: mesh.vertexCount)
        for (a, b) in boundaryEdges(mesh) {
            mask[Int(a)] = true
            mask[Int(b)] = true
        }
        return mask
    }

    struct BoundaryLoop {
        var edgeCount: Int
        var perimeter: Float
    }

    /// Groups boundary edges into connected loops (each loop ≈ one hole or open border).
    static func boundaryLoops(_ mesh: ScanMesh, edges: [(UInt32, UInt32)]) -> [BoundaryLoop] {
        guard !edges.isEmpty else { return [] }
        var localIndex: [UInt32: Int32] = [:]
        func local(_ vertex: UInt32) -> Int32 {
            if let existing = localIndex[vertex] { return existing }
            let index = Int32(localIndex.count)
            localIndex[vertex] = index
            return index
        }
        let pairs = edges.map { (local($0.0), local($0.1)) }
        var sets = DisjointSet(count: localIndex.count)
        for (a, b) in pairs { sets.union(a, b) }
        var loops: [Int32: BoundaryLoop] = [:]
        for (i, edge) in edges.enumerated() {
            let root = sets.find(pairs[i].0)
            let length = simd_distance(mesh.positions[Int(edge.0)], mesh.positions[Int(edge.1)])
            var loop = loops[root] ?? BoundaryLoop(edgeCount: 0, perimeter: 0)
            loop.edgeCount += 1
            loop.perimeter += length
            loops[root] = loop
        }
        return Array(loops.values)
    }
}

enum MeshAnalyzer {
    static func analyze(_ mesh: ScanMesh) -> MeshAnalysisReport {
        let bounds = mesh.bounds()
        let area = mesh.surfaceArea()
        let volume = mesh.isEmpty ? 0 : mesh.enclosedVolume(baseY: bounds.lower.y)
        let edgeUse = MeshTopology.edgeUse(mesh)
        var boundary: [(UInt32, UInt32)] = []
        var nonManifold = 0
        for (key, count) in edgeUse {
            if count == 1 {
                boundary.append((UInt32(truncatingIfNeeded: key >> 32), UInt32(truncatingIfNeeded: key & 0xFFFF_FFFF)))
            } else if count > 2 {
                nonManifold += 1
            }
        }
        let loops = MeshTopology.boundaryLoops(mesh, edges: boundary).sorted { $0.perimeter > $1.perimeter }
        // Tiny loops (≤ 4 edges) are triangulation artefacts rather than missing fragments.
        let meaningful = loops.filter { $0.edgeCount > 4 }
        let holes = max(0, meaningful.count - 1)
        let footprint = footprintRectangle(mesh)
        return MeshAnalysisReport(
            vertexCount: mesh.vertexCount,
            triangleCount: mesh.triangleCount,
            bounds: bounds,
            surfaceArea: area,
            volume: volume,
            isWatertight: boundary.isEmpty && nonManifold == 0 && !mesh.isEmpty,
            boundaryEdgeCount: boundary.count,
            boundaryLoopCount: loops.count,
            largestLoopPerimeter: loops.first?.perimeter ?? 0,
            holeCount: holes,
            footprintWidth: footprint.width,
            footprintLength: footprint.length,
            footprintAngle: footprint.angle
        )
    }

    /// Minimum-area bounding rectangle of the ground projection (convex hull + rotating calipers).
    static func footprintRectangle(_ mesh: ScanMesh) -> (width: Float, length: Float, angle: Float) {
        guard mesh.vertexCount >= 3 else { return (0, 0, 0) }
        let step = max(1, mesh.vertexCount / 40_000)
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(mesh.vertexCount / step + 1)
        var i = 0
        while i < mesh.vertexCount {
            let p = mesh.positions[i]
            points.append(SIMD2<Float>(p.x, p.z))
            i += step
        }
        let hull = convexHull(points)
        guard hull.count >= 3 else {
            let box = mesh.bounds()
            return (min(box.size.x, box.size.z), max(box.size.x, box.size.z), 0)
        }
        var best = (area: Float.greatestFiniteMagnitude, width: Float(0), length: Float(0), angle: Float(0))
        for k in 0..<hull.count {
            let edge = hull[(k + 1) % hull.count] - hull[k]
            let length = simd_length(edge)
            guard length > 1e-6 else { continue }
            let dir = edge / length
            let perp = SIMD2<Float>(-dir.y, dir.x)
            var minU = Float.greatestFiniteMagnitude, maxU = -Float.greatestFiniteMagnitude
            var minV = Float.greatestFiniteMagnitude, maxV = -Float.greatestFiniteMagnitude
            for p in hull {
                let u = simd_dot(p, dir), v = simd_dot(p, perp)
                minU = min(minU, u); maxU = max(maxU, u)
                minV = min(minV, v); maxV = max(maxV, v)
            }
            let a = maxU - minU, b = maxV - minV
            if a * b < best.area {
                best = (a * b, min(a, b), max(a, b), atan2(dir.y, dir.x))
            }
        }
        return (best.width, best.length, best.angle)
    }

    /// Andrew's monotone chain.
    static func convexHull(_ input: [SIMD2<Float>]) -> [SIMD2<Float>] {
        let points = input.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard points.count >= 3 else { return points }
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [SIMD2<Float>] = []
        for p in points {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [SIMD2<Float>] = []
        for p in points.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        lower.removeLast()
        upper.removeLast()
        return lower + upper
    }
}
