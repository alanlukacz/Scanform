import SceneKit
import UIKit
import simd

enum CameraPreset: String, CaseIterable, Identifiable {
    case fit, front, side, top, iso

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: return "Całość"
        case .front: return "Przód"
        case .side: return "Bok"
        case .top: return "Góra"
        case .iso: return "3D"
        }
    }

    var systemImage: String {
        switch self {
        case .fit: return "arrow.up.left.and.arrow.down.right"
        case .front: return "square"
        case .side: return "square.lefthalf.filled"
        case .top: return "square.tophalf.filled"
        case .iso: return "cube"
        }
    }

    var direction: SIMD3<Float> {
        switch self {
        case .fit, .iso: return simd_normalize(SIMD3<Float>(0.85, 0.65, 1.0))
        case .front: return SIMD3<Float>(0, 0.08, 1).safeNormalized()
        case .side: return SIMD3<Float>(1, 0.08, 0).safeNormalized()
        case .top: return SIMD3<Float>(0, 1, 0.0001).safeNormalized()
        }
    }
}

/// Owns the SceneKit view used by the editor: model display, overlays, camera and hit testing.
/// One finger rotates, pinch zooms and two fingers pan (SceneKit's turntable camera controller).
@MainActor
final class ModelSceneController: NSObject {
    let view: SCNView
    private let scene = SCNScene()
    private let modelRoot = SCNNode()
    private let overlayRoot = SCNNode()
    private let measurementRoot = SCNNode()
    private let cameraNode = SCNNode()
    private var modelNode: SCNNode?
    private var selectionNode: SCNNode?
    private var boundaryNode: SCNNode?
    private var cropNode: SCNNode?
    private var dimensionNode: SCNNode?
    private var geometryCache: [DisplayMode: SCNGeometry] = [:]
    private var currentMesh: ScanMesh?
    private var currentTexture: UIImage?
    private(set) var bounds = BoundingBox(lower: SIMD3<Float>(repeating: -0.5), upper: SIMD3<Float>(repeating: 0.5))
    private(set) var displayMode: DisplayMode = .realistic

    var onTap: ((CGPoint) -> Void)?

    var cameraControlEnabled: Bool {
        get { view.allowsCameraControl }
        set { view.allowsCameraControl = newValue }
    }

    override init() {
        view = SCNView(frame: .zero)
        super.init()
        view.scene = scene
        view.backgroundColor = Theme.uiViewerBackground
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = false
        view.preferredFramesPerSecond = 60
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        view.defaultCameraController.maximumVerticalAngle = 89
        view.defaultCameraController.minimumVerticalAngle = -89

        scene.rootNode.addChildNode(modelRoot)
        scene.rootNode.addChildNode(overlayRoot)
        scene.rootNode.addChildNode(measurementRoot)

        let camera = SCNCamera()
        camera.fieldOfView = 45
        camera.zNear = 0.001
        camera.zFar = 500
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        view.pointOfView = cameraNode

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 380
        ambient.light?.color = UIColor(white: 0.9, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        // Headlight moving with the camera + a fill light from above.
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 750
        key.eulerAngles = SCNVector3(-0.25, 0.2, 0)
        cameraNode.addChildNode(key)

        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 300
        fill.eulerAngles = SCNVector3(-Float.pi / 2.2, 0, 0)
        scene.rootNode.addChildNode(fill)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        view.addGestureRecognizer(tap)
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onTap?(recognizer.location(in: view))
    }

    // MARK: - Model

    func display(mesh: ScanMesh, texture: UIImage?, mode: DisplayMode, resetCamera: Bool) {
        currentMesh = mesh
        currentTexture = texture
        geometryCache.removeAll()
        bounds = mesh.bounds().isValid ? mesh.bounds() : bounds
        setDisplayMode(mode)
        if resetCamera { apply(preset: .fit, animated: false) }
        updateClipping()
    }

    func setDisplayMode(_ mode: DisplayMode) {
        displayMode = mode
        guard let mesh = currentMesh else { return }
        let geometry: SCNGeometry
        if let cached = geometryCache[mode] {
            geometry = cached
        } else {
            geometry = SceneGeometryBuilder.geometry(for: mesh, mode: mode, texture: currentTexture)
            geometryCache[mode] = geometry
        }
        if let modelNode {
            modelNode.geometry = geometry
        } else {
            let node = SCNNode(geometry: geometry)
            node.categoryBitMask = SceneGeometryBuilder.modelCategory
            modelRoot.addChildNode(node)
            modelNode = node
        }
    }

    // MARK: - Overlays

    func setSelection(_ selection: [Bool]?) {
        selectionNode?.removeFromParentNode()
        selectionNode = nil
        guard let selection, let mesh = currentMesh, let geometry = SceneGeometryBuilder.selectionGeometry(mesh, selection: selection) else { return }
        let node = SCNNode(geometry: geometry)
        node.renderingOrder = 10
        overlayRoot.addChildNode(node)
        selectionNode = node
    }

    func showBoundaries(_ visible: Bool) {
        boundaryNode?.removeFromParentNode()
        boundaryNode = nil
        guard visible, let mesh = currentMesh, let geometry = SceneGeometryBuilder.boundaryGeometry(mesh) else { return }
        let node = SCNNode(geometry: geometry)
        node.renderingOrder = 20
        overlayRoot.addChildNode(node)
        boundaryNode = node
    }

    func showCropBox(_ box: BoundingBox?) {
        cropNode?.removeFromParentNode()
        cropNode = nil
        guard let box, box.isValid else { return }
        let container = SCNNode()
        container.addChildNode(SCNNode(geometry: SceneGeometryBuilder.boxLinesGeometry(box, color: Theme.uiAccent)))
        let size = box.size
        let fillGeometry = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: 0)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = Theme.uiAccent.withAlphaComponent(0.10)
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        fillGeometry.materials = [material]
        let fill = SCNNode(geometry: fillGeometry)
        fill.simdPosition = box.center
        container.addChildNode(fill)
        container.renderingOrder = 30
        overlayRoot.addChildNode(container)
        cropNode = container
    }

    /// Bounding box with width / height / depth labels drawn on the model.
    func showDimensions(_ visible: Bool, unit: LengthUnit) {
        dimensionNode?.removeFromParentNode()
        dimensionNode = nil
        guard visible, bounds.isValid else { return }
        let container = SCNNode()
        container.addChildNode(SCNNode(geometry: SceneGeometryBuilder.boxLinesGeometry(bounds, color: UIColor.white.withAlphaComponent(0.55))))
        let size = bounds.size
        let lower = bounds.lower, upper = bounds.upper
        let labelHeight = max(0.012, bounds.diagonal * 0.035)
        let widthLabel = SceneOverlays.label("Szer. " + Fmt.length(size.x, unit), height: labelHeight)
        widthLabel.simdPosition = SIMD3<Float>((lower.x + upper.x) / 2, lower.y, upper.z)
        let heightLabel = SceneOverlays.label("Wys. " + Fmt.length(size.y, unit), height: labelHeight)
        heightLabel.simdPosition = SIMD3<Float>(upper.x, (lower.y + upper.y) / 2, upper.z)
        let depthLabel = SceneOverlays.label("Głęb. " + Fmt.length(size.z, unit), height: labelHeight)
        depthLabel.simdPosition = SIMD3<Float>(upper.x, lower.y, (lower.z + upper.z) / 2)
        [widthLabel, heightLabel, depthLabel].forEach { container.addChildNode($0) }
        overlayRoot.addChildNode(container)
        dimensionNode = container
    }

    func showMeasurements(_ measurements: [SavedMeasurement], pending: SavedMeasurement?, unit: LengthUnit) {
        measurementRoot.childNodes.forEach { $0.removeFromParentNode() }
        let scale = max(0.01, bounds.diagonal)
        for measurement in measurements {
            measurementRoot.addChildNode(SceneOverlays.measurementNode(measurement, unit: unit, scale: scale, highlighted: false))
        }
        if let pending, !pending.points.isEmpty {
            measurementRoot.addChildNode(SceneOverlays.measurementNode(pending, unit: unit, scale: scale, highlighted: true))
        }
    }

    // MARK: - Camera

    func apply(preset: CameraPreset, animated: Bool = true) {
        let center = bounds.center
        let radius = max(bounds.radius, 0.05)
        let camera = cameraNode.camera
        let fov = Float(camera?.fieldOfView ?? 45) * .pi / 180
        let distance = radius / sin(fov / 2) * 1.12
        let position = center + preset.direction * distance
        let up = preset == .top ? SIMD3<Float>(0, 0, -1) : SIMD3<Float>(0, 1, 0)

        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.45 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        cameraNode.simdPosition = position
        cameraNode.simdLook(at: center, up: up, localFront: SIMD3<Float>(0, 0, -1))
        camera?.orthographicScale = Double(radius * 1.15)
        SCNTransaction.commit()
        view.defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
        updateClipping()
    }

    func setOrthographic(_ orthographic: Bool) {
        cameraNode.camera?.usesOrthographicProjection = orthographic
        cameraNode.camera?.orthographicScale = Double(max(bounds.radius, 0.05) * 1.15)
    }

    private func updateClipping() {
        let radius = Double(max(bounds.radius, 0.05))
        cameraNode.camera?.zNear = max(0.0005, radius * 0.002)
        cameraNode.camera?.zFar = radius * 60 + 10
    }

    // MARK: - Hit testing & projection

    /// World position and triangle index on the model under a screen point.
    func hitTest(_ point: CGPoint) -> (position: SIMD3<Float>, triangle: Int)? {
        let options: [SCNHitTestOption: Any] = [
            .categoryBitMask: SceneGeometryBuilder.modelCategory,
            .searchMode: SCNHitTestSearchMode.closest.rawValue,
            .backFaceCulling: false,
            .ignoreHiddenNodes: true
        ]
        guard let result = view.hitTest(point, options: options).first(where: { $0.node === modelNode }) else { return nil }
        return (result.simdWorldCoordinates, result.faceIndex)
    }

    func screenProjector() -> ScreenProjector? {
        guard let pov = view.pointOfView, let camera = pov.camera else { return nil }
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let projection = simd_float4x4(camera.projectionTransform(withViewportSize: size))
        let viewMatrix = pov.simdWorldTransform.inverse
        return ScreenProjector(
            viewProjection: projection * viewMatrix,
            cameraPosition: pov.simdWorldPosition,
            viewportSize: SIMD2<Float>(Float(size.width), Float(size.height))
        )
    }

    func snapshot() -> UIImage {
        view.snapshot()
    }
}
