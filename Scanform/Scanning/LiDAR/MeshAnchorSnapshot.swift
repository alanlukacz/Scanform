import ARKit
import Metal
import simd

/// Thread-safe copy of an `ARMeshAnchor`'s geometry (the Metal buffers of an anchor are only
/// valid while ARKit owns them, so the data is copied out on every update).
struct MeshAnchorSnapshot: Sendable {
    let id: UUID
    let transform: simd_float4x4
    let vertices: [SIMD3<Float>]
    let normals: [SIMD3<Float>]
    let faces: [UInt32]
    /// Per-face `ARMeshClassification` raw values (empty when classification is off).
    let classes: [UInt8]
    let surfaceArea: Float

    var vertexCount: Int { vertices.count }
    var triangleCount: Int { faces.count / 3 }

    init(anchor: ARMeshAnchor) {
        id = anchor.identifier
        transform = anchor.transform
        let geometry = anchor.geometry
        vertices = Self.readFloat3(geometry.vertices)
        normals = Self.readFloat3(geometry.normals)
        faces = Self.readFaces(geometry.faces)
        if let classification = geometry.classification {
            classes = Self.readBytes(classification)
        } else {
            classes = []
        }

        var area: Float = 0
        var i = 0
        let count = faces.count
        while i + 2 < count {
            let a = Int(faces[i]), b = Int(faces[i + 1]), c = Int(faces[i + 2])
            if a < vertices.count, b < vertices.count, c < vertices.count {
                area += triangleArea(vertices[a], vertices[b], vertices[c])
            }
            i += 3
        }
        surfaceArea = area
    }

    /// World-space vertex position.
    @inline(__always)
    func worldVertex(_ index: Int) -> SIMD3<Float> {
        transform.transformPoint(vertices[index])
    }

    private static func readFloat3(_ source: ARGeometrySource) -> [SIMD3<Float>] {
        let count = source.count
        var out = [SIMD3<Float>]()
        out.reserveCapacity(count)
        let base = source.buffer.contents().advanced(by: source.offset)
        let stride = source.stride
        for i in 0..<count {
            let pointer = base.advanced(by: i * stride)
            out.append(SIMD3<Float>(
                pointer.load(as: Float.self),
                pointer.load(fromByteOffset: 4, as: Float.self),
                pointer.load(fromByteOffset: 8, as: Float.self)
            ))
        }
        return out
    }

    private static func readFaces(_ element: ARGeometryElement) -> [UInt32] {
        let total = element.count * element.indexCountPerPrimitive
        var out = [UInt32]()
        out.reserveCapacity(total)
        let base = element.buffer.contents()
        if element.bytesPerIndex == 2 {
            for i in 0..<total {
                out.append(UInt32(base.load(fromByteOffset: i * 2, as: UInt16.self)))
            }
        } else {
            for i in 0..<total {
                out.append(base.load(fromByteOffset: i * 4, as: UInt32.self))
            }
        }
        return out
    }

    private static func readBytes(_ source: ARGeometrySource) -> [UInt8] {
        let base = source.buffer.contents().advanced(by: source.offset)
        let stride = source.stride
        var out = [UInt8]()
        out.reserveCapacity(source.count)
        for i in 0..<source.count {
            out.append(base.load(fromByteOffset: i * stride, as: UInt8.self))
        }
        return out
    }
}
