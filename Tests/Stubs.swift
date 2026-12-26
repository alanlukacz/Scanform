// Minimal stand-ins for types whose real versions need ARKit, so the actual MeshProcessor can be tested.
import Foundation
import simd

struct MeshAnchorSnapshot: Sendable {
    let id = UUID()
    let transform: simd_float4x4
    let vertices: [SIMD3<Float>]
    let normals: [SIMD3<Float>]
    let faces: [UInt32]
    var vertexCount: Int { vertices.count }
}

struct MeshScanOptions: Sendable {
    var useTargetRegion = true
    var removeGround = true
    var smoothingIterations = 2
    var weldTolerance: Float = 0.002
    var minComponentTriangles = 30
    var minComponentFraction: Float = 0.08
    var triangleBudget = 600_000
    var textureEnabled = true
    var atlasSize = 4096
    var maxTexelsPerCell = 20
}
