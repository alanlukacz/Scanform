import Foundation
import simd

extension SIMD4 where Scalar == Float {
    @inline(__always) var xyz: SIMD3<Float> { SIMD3<Float>(x, y, z) }
}

extension simd_float4x4 {
    @inline(__always) var translation: SIMD3<Float> { columns.3.xyz }

    var upperLeft3x3: simd_float3x3 {
        simd_float3x3(columns.0.xyz, columns.1.xyz, columns.2.xyz)
    }

    @inline(__always) func transformPoint(_ point: SIMD3<Float>) -> SIMD3<Float> {
        let result = self * SIMD4<Float>(point.x, point.y, point.z, 1)
        return SIMD3<Float>(result.x, result.y, result.z)
    }

    @inline(__always) func transformDirection(_ direction: SIMD3<Float>) -> SIMD3<Float> {
        let result = self * SIMD4<Float>(direction.x, direction.y, direction.z, 0)
        return SIMD3<Float>(result.x, result.y, result.z)
    }
}

extension SIMD3 where Scalar == Float {
    @inline(__always) func safeNormalized(fallback: SIMD3<Float> = SIMD3<Float>(0, 1, 0)) -> SIMD3<Float> {
        let length = simd_length(self)
        return length > 1e-12 ? self / length : fallback
    }
}

@inline(__always)
func triangleArea(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> Float {
    0.5 * simd_length(simd_cross(b - a, c - a))
}

/// Area of a (roughly planar) 3D polygon using Newell's method.
func polygonArea3D(_ points: [SIMD3<Float>]) -> Float {
    guard points.count >= 3 else { return 0 }
    var normal = SIMD3<Float>(repeating: 0)
    for i in 0..<points.count {
        let current = points[i]
        let next = points[(i + 1) % points.count]
        normal += simd_cross(current, next)
    }
    return 0.5 * simd_length(normal)
}

/// Packs a quantized grid coordinate into a single key (21 bits per axis).
@inline(__always)
func gridKey(_ point: SIMD3<Float>, inverseCellSize: Float) -> Int64 {
    let offset: Int64 = 1 << 20
    let x = (Int64((point.x * inverseCellSize).rounded(.down)) + offset) & 0x1F_FFFF
    let y = (Int64((point.y * inverseCellSize).rounded(.down)) + offset) & 0x1F_FFFF
    let z = (Int64((point.z * inverseCellSize).rounded(.down)) + offset) & 0x1F_FFFF
    return x | (y << 21) | (z << 42)
}

/// Unordered triangle key used to remove duplicate faces.
struct TriangleKey: Hashable {
    let a: UInt32
    let b: UInt32
    let c: UInt32

    init(_ i0: UInt32, _ i1: UInt32, _ i2: UInt32) {
        var values = (i0, i1, i2)
        if values.0 > values.1 { swap(&values.0, &values.1) }
        if values.1 > values.2 { swap(&values.1, &values.2) }
        if values.0 > values.1 { swap(&values.0, &values.1) }
        a = values.0
        b = values.1
        c = values.2
    }
}

@inline(__always)
func edgeKey(_ a: UInt32, _ b: UInt32) -> UInt64 {
    a < b ? (UInt64(a) << 32) | UInt64(b) : (UInt64(b) << 32) | UInt64(a)
}

/// Union–find with path halving, used for connected components.
struct DisjointSet {
    private var parent: [Int32]

    init(count: Int) {
        parent = (0..<count).map { Int32($0) }
    }

    mutating func find(_ x: Int32) -> Int32 {
        var node = x
        while parent[Int(node)] != node {
            let grand = parent[Int(parent[Int(node)])]
            parent[Int(node)] = grand
            node = grand
        }
        return node
    }

    mutating func union(_ a: Int32, _ b: Int32) {
        let rootA = find(a)
        let rootB = find(b)
        if rootA != rootB { parent[Int(rootB)] = rootA }
    }
}
