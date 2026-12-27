import CoreGraphics
import Foundation
import ModelIO
import simd

struct ImportedModel: Sendable {
    var mesh: ScanMesh
    var textureJPEG: Data?
}

enum ModelImportError: LocalizedError {
    case unsupportedFormat
    case noGeometry

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "Nieobsługiwany format modelu."
        case .noGeometry: return "Model nie zawiera geometrii."
        }
    }
}

/// Loads a USDZ/OBJ model with Model I/O into an editable `ScanMesh`
/// (world transforms applied, UVs and the base-colour texture kept when there is a single texture).
enum ModelImporter {
    static func importModel(at url: URL) throws -> ImportedModel {
        guard MDLAsset.canImportFileExtension(url.pathExtension) else { throw ModelImportError.unsupportedFormat }
        let asset = MDLAsset(url: url)
        asset.loadTextures()
        let meshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
        guard !meshes.isEmpty else { throw ModelImportError.noGeometry }

        var output = ScanMesh()
        var cornerUVs: [SIMD2<Float>] = []
        var uvsComplete = true
        var texture: CGImage?
        var textureIdentity: ObjectIdentifier?
        var multipleTextures = false

        for mesh in meshes {
            guard let positionData = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { continue }
            let normalData = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
            let uvData = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2)
            let world = MDLTransform.globalTransform(with: mesh, atTime: 0)
            let normalMatrix = world.upperLeft3x3.inverse.transpose
            let count = mesh.vertexCount
            let base = UInt32(output.positions.count)

            for i in 0..<count {
                let pointer = positionData.dataStart.advanced(by: i * positionData.stride)
                let local = SIMD3<Float>(
                    pointer.load(as: Float.self),
                    pointer.load(fromByteOffset: 4, as: Float.self),
                    pointer.load(fromByteOffset: 8, as: Float.self)
                )
                output.positions.append(world.transformPoint(local))
                if let normalData {
                    let n = normalData.dataStart.advanced(by: i * normalData.stride)
                    let normal = SIMD3<Float>(n.load(as: Float.self), n.load(fromByteOffset: 4, as: Float.self), n.load(fromByteOffset: 8, as: Float.self))
                    output.normals.append((normalMatrix * normal).safeNormalized())
                } else {
                    output.normals.append(SIMD3<Float>(0, 1, 0))
                }
            }

            var localUVs: [SIMD2<Float>] = []
            if let uvData {
                localUVs.reserveCapacity(count)
                for i in 0..<count {
                    let pointer = uvData.dataStart.advanced(by: i * uvData.stride)
                    localUVs.append(SIMD2<Float>(pointer.load(as: Float.self), pointer.load(fromByteOffset: 4, as: Float.self)))
                }
            } else {
                uvsComplete = false
            }

            let submeshes = (mesh.submeshes as? [MDLSubmesh]) ?? []
            for submesh in submeshes where submesh.geometryType == .triangles {
                let indexBuffer = submesh.indexBuffer(asIndexType: .uInt32)
                let map = indexBuffer.map()
                let bytes = map.bytes
                let indexCount = submesh.indexCount
                for k in 0..<indexCount {
                    let index = bytes.load(fromByteOffset: k * 4, as: UInt32.self)
                    guard Int(index) < count else { continue }
                    output.indices.append(base + index)
                    if !localUVs.isEmpty { cornerUVs.append(localUVs[Int(index)]) }
                }
                if let material = submesh.material,
                   let property = material.property(with: .baseColor),
                   property.type == .texture,
                   let mdlTexture = property.textureSamplerValue?.texture {
                    let identity = ObjectIdentifier(mdlTexture)
                    if textureIdentity == nil {
                        textureIdentity = identity
                        texture = mdlTexture.imageFromTexture()?.takeUnretainedValue()
                    } else if textureIdentity != identity {
                        multipleTextures = true
                    }
                }
            }
        }

        // Keep only complete triangles.
        let validCount = output.indices.count / 3 * 3
        if validCount != output.indices.count { output.indices.removeLast(output.indices.count - validCount) }
        guard output.triangleCount > 0 else { throw ModelImportError.noGeometry }

        var jpeg: Data?
        if uvsComplete, !multipleTextures, cornerUVs.count == output.indices.count, let texture {
            output.cornerUVs = cornerUVs
            jpeg = ImageCoding.jpegData(from: texture, quality: 0.92)
            if jpeg == nil { output.cornerUVs = [] }
        }
        if output.normals.count != output.positions.count { output.recomputeNormals() }
        MeshWelding.joinSeams(&output)
        return ImportedModel(mesh: output, textureJPEG: jpeg)
    }
}
