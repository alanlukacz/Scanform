import Foundation
import simd

/// Closes open boundary loops with a triangle fan, e.g. to make a part printable.
enum MeshHoleFiller {
    /// Fills loops whose perimeter is at most `maxPerimeter`. Returns the number of closed holes.
    static func fill(_ mesh: inout ScanMesh, maxPerimeter: Float = .greatestFiniteMagnitude) -> Int {
        guard mesh.triangleCount > 0 else { return 0 }
        let withNormals = mesh.hasNormals, withColors = mesh.hasColors, withUVs = mesh.hasUVs
        var directed = [UInt64: Int](minimumCapacity: mesh.indices.count)
        func key(_ a: UInt32, _ b: UInt32) -> UInt64 { (UInt64(a) << 32) | UInt64(b) }
        for t in 0..<mesh.triangleCount {
            for k in 0..<3 { directed[key(mesh.indices[t * 3 + k], mesh.indices[t * 3 + (k + 1) % 3])] = t * 3 + k }
        }
        var next: [UInt32: [UInt32]] = [:]
        var corner: [UInt64: Int] = [:]
        for (edge, c) in directed {
            let a = UInt32(truncatingIfNeeded: edge >> 32), b = UInt32(truncatingIfNeeded: edge)
            if directed[key(b, a)] == nil {
                next[a, default: []].append(b)
                corner[edge] = c
            }
        }
        // Ragged borders touch themselves in single vertices, so a walk is cut into simple loops
        // every time it returns to a vertex already on the path.
        var loops: [[UInt32]] = []
        for start in next.keys.sorted() {
            while let first = next[start]?.popLast() {
                var path = [start]
                var place: [UInt32: Int] = [start: 0]
                var node = first
                while true {
                    if let index = place[node] {
                        let loop = Array(path[index...])
                        if loop.count >= 3 { loops.append(loop) }
                        for v in path[(index + 1)...] { place[v] = nil }
                        path.removeSubrange((index + 1)...)
                    } else {
                        place[node] = path.count
                        path.append(node)
                    }
                    guard let following = next[node]?.popLast() else { break }
                    node = following
                }
            }
        }
        var closed = 0
        for loop in loops {
            var perimeter: Float = 0
            var center = SIMD3<Float>(repeating: 0)
            var color = SIMD3<Float>(repeating: 0)
            for (i, v) in loop.enumerated() {
                let p = mesh.positions[Int(v)]
                perimeter += simd_distance(p, mesh.positions[Int(loop[(i + 1) % loop.count])])
                center += p
                if withColors { color += mesh.colors[Int(v)] }
            }
            guard perimeter <= maxPerimeter else { continue }
            let middle = UInt32(mesh.positions.count)
            mesh.positions.append(center / Float(loop.count))
            if withNormals { mesh.normals.append(SIMD3<Float>(0, 1, 0)) }
            if withColors { mesh.colors.append(color / Float(loop.count)) }
            for (i, a) in loop.enumerated() {
                let b = loop[(i + 1) % loop.count]
                mesh.indices.append(b)
                mesh.indices.append(a)
                mesh.indices.append(middle)
                if withUVs {
                    let uv = mesh.cornerUVs[corner[key(a, b)] ?? 0]
                    mesh.cornerUVs.append(uv); mesh.cornerUVs.append(uv); mesh.cornerUVs.append(uv)
                }
            }
            closed += 1
        }
        if closed > 0 { mesh.recomputeNormals() }
        return closed
    }
}
