import SceneKit
import UIKit
import simd

enum DisplayMode: String, CaseIterable, Identifiable {
    case realistic, solid, wireframe, points

    var id: String { rawValue }

    var title: String {
        switch self {
        case .realistic: return "Model"
        case .solid: return "Bryła"
        case .wireframe: return "Siatka"
        case .points: return "Punkty"
        }
    }

    var systemImage: String {
        switch self {
        case .realistic: return "cube.fill"
        case .solid: return "cube"
        case .wireframe: return "square.grid.3x3"
        case .points: return "circle.grid.3x3.fill"
        }
    }
}

/// Converts a `ScanMesh` into SceneKit geometry for every display mode and builds overlay geometry.
enum SceneGeometryBuilder {
    static let modelCategory = 1 << 1

    /// SceneKit's texture coordinate origin, detected from SCNPlane's own texture coordinates
    /// (top vertex has v = 0 when the origin is at the top-left, as in Metal/UIKit).
    static let flipsTextureV: Bool = {
        let plane = SCNPlane(width: 1, height: 1)
        guard let vertexSource = plane.sources(for: .vertex).first,
              let uvSource = plane.sources(for: .texcoord).first,
              vertexSource.usesFloatComponents, uvSource.usesFloatComponents,
              vertexSource.bytesPerComponent == 4, uvSource.bytesPerComponent == 4 else { return true }
        let count = min(vertexSource.vectorCount, uvSource.vectorCount)
        var topIndex = 0
        var topY = -Float.greatestFiniteMagnitude
        vertexSource.data.withUnsafeBytes { raw in
            for i in 0..<count {
                let y = raw.loadUnaligned(fromByteOffset: vertexSource.dataOffset + i * vertexSource.dataStride + 4, as: Float.self)
                if y > topY { topY = y; topIndex = i }
            }
        }
        let v: Float = uvSource.data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: uvSource.dataOffset + topIndex * uvSource.dataStride + 4, as: Float.self)
        }
        return v < 0.5
    }()

    static func geometry(for mesh: ScanMesh, mode: DisplayMode, texture: UIImage?) -> SCNGeometry {
        switch mode {
        case .realistic:
            if let texture, mesh.hasUVs { return texturedGeometry(mesh, texture: texture) }
            if mesh.hasColors { return indexedGeometry(mesh, colors: true, material: colorMaterial()) }
            return indexedGeometry(mesh, colors: false, material: solidMaterial())
        case .solid:
            return indexedGeometry(mesh, colors: false, material: solidMaterial())
        case .wireframe:
            return indexedGeometry(mesh, colors: false, material: wireframeMaterial())
        case .points:
            return pointGeometry(mesh)
        }
    }

    // MARK: Sources

    static func vectorSource(_ vectors: [SIMD3<Float>], semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
        let packed = ScanMesh.pack3(vectors)
        let data = packed.withUnsafeBytes { Data($0) }
        return SCNGeometrySource(
            data: data,
            semantic: semantic,
            vectorCount: vectors.count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: 4,
            dataOffset: 0,
            dataStride: 12
        )
    }

    static func element(_ indices: [UInt32], primitive: SCNGeometryPrimitiveType) -> SCNGeometryElement {
        let data = indices.withUnsafeBytes { Data($0) }
        let count: Int
        switch primitive {
        case .triangles: count = indices.count / 3
        case .line: count = indices.count / 2
        case .point: count = indices.count
        default: count = indices.count / 3
        }
        return SCNGeometryElement(data: data, primitiveType: primitive, primitiveCount: count, bytesPerIndex: 4)
    }

    // MARK: Geometry

    static func indexedGeometry(_ mesh: ScanMesh, colors: Bool, material: SCNMaterial) -> SCNGeometry {
        var sources = [vectorSource(mesh.positions, semantic: .vertex)]
        if mesh.hasNormals { sources.append(vectorSource(mesh.normals, semantic: .normal)) }
        if colors && mesh.hasColors { sources.append(vectorSource(mesh.colors, semantic: .color)) }
        let geometry = SCNGeometry(sources: sources, elements: [element(mesh.indices, primitive: .triangles)])
        geometry.materials = [material]
        return geometry
    }

    /// Unwelded geometry (one vertex per triangle corner) because UVs are per corner.
    static func texturedGeometry(_ mesh: ScanMesh, texture: UIImage) -> SCNGeometry {
        let count = mesh.indices.count
        var positions = [Float]()
        var normals = [Float]()
        var uvs = [Float]()
        positions.reserveCapacity(count * 3)
        normals.reserveCapacity(count * 3)
        uvs.reserveCapacity(count * 2)
        let flip = flipsTextureV
        let hasNormals = mesh.hasNormals
        for k in 0..<count {
            let vertex = Int(mesh.indices[k])
            let p = mesh.positions[vertex]
            positions.append(p.x); positions.append(p.y); positions.append(p.z)
            let n = hasNormals ? mesh.normals[vertex] : SIMD3<Float>(0, 1, 0)
            normals.append(n.x); normals.append(n.y); normals.append(n.z)
            let uv = mesh.cornerUVs[k]
            uvs.append(uv.x)
            uvs.append(flip ? 1 - uv.y : uv.y)
        }
        let positionSource = SCNGeometrySource(data: positions.withUnsafeBytes { Data($0) }, semantic: .vertex, vectorCount: count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let normalSource = SCNGeometrySource(data: normals.withUnsafeBytes { Data($0) }, semantic: .normal, vectorCount: count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let uvSource = SCNGeometrySource(data: uvs.withUnsafeBytes { Data($0) }, semantic: .texcoord, vectorCount: count, usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8)
        let sequential = (0..<UInt32(count)).map { $0 }
        let geometry = SCNGeometry(sources: [positionSource, normalSource, uvSource], elements: [element(sequential, primitive: .triangles)])
        geometry.materials = [textureMaterial(texture)]
        return geometry
    }

    static func pointGeometry(_ mesh: ScanMesh) -> SCNGeometry {
        var sources = [vectorSource(mesh.positions, semantic: .vertex)]
        if mesh.hasColors { sources.append(vectorSource(mesh.colors, semantic: .color)) }
        let pointElement = element((0..<UInt32(mesh.vertexCount)).map { $0 }, primitive: .point)
        pointElement.pointSize = 4
        pointElement.minimumPointScreenSpaceRadius = 1.5
        pointElement.maximumPointScreenSpaceRadius = 5
        let geometry = SCNGeometry(sources: sources, elements: [pointElement])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = mesh.hasColors ? UIColor.white : Theme.uiAccent
        geometry.materials = [material]
        return geometry
    }

    /// Red lines along open borders – visualises holes / missing fragments.
    static func boundaryGeometry(_ mesh: ScanMesh) -> SCNGeometry? {
        let edges = MeshTopology.boundaryEdges(mesh)
        guard !edges.isEmpty else { return nil }
        var indices: [UInt32] = []
        indices.reserveCapacity(edges.count * 2)
        for (a, b) in edges {
            indices.append(a)
            indices.append(b)
        }
        let geometry = SCNGeometry(sources: [vectorSource(mesh.positions, semantic: .vertex)], elements: [element(indices, primitive: .line)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = Theme.uiDanger
        material.readsFromDepthBuffer = false
        geometry.materials = [material]
        return geometry
    }

    /// Highlighted selected triangles, slightly offset along the normals to avoid z-fighting.
    static func selectionGeometry(_ mesh: ScanMesh, selection: [Bool]) -> SCNGeometry? {
        var indices: [UInt32] = []
        for t in 0..<min(selection.count, mesh.triangleCount) where selection[t] {
            indices.append(mesh.indices[t * 3])
            indices.append(mesh.indices[t * 3 + 1])
            indices.append(mesh.indices[t * 3 + 2])
        }
        guard !indices.isEmpty else { return nil }
        let offset: Float = max(0.0008, mesh.bounds().diagonal * 0.0008)
        let shifted: [SIMD3<Float>]
        if mesh.hasNormals {
            shifted = zip(mesh.positions, mesh.normals).map { $0 + $1 * offset }
        } else {
            shifted = mesh.positions
        }
        let geometry = SCNGeometry(sources: [vectorSource(shifted, semantic: .vertex)], elements: [element(indices, primitive: .triangles)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = Theme.uiDanger.withAlphaComponent(0.6)
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.blendMode = .alpha
        geometry.materials = [material]
        return geometry
    }

    static func boxLinesGeometry(_ box: BoundingBox, color: UIColor) -> SCNGeometry {
        let corners = box.corners
        let indices: [UInt32] = [0, 1, 1, 2, 2, 3, 3, 0, 4, 5, 5, 6, 6, 7, 7, 4, 0, 4, 1, 5, 2, 6, 3, 7]
        let geometry = SCNGeometry(sources: [vectorSource(corners, semantic: .vertex)], elements: [element(indices, primitive: .line)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        material.readsFromDepthBuffer = false
        geometry.materials = [material]
        return geometry
    }

    // MARK: Materials

    static func textureMaterial(_ image: UIImage) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.diffuse.mipFilter = .none
        material.diffuse.minificationFilter = .linear
        material.diffuse.magnificationFilter = .linear
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        material.isDoubleSided = true
        return material
    }

    static func colorMaterial() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor.white
        material.isDoubleSided = true
        return material
    }

    static func solidMaterial() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = UIColor(white: 0.80, alpha: 1)
        material.specular.contents = UIColor(white: 0.18, alpha: 1)
        material.shininess = 0.25
        material.isDoubleSided = true
        return material
    }

    static func wireframeMaterial() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = Theme.uiAccent
        material.fillMode = .lines
        material.isDoubleSided = true
        return material
    }
}
