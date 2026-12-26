import ARKit
import AVFoundation
import Combine
import RealityKit
import SwiftUI
import UIKit

/// Drives a LiDAR mesh scan (Object / Space / Custom / Room-mesh modes):
/// AR session, live mesh preview, quality & coverage feedback, pause/resume, processing and saving.
@MainActor
final class MeshScanViewModel: NSObject, ObservableObject {
    enum Phase: Equatable {
        case starting
        case placingTarget
        case ready
        case scanning
        case paused
        case processing
        case completed(UUID)
    }

    let launch: ScanLaunch
    let arView: ARView

    @Published private(set) var phase: Phase = .starting
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var quality = ScanQualityReport.initial
    @Published private(set) var coverage = CoverageSnapshot.empty
    @Published private(set) var vertexCount = 0
    @Published private(set) var triangleCount = 0
    @Published private(set) var scannedArea: Float = 0
    @Published private(set) var keyframeCount = 0
    @Published private(set) var hint: String? = nil
    @Published private(set) var warning: String? = nil
    @Published private(set) var processingStage = ""
    @Published private(set) var processingProgress: Double = 0
    @Published var alertMessage: String? = nil
    @Published var region: TargetRegion? = nil {
        didSet { regionDidChange() }
    }
    @Published var meshVisible = true {
        didSet {
            overlay.isVisible = meshVisible && fusion == nil
            fusedAnchor?.isEnabled = meshVisible
        }
    }
    @Published var liveStyle: LiveMeshStyle {
        didSet { overlay.style = liveStyle }
    }

    var isObjectMode: Bool { launch.options.useTargetRegion }
    var canFinish: Bool { triangleCount > 100 && (phase == .scanning || phase == .paused) }
    var isRecording: Bool { phase == .scanning }

    private let configuration: ARWorldTrackingConfiguration
    private let overlay: MeshOverlayRenderer
    private let analyzer = ScanQualityAnalyzer()
    private let keyframes: KeyframeCollector
    private var fusion: FusionController?
    private var fusedPreview: ModelEntity?
    private var fusedAnchor: AnchorEntity?
    private var sessionStart = Date()
    private var sessionStopped = false
    private var lastDepth = Date.distantPast
    private var depthAlertShown = false
    private var regionEntity: TargetRegionEntity?
    private var coverageTracker: CoverageTracker?
    private var snapshots: [UUID: MeshAnchorSnapshot] = [:]
    private var statsDirty = false
    private var timer: Timer?
    private var segmentStart: Date?
    private var accumulated: TimeInterval = 0
    private var lastQualityPublish: TimeInterval = 0
    private var lastCoverageUpdate: TimeInterval = 0
    private var lastOverlayFlush: CFTimeInterval = 0
    private var areaHistory: [(time: CFTimeInterval, area: Float)] = []
    private var processingWork: Task<ProcessingOutput, Error>?
    private var processingTask: Task<Void, Never>?
    private var memoryObserver: NSObjectProtocol?
    private var memoryPressure = false
    private weak var store: ProjectStore?
    private var started = false

    init(launch: ScanLaunch) {
        self.launch = launch
        self.liveStyle = launch.options.liveStyle

        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disablePersonOcclusion, .disableGroundingShadows, .disableCameraGrain]
        view.environment.sceneUnderstanding.options = []
        self.arView = view

        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        config.planeDetection = [.horizontal, .vertical]
        config.environmentTexturing = .none
        config.isLightEstimationEnabled = true
        self.configuration = config

        self.overlay = MeshOverlayRenderer(arView: view, style: launch.options.liveStyle)
        self.keyframes = KeyframeCollector(
            maxFrames: launch.options.textureEnabled ? launch.options.maxKeyframes : 0,
            longSide: launch.options.keyframeLongSide
        )
        super.init()
        view.session.delegate = self
        // A UIKit recognizer reports points in the AR view's own coordinates (a SwiftUI gesture is
        // offset by the safe area, which made taps miss the object).
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(viewTapped(_:))))
    }

    @objc private func viewTapped(_ recognizer: UITapGestureRecognizer) {
        handleTap(at: recognizer.location(in: arView))
    }

    /// Frames fused into the high-resolution model.
    @Published private(set) var fusedFrames = 0
    @Published private(set) var depthActive = false
    var usesFusion: Bool { fusion != nil }

    func attach(store: ProjectStore) {
        self.store = store
    }

    // MARK: - Session lifecycle

    func start() {
        guard !started else { return }
        started = true
        sessionStart = Date()
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        phase = isObjectMode ? .placingTarget : .ready
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.memoryPressure = true
                self?.warning = "Mało wolnej pamięci RAM – zakończ skan, aby go nie utracić"
            }
        }
    }

    func teardown() {
        timer?.invalidate()
        timer = nil
        processingWork?.cancel()
        processingTask?.cancel()
        setExposureLocked(false)
        arView.session.pause()
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
        memoryObserver = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Called when the app moves to the background.
    func handleBackground() {
        if phase == .scanning { pause() }
    }

    // MARK: - Target region (Object Scan)

    func handleTap(at point: CGPoint) {
        guard isObjectMode, phase == .placingTarget || phase == .ready else { return }
        guard let frame = arView.session.currentFrame,
              let hit = FusionController.worldPoint(at: point, viewport: arView.bounds.size, frame: frame)
                ?? arView.raycast(from: point, allowing: .estimatedPlane, alignment: .any).first?.worldTransform.translation else {
            hint = "Nie wykryto powierzchni – skieruj telefon na obiekt"
            Haptics.warning()
            return
        }
        region = TargetRegion.fit(hit: hit, cameraTransform: frame.camera.transform, points: FusionController.worldPoints(frame))
            ?? TargetRegion.autoFit(hit: hit, cameraTransform: frame.camera.transform, snapshots: Array(snapshots.values))
        phase = .placingTarget
        Haptics.impact()
    }

    func confirmTarget() {
        if region == nil {
            // No tap needed: fit the box to whatever is in the centre of the screen.
            handleTap(at: CGPoint(x: arView.bounds.midX, y: arView.bounds.midY))
            return
        }
        phase = .ready
        Haptics.tap()
    }

    /// Scan the whole scene without cropping (object mode without a box).
    func skipTarget() {
        region = nil
        phase = .ready
    }

    func editTarget() {
        guard phase == .ready, isObjectMode else { return }
        phase = .placingTarget
    }

    func updateRegionSize(width: Float? = nil, height: Float? = nil, depth: Float? = nil) {
        guard var current = region else { return }
        if let width { current.size.x = width }
        if let height { current.size.y = height }
        if let depth { current.size.z = depth }
        region = current
    }

    func nudgeRegionBase(by delta: Float) {
        guard var current = region else { return }
        current.center.y += delta
        region = current
    }

    private func regionDidChange() {
        guard let region else {
            regionEntity?.setVisible(false)
            return
        }
        if regionEntity == nil { regionEntity = TargetRegionEntity(arView: arView) }
        regionEntity?.setVisible(true)
        regionEntity?.update(region)
    }

    // MARK: - Recording

    func toggleRecording() {
        switch phase {
        case .ready: beginScanning()
        case .scanning: pause()
        case .paused: resume()
        default: break
        }
    }

    private func beginScanning() {
        if isObjectMode, let region {
            coverageTracker = CoverageTracker(region: region)
            let controller = FusionController(region: region, voxel: launch.options.fusionVoxel, maxVoxels: launch.options.fusionMaxVoxels)
            controller.onPreview = { [weak self] mesh in self?.showFused(mesh) }
            fusion = controller
            overlay.isVisible = false
            triangleCount = 0
        }
        segmentStart = Date()
        phase = .scanning
        setExposureLocked(true)
        Haptics.impact()
    }

    /// Constant exposure and white balance while recording: photos of all sides match, no visible seams.
    private func setExposureLocked(_ locked: Bool) {
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera,
              (try? camera.lockForConfiguration()) != nil else { return }
        let exposure: AVCaptureDevice.ExposureMode = locked ? .locked : .continuousAutoExposure
        let balance: AVCaptureDevice.WhiteBalanceMode = locked ? .locked : .continuousAutoWhiteBalance
        if camera.isExposureModeSupported(exposure) { camera.exposureMode = exposure }
        if camera.isWhiteBalanceModeSupported(balance) { camera.whiteBalanceMode = balance }
        camera.unlockForConfiguration()
    }

    func pause() {
        guard phase == .scanning else { return }
        accumulateTime()
        // The session keeps running so tracking is not lost; only recording stops.
        phase = .paused
        Haptics.tap()
    }

    func resume() {
        guard phase == .paused else { return }
        // Re-running without options keeps the world map and all anchors (needed after an
        // interruption or cancelled processing, harmless otherwise).
        if sessionStopped {
            arView.session.run(configuration)
            sessionStopped = false
        }
        segmentStart = Date()
        phase = .scanning
        Haptics.tap()
    }

    func restart() {
        processingWork?.cancel()
        setExposureLocked(false)
        sessionStopped = false
        accumulated = 0
        segmentStart = nil
        elapsed = 0
        snapshots.removeAll()
        overlay.reset()
        keyframes.reset()
        analyzer.reset()
        coverageTracker = nil
        fusion = nil
        fusedFrames = 0
        fusedAnchor?.removeFromParent()
        fusedAnchor = nil
        fusedPreview = nil
        overlay.isVisible = meshVisible
        sessionStart = Date()
        coverage = .empty
        region = nil
        vertexCount = 0
        triangleCount = 0
        scannedArea = 0
        keyframeCount = 0
        areaHistory.removeAll()
        memoryPressure = false
        warning = nil
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        phase = isObjectMode ? .placingTarget : .ready
    }

    private func accumulateTime() {
        if let start = segmentStart { accumulated += Date().timeIntervalSince(start) }
        segmentStart = nil
        elapsed = accumulated
    }

    // MARK: - Processing

    func finish() {
        guard canFinish else { return }
        accumulateTime()
        arView.session.pause()
        sessionStopped = true
        phase = .processing
        processingProgress = 0
        processingStage = "Przygotowanie…"
        Haptics.impact()

        let input = ProcessingInput(
            snapshots: Array(snapshots.values),
            keyframes: keyframes.snapshot(),
            region: isObjectMode ? region : nil,
            options: launch.options
        )
        let fusion = self.fusion
        let work = Task.detached(priority: .userInitiated) { [weak self] () throws -> ProcessingOutput in
            var input = input
            input.fusedMesh = fusion?.finalMesh()
            return try MeshProcessor.process(input) { stage, fraction in
                Task { @MainActor [weak self] in
                    self?.updateProgress(stage: stage, fraction: fraction)
                }
            }
        }
        processingWork = work
        processingTask = Task { [weak self] in
            do {
                let output = try await work.value
                await self?.save(output)
            } catch is CancellationError {
                self?.processingCancelled()
            } catch {
                self?.processingFailed(error)
            }
        }
    }

    func cancelProcessing() {
        processingWork?.cancel()
    }

    private func updateProgress(stage: ProcessingStage, fraction: Double) {
        guard phase == .processing else { return }
        processingStage = stage.title
        processingProgress = stage.overallProgress(fraction)
    }

    private func processingCancelled() {
        phase = .paused
        processingStage = ""
        hint = "Przetwarzanie anulowane – możesz wznowić skanowanie"
    }

    private func processingFailed(_ error: Error) {
        phase = .paused
        processingStage = ""
        alertMessage = error.localizedDescription
        Haptics.error()
    }

    private func save(_ output: ProcessingOutput) async {
        guard let store else {
            processingFailed(MeshProcessingError.storeUnavailable)
            return
        }
        processingStage = "Zapisywanie projektu…"
        processingProgress = 0.98
        let result = ScanResult(
            name: ScanProject.defaultName(for: launch.mode),
            mode: launch.mode,
            method: .lidarMesh,
            mesh: output.mesh,
            textureJPEG: output.textureJPEG,
            sourceModelURL: nil,
            duration: elapsed,
            roomSummary: nil,
            analysis: output.analysis
        )
        do {
            let project = try await store.createProject(result)
            processingProgress = 1
            phase = .completed(project.id)
            Haptics.success()
            snapshots.removeAll()
            overlay.reset()
            keyframes.reset()
        } catch {
            processingFailed(error)
        }
    }

    // MARK: - Frame & anchor handling

    private func handle(frame: ARFrame) {
        guard phase != .processing else { return }
        let now = frame.timestamp
        let report = analyzer.analyze(frame: frame, recommended: launch.options.recommendedDistance)
        if now - lastQualityPublish > 0.2 {
            lastQualityPublish = now
            if report != quality { quality = report }
        }
        if frame.sceneDepth != nil { lastDepth = Date() }
        guard phase == .scanning else { return }
        if let fusion, case .normal = frame.camera.trackingState {
            fusion.consider(frame, linearSpeed: analyzer.linearSpeed, angularSpeed: analyzer.angularSpeed)
        }
        if let tracker = coverageTracker, now - lastCoverageUpdate > 0.15 {
            lastCoverageUpdate = now
            if tracker.update(cameraTransform: frame.camera.transform) {
                coverage = tracker.snapshot
            }
        }
        if launch.options.textureEnabled, case .normal = frame.camera.trackingState {
            keyframes.consider(frame: frame, correction: fusion?.worldCorrection ?? matrix_identity_float4x4, angularSpeed: analyzer.angularSpeed, linearSpeed: analyzer.linearSpeed)
        }
    }

    private func handle(anchors: [ARAnchor]) {
        guard phase != .processing, phase != .paused else { return }
        if case .completed = phase { return }
        for anchor in anchors {
            guard let meshAnchor = anchor as? ARMeshAnchor else { continue }
            let snapshot = MeshAnchorSnapshot(anchor: meshAnchor)
            snapshots[snapshot.id] = snapshot
            overlay.enqueue(snapshot)
            statsDirty = true
        }
    }

    private func remove(anchors: [ARAnchor]) {
        for anchor in anchors where anchor is ARMeshAnchor {
            snapshots[anchor.identifier] = nil
            overlay.remove(anchor.identifier)
            statsDirty = true
        }
    }

    private func sessionFailed(_ error: Error) {
        if phase == .scanning { accumulateTime(); phase = .paused }
        alertMessage = "Błąd sesji AR: \(error.localizedDescription)"
        Haptics.error()
    }

    private func sessionInterrupted() {
        if phase == .scanning {
            accumulateTime()
            phase = .paused
            hint = "Sesja przerwana – wznów skanowanie"
        }
    }

    // MARK: - Periodic update

    private func tick() {
        if phase == .scanning, let start = segmentStart {
            elapsed = accumulated + Date().timeIntervalSince(start)
        }
        let now = CACurrentMediaTime()
        let thermal = ProcessInfo.processInfo.thermalState
        var interval = launch.options.overlayRefreshInterval
        if thermal == .serious || thermal == .critical || memoryPressure { interval *= 2.5 }
        if meshVisible, phase != .processing, now - lastOverlayFlush >= interval {
            overlay.flush(limit: thermal == .nominal || thermal == .fair ? 24 : 10)
            lastOverlayFlush = now
        }
        if statsDirty {
            statsDirty = false
            recountStats(now: now)
        }
        let hasDepth = Date().timeIntervalSince(lastDepth) < 1
        if hasDepth != depthActive { depthActive = hasDepth }
        if !depthAlertShown, !hasDepth, lastDepth == .distantPast, Date().timeIntervalSince(sessionStart) > 8,
           phase == .placingTarget || phase == .ready || phase == .scanning {
            depthAlertShown = true
            alertMessage = "Czujnik LiDAR nie przesyła danych. Zdejmij etui zasłaniające aparat, przetrzyj obiektyw, zamknij inne aplikacje używające kamery i uruchom ponownie telefon."
        }
        if let fusion, fusion.frames != fusedFrames { fusedFrames = fusion.frames }
        let frames = keyframes.count
        if frames != keyframeCount { keyframeCount = frames }
        checkThermal(thermal)
        updateHint(now: now)
    }

    /// Shows the high-resolution surface as a skin over the object while it is being scanned.
    private func showFused(_ mesh: ScanMesh) {
        guard phase == .scanning || phase == .paused, mesh.triangleCount > 0 else { return }
        triangleCount = mesh.triangleCount
        vertexCount = mesh.vertexCount
        scannedArea = mesh.surfaceArea()
        var descriptor = MeshDescriptor(name: "fused")
        descriptor.positions = MeshBuffers.Positions(mesh.positions)
        descriptor.normals = MeshBuffers.Normals(mesh.normals)
        descriptor.primitives = .triangles(mesh.indices)
        guard let resource = try? MeshResource.generate(from: [descriptor]) else { return }
        var material = SimpleMaterial(color: Theme.uiAccent.withAlphaComponent(0.6), roughness: 0.6, isMetallic: false)
        material.triangleFillModeIfAvailable(lines: liveStyle == .wireframe)
        if let fusedPreview {
            fusedPreview.model = ModelComponent(mesh: resource, materials: [material])
        } else {
            let entity = ModelEntity(mesh: resource, materials: [material])
            let anchor = AnchorEntity(world: SIMD3<Float>(0, 0, 0))
            anchor.addChild(entity)
            anchor.isEnabled = meshVisible
            arView.scene.addAnchor(anchor)
            fusedPreview = entity
            fusedAnchor = anchor
        }
    }

    private func recountStats(now: CFTimeInterval) {
        var vertices = 0, triangles = 0
        var area: Float = 0
        for snapshot in snapshots.values {
            vertices += snapshot.vertexCount
            triangles += snapshot.triangleCount
            area += snapshot.surfaceArea
        }
        if fusion != nil { return }
        vertexCount = vertices
        triangleCount = triangles
        scannedArea = area
        if phase == .scanning {
            areaHistory.append((now, area))
            areaHistory.removeAll { now - $0.time > 8 }
        }
    }

    private func checkThermal(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .critical:
            if phase == .scanning {
                pause()
                alertMessage = "Urządzenie jest przegrzane. Skanowanie wstrzymano – odczekaj chwilę, a potem wznów lub zakończ skan."
            }
            warning = "Krytyczna temperatura urządzenia"
        case .serious:
            warning = "Wysoka temperatura – podgląd siatki odświeża się rzadziej"
        default:
            if !memoryPressure, warning != nil { warning = nil }
        }
    }

    private func updateHint(now: CFTimeInterval) {
        var next: String?
        switch phase {
        case .starting:
            next = "Uruchamianie skanera LiDAR…"
        case .placingTarget:
            next = region == nil ? "Wyceluj w część i dotknij jej lub „Ustaw ramkę”" : "Dopasuj ramkę do obiektu i potwierdź"
        case .ready:
            next = "Naciśnij przycisk nagrywania, aby rozpocząć"
        case .scanning:
            if let message = quality.message {
                next = message
            } else if isObjectMode, let missing = coverage.missingHint {
                next = missing
            } else if triangleCount > launch.options.triangleBudget * 2 {
                next = "Bardzo duży skan – rozważ zakończenie"
            } else if !isObjectMode, let oldest = areaHistory.first, now - oldest.time > 6, scannedArea > 1,
                      scannedArea - oldest.area < scannedArea * 0.015 {
                next = "Ten obszar jest zeskanowany – przejdź do kolejnego"
            }
        case .paused:
            next = hint?.hasPrefix("Przetwarzanie anulowane") == true ? hint : "Skanowanie wstrzymane"
        case .processing, .completed:
            next = nil
        }
        if next != hint { hint = next }
    }
}

// MARK: - ARSessionDelegate

extension MeshScanViewModel: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated {
            self.handle(frame: frame)
        }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        MainActor.assumeIsolated {
            self.handle(anchors: anchors)
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        MainActor.assumeIsolated {
            self.handle(anchors: anchors)
        }
    }

    nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        MainActor.assumeIsolated {
            self.remove(anchors: anchors)
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            self.sessionFailed(error)
        }
    }

    /// Without relocalisation ARKit would restart with a new origin and the scan would break in two.
    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            self.sessionInterrupted()
        }
    }
}

private extension SimpleMaterial {
    mutating func triangleFillModeIfAvailable(lines: Bool) {
        if #available(iOS 18.0, *) { triangleFillMode = lines ? .lines : .fill }
    }
}
