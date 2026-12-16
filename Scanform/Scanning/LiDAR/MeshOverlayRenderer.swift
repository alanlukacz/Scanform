import ARKit
import RealityKit
import UIKit

/// Live visualisation of the reconstructed LiDAR mesh on top of the camera image.
/// Mesh resources are regenerated in throttled batches to keep the frame rate and the
/// temperature of the device under control.
@MainActor
final class MeshOverlayRenderer {
    private let root: AnchorEntity
    private var entities: [UUID: ModelEntity] = [:]
    private var pending: [UUID: MeshAnchorSnapshot] = [:]
    private var material: UnlitMaterial

    var style: LiveMeshStyle {
        didSet {
            guard oldValue != style else { return }
            material = Self.makeMaterial(style)
            for entity in entities.values {
                entity.model?.materials = [material]
            }
        }
    }

    var isVisible: Bool = true {
        didSet { root.isEnabled = isVisible }
    }

    var pendingCount: Int { pending.count }

    init(arView: ARView, style: LiveMeshStyle) {
        self.style = style
        self.material = Self.makeMaterial(style)
        self.root = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
        arView.scene.addAnchor(root)
    }

    func enqueue(_ snapshot: MeshAnchorSnapshot) {
        pending[snapshot.id] = snapshot
    }

    func remove(_ id: UUID) {
        pending[id] = nil
        entities.removeValue(forKey: id)?.removeFromParent()
    }

    func reset() {
        pending.removeAll()
        for entity in entities.values { entity.removeFromParent() }
        entities.removeAll()
    }

    /// Regenerates at most `limit` anchor meshes.
    func flush(limit: Int) {
        guard !pending.isEmpty else { return }
        var processed = 0
        for (id, snapshot) in pending {
            if processed >= limit { break }
            pending[id] = nil
            processed += 1
            guard snapshot.triangleCount > 0 else { continue }

            var descriptor = MeshDescriptor(name: "lidar")
            descriptor.positions = MeshBuffers.Positions(snapshot.vertices)
            descriptor.primitives = .triangles(snapshot.faces)
            guard let resource = try? MeshResource.generate(from: [descriptor]) else { continue }

            if let entity = entities[id] {
                entity.model = ModelComponent(mesh: resource, materials: [material])
                entity.transform = Transform(matrix: snapshot.transform)
            } else {
                let entity = ModelEntity(mesh: resource, materials: [material])
                entity.transform = Transform(matrix: snapshot.transform)
                root.addChild(entity)
                entities[id] = entity
            }
        }
    }

    private static func makeMaterial(_ style: LiveMeshStyle) -> UnlitMaterial {
        var material = UnlitMaterial(color: Theme.uiAccent)
        switch style {
        case .fill:
            material.blending = .transparent(opacity: .init(floatLiteral: 0.33))
        case .wireframe:
            if #available(iOS 18.0, *) {
                material.blending = .transparent(opacity: .init(floatLiteral: 0.85))
                material.triangleFillMode = .lines
            } else {
                // Line rendering of UnlitMaterial requires iOS 18 – use a lighter fill on iOS 17.
                material.blending = .transparent(opacity: .init(floatLiteral: 0.18))
            }
        }
        return material
    }
}
