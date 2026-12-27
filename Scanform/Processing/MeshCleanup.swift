import Foundation
import simd

enum MeshWelding {
    /// Merges vertices that fall into the same grid cell of size `tolerance` and removes
    /// degenerate and duplicated triangles (anchors overlap at their borders).
    static func weld(_ mesh: ScanMesh, tolerance: Float) throws -> ScanMesh {
        let inverse = 1 / max(tolerance, 1e-5)
        var map = [Int64: UInt32](minimumCapacity: mesh.vertexCount)
        var remap = [UInt32](repeating: 0, count: mesh.vertexCount)
        var out = ScanMesh()
        out.positions.reserveCapacity(mesh.vertexCount)
        var normalSums: [SIMD3<Float>] = []
        normalSums.reserveCapacity(mesh.vertexCount)
        let hasNormals = mesh.hasNormals

        for i in 0..<mesh.vertexCount {
            if i & 0xFFFF == 0 { try Task.checkCancellation() }
            let position = mesh.positions[i]
            let key = gridKey(position, inverseCellSize: inverse)
            let normal = hasNormals ? mesh.normals[i] : SIMD3<Float>(repeating: 0)
            if let existing = map[key] {
                remap[i] = existing
                normalSums[Int(existing)] += normal
            } else {
                let index = UInt32(out.positions.count)
                map[key] = index
                remap[i] = index
                out.positions.append(position)
                normalSums.append(normal)
            }
        }

        var seen = Set<TriangleKey>(minimumCapacity: mesh.triangleCount)
        out.indices.reserveCapacity(mesh.indices.count)
        for t in 0..<mesh.triangleCount {
            if t & 0xFFFF == 0 { try Task.checkCancellation() }
            let a = remap[Int(mesh.indices[t * 3])]
            let b = remap[Int(mesh.indices[t * 3 + 1])]
            let c = remap[Int(mesh.indices[t * 3 + 2])]
            if a == b || b == c || a == c { continue }
            if !seen.insert(TriangleKey(a, b, c)).inserted { continue }
            out.indices.append(a)
            out.indices.append(b)
            out.indices.append(c)
        }
        out.normals = normalSums.map { $0.safeNormalized() }
        return compactUnused(out)
    }

    /// Joins vertices duplicated along texture seams (identical position). Texture coordinates are
    /// stored per corner, so they are not affected; without this every seam would look like a hole.
    static func joinSeams(_ mesh: inout ScanMesh) {
        var map = [SIMD3<Float>: UInt32](minimumCapacity: mesh.vertexCount)
        var remap = [UInt32](repeating: 0, count: mesh.vertexCount)
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var colors: [SIMD3<Float>] = []
        let withNormals = mesh.hasNormals, withColors = mesh.hasColors
        for i in 0..<mesh.vertexCount {
            let p = mesh.positions[i]
            if let index = map[p] {
                remap[i] = index
                if withNormals { normals[Int(index)] += mesh.normals[i] }
            } else {
                map[p] = UInt32(positions.count)
                remap[i] = UInt32(positions.count)
                positions.append(p)
                if withNormals { normals.append(mesh.normals[i]) }
                if withColors { colors.append(mesh.colors[i]) }
            }
        }
        mesh.positions = positions
        mesh.normals = normals.map { $0.safeNormalized() }
        mesh.colors = colors
        mesh.indices = mesh.indices.map { remap[Int($0)] }
    }

    /// Drops vertices that are not referenced by any triangle.
    static func compactUnused(_ mesh: ScanMesh) -> ScanMesh {
        mesh.keepingTriangles([Bool](repeating: true, count: mesh.triangleCount))
    }
}

enum MeshCleanup {
    /// Connected component label for every triangle and the triangle count of every component.
    /// With `proximity > 0` vertices closer than roughly that distance are also linked, so pieces of the
    /// same surface that ARKit delivered in different mesh anchors are not treated as separate fragments.
    static func components(_ mesh: ScanMesh, proximity: Float = 0) -> (labels: [Int32], sizes: [Int]) {
        var sets = DisjointSet(count: mesh.vertexCount)
        for t in 0..<mesh.triangleCount {
            let a = Int32(mesh.indices[t * 3])
            sets.union(a, Int32(mesh.indices[t * 3 + 1]))
            sets.union(a, Int32(mesh.indices[t * 3 + 2]))
        }
        if proximity > 0 {
            // Two grids shifted by half a cell: vertices sharing a cell in either grid are linked (approximate proximity).
            let inverse = 1 / proximity
            let shift = SIMD3<Float>(repeating: proximity / 2)
            var gridA = [Int64: Int32](minimumCapacity: mesh.vertexCount)
            var gridB = [Int64: Int32](minimumCapacity: mesh.vertexCount)
            for i in 0..<mesh.vertexCount {
                let p = mesh.positions[i]
                let vertex = Int32(i)
                let keyA = gridKey(p, inverseCellSize: inverse)
                if let other = gridA[keyA] { sets.union(other, vertex) } else { gridA[keyA] = vertex }
                let keyB = gridKey(p + shift, inverseCellSize: inverse)
                if let other = gridB[keyB] { sets.union(other, vertex) } else { gridB[keyB] = vertex }
            }
        }
        var rootToLabel: [Int32: Int32] = [:]
        var labels = [Int32](repeating: 0, count: mesh.triangleCount)
        var sizes: [Int] = []
        for t in 0..<mesh.triangleCount {
            let root = sets.find(Int32(mesh.indices[t * 3]))
            let label: Int32
            if let existing = rootToLabel[root] {
                label = existing
            } else {
                label = Int32(sizes.count)
                rootToLabel[root] = label
                sizes.append(0)
            }
            labels[t] = label
            sizes[Int(label)] += 1
        }
        return (labels, sizes)
    }

    /// Removes floating fragments (LiDAR noise) smaller than the thresholds.
    static func removeSmallComponents(_ mesh: ScanMesh, minTriangles: Int, minFraction: Float) -> ScanMesh {
        guard mesh.triangleCount > 0 else { return mesh }
        let (labels, sizes) = components(mesh, proximity: 0.015)
        guard sizes.count > 1, let largest = sizes.max() else { return mesh }
        let threshold = max(minTriangles, Int(Float(largest) * minFraction))
        let keep = labels.map { sizes[Int($0)] >= threshold }
        if keep.allSatisfy({ $0 }) { return mesh }
        if !keep.contains(true) { return mesh }
        return mesh.keepingTriangles(keep)
    }

    /// Makes the winding agree with the scanner's vertex normals (which point towards the sensor).
    static func orientConsistently(_ mesh: inout ScanMesh) {
        guard mesh.hasNormals, mesh.triangleCount > 0 else { return }
        var agree = 0, disagree = 0
        let step = max(1, mesh.triangleCount / 50_000)
        var t = 0
        while t < mesh.triangleCount {
            let (a, b, c) = mesh.corners(t)
            let faceNormal = simd_cross(b - a, c - a)
            let base = t * 3
            let vertexNormal = mesh.normals[Int(mesh.indices[base])] + mesh.normals[Int(mesh.indices[base + 1])] + mesh.normals[Int(mesh.indices[base + 2])]
            if simd_dot(faceNormal, vertexNormal) >= 0 { agree += 1 } else { disagree += 1 }
            t += step
        }
        if disagree > agree { mesh.flipWinding() }
    }
}

enum MeshSimplifier {
    /// Vertex-clustering simplification for very large meshes (keeps the shape, reduces density).
    static func simplify(_ mesh: ScanMesh, targetTriangles: Int) throws -> ScanMesh {
        let area = mesh.surfaceArea()
        guard area > 0, targetTriangles > 0 else { return mesh }
        var cell = sqrt(2 * area / Float(targetTriangles))
        var result = try cluster(mesh, cellSize: cell)
        var attempts = 0
        while result.triangleCount > Int(Double(targetTriangles) * 1.15) && attempts < 4 {
            cell *= 1.25
            result = try cluster(mesh, cellSize: cell)
            attempts += 1
        }
        return result
    }

    static func cluster(_ mesh: ScanMesh, cellSize: Float) throws -> ScanMesh {
        let inverse = 1 / cellSize
        var map = [Int64: UInt32](minimumCapacity: mesh.vertexCount / 2)
        var remap = [UInt32](repeating: 0, count: mesh.vertexCount)
        var sums: [SIMD3<Float>] = []
        var normalSums: [SIMD3<Float>] = []
        var counts: [Float] = []
        let hasNormals = mesh.hasNormals
        for i in 0..<mesh.vertexCount {
            if i & 0xFFFF == 0 { try Task.checkCancellation() }
            let key = gridKey(mesh.positions[i], inverseCellSize: inverse)
            if let index = map[key] {
                remap[i] = index
                sums[Int(index)] += mesh.positions[i]
                if hasNormals { normalSums[Int(index)] += mesh.normals[i] }
                counts[Int(index)] += 1
            } else {
                let index = UInt32(sums.count)
                map[key] = index
                remap[i] = index
                sums.append(mesh.positions[i])
                normalSums.append(hasNormals ? mesh.normals[i] : SIMD3<Float>(0, 1, 0))
                counts.append(1)
            }
        }
        var out = ScanMesh()
        out.positions = zip(sums, counts).map { $0 / $1 }
        out.normals = normalSums.map { $0.safeNormalized() }
        var seen = Set<TriangleKey>(minimumCapacity: mesh.triangleCount / 2)
        for t in 0..<mesh.triangleCount {
            let a = remap[Int(mesh.indices[t * 3])]
            let b = remap[Int(mesh.indices[t * 3 + 1])]
            let c = remap[Int(mesh.indices[t * 3 + 2])]
            if a == b || b == c || a == c { continue }
            if !seen.insert(TriangleKey(a, b, c)).inserted { continue }
            out.indices.append(contentsOf: [a, b, c])
        }
        return MeshWelding.compactUnused(out)
    }
}

enum MeshSmoothing {
    /// Taubin λ|μ smoothing: removes LiDAR noise without the shrinking of plain Laplacian smoothing.
    /// Boundary vertices stay fixed so open borders do not retract.
    static func taubin(_ mesh: inout ScanMesh, iterations: Int, lambda: Float = 0.5, mu: Float = -0.53, progress: ((Double) -> Void)? = nil) throws {
        let vertexCount = mesh.vertexCount
        guard vertexCount > 0, iterations > 0 else { return }

        // CSR adjacency (each interior neighbour appears twice – once per incident triangle – which is fine for averaging).
        var degree = [Int32](repeating: 0, count: vertexCount + 1)
        for index in mesh.indices { degree[Int(index)] += 2 }
        var offsets = [Int32](repeating: 0, count: vertexCount + 1)
        for i in 0..<vertexCount { offsets[i + 1] = offsets[i] + degree[i] }
        var cursor = offsets
        var neighbours = [Int32](repeating: 0, count: Int(offsets[vertexCount]))
        func link(_ from: Int, _ to: Int) {
            neighbours[Int(cursor[from])] = Int32(to)
            cursor[from] += 1
        }
        for t in 0..<mesh.triangleCount {
            let a = Int(mesh.indices[t * 3]), b = Int(mesh.indices[t * 3 + 1]), c = Int(mesh.indices[t * 3 + 2])
            link(a, b)
            link(a, c)
            link(b, a)
            link(b, c)
            link(c, a)
            link(c, b)
        }
        let fixed = MeshTopology.boundaryVertexMask(mesh)

        var current = mesh.positions
        var next = current
        func step(_ factor: Float) {
            current.withUnsafeBufferPointer { source in
                next.withUnsafeMutableBufferPointer { target in
                    neighbours.withUnsafeBufferPointer { adjacency in
                        offsets.withUnsafeBufferPointer { offs in
                            for i in 0..<vertexCount {
                                let start = Int(offs[i]), end = Int(offs[i + 1])
                                if fixed[i] || end == start {
                                    target[i] = source[i]
                                    continue
                                }
                                var sum = SIMD3<Float>(repeating: 0)
                                for k in start..<end { sum += source[Int(adjacency[k])] }
                                let average = sum / Float(end - start)
                                target[i] = source[i] + factor * (average - source[i])
                            }
                        }
                    }
                }
            }
            swap(&current, &next)
        }

        for iteration in 0..<iterations {
            try Task.checkCancellation()
            step(lambda)
            step(mu)
            progress?(Double(iteration + 1) / Double(iterations))
        }
        mesh.positions = current
    }
}
