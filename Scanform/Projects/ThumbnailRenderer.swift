import Metal
import SceneKit
import UIKit
import simd

/// Offscreen SceneKit render of a mesh for the project library.
@MainActor
enum ThumbnailRenderer {
    static func render(mesh: ScanMesh, texture: UIImage?, size: CGSize = CGSize(width: 640, height: 480)) -> Data? {
        guard !mesh.isEmpty else { return nil }
        let scene = SCNScene()
        scene.background.contents = UIColor(red: 0.075, green: 0.085, blue: 0.105, alpha: 1)

        let geometry = SceneGeometryBuilder.geometry(for: mesh, mode: .realistic, texture: texture)
        scene.rootNode.addChildNode(SCNNode(geometry: geometry))

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 420
        scene.rootNode.addChildNode(ambient)

        let bounds = mesh.bounds()
        let radius = max(bounds.radius, 0.05)
        let camera = SCNCamera()
        camera.fieldOfView = 40
        camera.zNear = Double(radius * 0.01)
        camera.zFar = Double(radius * 50)
        let cameraNode = SCNNode()
        cameraNode.camera = camera
        let direction = simd_normalize(SIMD3<Float>(0.85, 0.7, 1.0))
        let distance = radius / sin(20 * .pi / 180) * 1.05
        cameraNode.simdPosition = bounds.center + direction * distance
        cameraNode.simdLook(at: bounds.center)
        scene.rootNode.addChildNode(cameraNode)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 800
        key.eulerAngles = SCNVector3(-0.3, 0.25, 0)
        cameraNode.addChildNode(key)

        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode
        let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        return image.jpegData(compressionQuality: 0.82)
    }
}
