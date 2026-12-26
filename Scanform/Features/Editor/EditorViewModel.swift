import SwiftUI
import UIKit
import simd

@MainActor
final class EditorViewModel: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case view, select, crop, measure, info

        var id: String { rawValue }

        var title: String {
            switch self {
            case .view: return "Widok"
            case .select: return "Zaznacz"
            case .crop: return "Przytnij"
            case .measure: return "Mierz"
            case .info: return "Info"
            }
        }

        var systemImage: String {
            switch self {
            case .view: return "rotate.3d"
            case .select: return "lasso"
            case .crop: return "crop"
            case .measure: return "ruler"
            case .info: return "info.circle"
            }
        }
    }

    enum SelectionMode: String, CaseIterable, Identifiable {
        case add, subtract
        var id: String { rawValue }
        var title: String { self == .add ? "Dodaj" : "Odejmij" }
    }

    let projectID: UUID
    let controller = ModelSceneController()

    @Published private(set) var project: ScanProject? = nil
    @Published private(set) var mesh: ScanMesh? = nil
    @Published private(set) var analysis: MeshAnalysisReport? = nil
    @Published private(set) var isLoading = true
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String? = nil
    @Published private(set) var hasUnsavedChanges = false
    @Published private(set) var selectedCount = 0
    @Published private(set) var canUndo = false

    @Published var tool: Tool = .view { didSet { toolChanged(from: oldValue) } }
    @Published var displayMode: DisplayMode = .realistic { didSet { controller.setDisplayMode(displayMode) } }
    @Published var showHoles = false { didSet { controller.showBoundaries(showHoles) } }
    @Published var showDimensions = false { didSet { refreshDimensions() } }
    @Published var orthographic = false { didSet { controller.setOrthographic(orthographic) } }
    @Published var lassoDrawing = true { didSet { updateCameraControl() } }
    @Published var selectionMode: SelectionMode = .add
    @Published var selectThrough = false
    @Published var cropMin = SIMD3<Float>(repeating: 0) { didSet { refreshCropPreview() } }
    @Published var cropMax = SIMD3<Float>(repeating: 1) { didSet { refreshCropPreview() } }
    @Published var measureKind: MeasurementKind = .distance { didSet { pendingPoints.removeAll(); refreshMeasurements() } }
    @Published private(set) var pendingPoints: [SIMD3<Float>] = []
    @Published private(set) var measurements: [SavedMeasurement] = []
    @Published var unit: LengthUnit = .centimeters { didSet { refreshMeasurements(); refreshDimensions() } }
    @Published var message: String? = nil

    private var texture: UIImage?
    private var selection: [Bool] = []
    private var undoStack: [(mesh: ScanMesh, measurements: [SavedMeasurement])] = []
    private weak var store: ProjectStore?
    private let maxUndo = 6

    init(projectID: UUID) {
        self.projectID = projectID
        controller.onTap = { [weak self] point in
            self?.handleTap(point)
        }
    }

    // MARK: - Loading

    func load(store: ProjectStore, unit: LengthUnit) async {
        guard mesh == nil else { return }
        self.store = store
        self.unit = unit
        guard let project = store.project(with: projectID) else {
            errorMessage = "Nie znaleziono projektu."
            isLoading = false
            return
        }
        self.project = project
        measurements = project.measurements
        do {
            let loaded = try await store.loadMesh(projectID)
            texture = await store.loadTexture(projectID)
            mesh = loaded
            analysis = project.analysis
            selection = [Bool](repeating: false, count: loaded.triangleCount)
            controller.display(mesh: loaded, texture: texture, mode: displayMode, resetCamera: true)
            refreshMeasurements()
            if analysis == nil { await reanalyze() }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    // MARK: - Tools

    private func toolChanged(from old: Tool) {
        if old == .crop { controller.showCropBox(nil) }
        if old == .measure, tool != .measure {
            pendingPoints.removeAll()
            refreshMeasurements()
        }
        if tool == .crop { refreshCropPreview() }
        if tool != .select { clearSelection() }
        updateCameraControl()
    }

    private func updateCameraControl() {
        controller.cameraControlEnabled = !(tool == .select && lassoDrawing)
    }

    func applyCameraPreset(_ preset: CameraPreset) {
        controller.apply(preset: preset)
    }

    // MARK: - Selection

    func applyLasso(_ points: [CGPoint]) {
        guard let mesh, points.count >= 3, let projector = controller.screenProjector() else { return }
        let polygon = points.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        let throughModel = selectThrough
        let mode = selectionMode
        isBusy = true
        Task {
            let hits = await Task.detached(priority: .userInitiated) {
                LassoSelection.select(mesh: mesh, polygon: polygon, projector: projector, throughModel: throughModel)
            }.value
            for (index, hit) in hits.enumerated() where hit {
                selection[index] = mode == .add
            }
            commitSelection()
            isBusy = false
        }
    }

    func selectFragment(at point: CGPoint) {
        guard let mesh, let hit = controller.hitTest(point), hit.triangle >= 0, hit.triangle < mesh.triangleCount else { return }
        let component = MeshEditor.connectedComponent(mesh, containing: hit.triangle)
        for (index, value) in component.enumerated() where value {
            selection[index] = selectionMode == .add
        }
        commitSelection()
        Haptics.tap()
    }

    func invertSelection() {
        selection = selection.map { !$0 }
        commitSelection()
    }

    func clearSelection() {
        guard selectedCount > 0 || selection.contains(true) else { return }
        selection = [Bool](repeating: false, count: selection.count)
        commitSelection()
    }

    private func commitSelection() {
        selectedCount = selection.reduce(0) { $0 + ($1 ? 1 : 0) }
        controller.setSelection(selectedCount > 0 ? selection : nil)
    }

    func deleteSelection() {
        guard let mesh, selectedCount > 0 else { return }
        guard selectedCount < mesh.triangleCount else {
            message = "Nie można usunąć całego modelu."
            return
        }
        applyEdit(MeshEditor.deleteTriangles(mesh, selection: selection))
        Haptics.impact()
    }

    func keepSelection() {
        guard let mesh, selectedCount > 0 else { return }
        applyEdit(MeshEditor.keepTriangles(mesh, selection: selection))
        Haptics.impact()
    }

    func fillHoles() {
        guard var filled = mesh else { return }
        let count = MeshHoleFiller.fill(&filled)
        guard count > 0 else {
            message = "Model nie ma otworów do zamknięcia."
            return
        }
        applyEdit(filled)
        message = "Zamknięte otwory: \(count). Model jest gotowy do druku 3D."
        Haptics.success()
    }

    func removeFloatingFragments() {
        guard let mesh else { return }
        let cleaned = MeshEditor.removeFloatingFragments(mesh)
        if cleaned.triangleCount == mesh.triangleCount {
            message = "Nie znaleziono luźnych fragmentów."
            return
        }
        applyEdit(cleaned)
        message = "Usunięto \(Fmt.count(mesh.triangleCount - cleaned.triangleCount)) trójkątów luźnych fragmentów."
    }

    // MARK: - Crop

    var cropBox: BoundingBox? {
        guard let mesh else { return nil }
        let bounds = mesh.bounds()
        let margin = bounds.size * 0.001
        let expanded = BoundingBox(lower: bounds.lower - margin, upper: bounds.upper + margin)
        return expanded.subBox(minFraction: simd_min(cropMin, cropMax), maxFraction: simd_max(cropMin, cropMax))
    }

    private func refreshCropPreview() {
        guard tool == .crop else { return }
        controller.showCropBox(cropBox)
    }

    func resetCrop() {
        cropMin = SIMD3<Float>(repeating: 0)
        cropMax = SIMD3<Float>(repeating: 1)
    }

    func applyCrop() {
        guard let mesh, let box = cropBox else { return }
        let cropped = MeshEditor.crop(mesh, to: box)
        guard cropped.triangleCount > 0 else {
            message = "Ramka nie obejmuje żadnej części modelu."
            return
        }
        applyEdit(cropped)
        resetCrop()
        Haptics.impact()
    }

    // MARK: - Editing core

    private func applyEdit(_ newMesh: ScanMesh) {
        guard let current = mesh else { return }
        undoStack.append((current, measurements))
        if undoStack.count > maxUndo { undoStack.removeFirst() }
        canUndo = true
        setMesh(newMesh)
        hasUnsavedChanges = true
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        canUndo = !undoStack.isEmpty
        measurements = previous.measurements
        setMesh(previous.mesh)
        refreshMeasurements()
        hasUnsavedChanges = true
        Haptics.tap()
    }

    private func setMesh(_ newMesh: ScanMesh) {
        mesh = newMesh
        selection = [Bool](repeating: false, count: newMesh.triangleCount)
        selectedCount = 0
        controller.setSelection(nil)
        controller.display(mesh: newMesh, texture: texture, mode: displayMode, resetCamera: false)
        controller.showBoundaries(showHoles)
        refreshDimensions()
        refreshCropPreview()
        Task { await reanalyze() }
    }

    private func reanalyze() async {
        guard let mesh else { return }
        let result = await Task.detached(priority: .userInitiated) { MeshAnalyzer.analyze(mesh) }.value
        if self.mesh?.triangleCount == mesh.triangleCount { analysis = result }
    }

    // MARK: - Measurements

    private func handleTap(_ point: CGPoint) {
        switch tool {
        case .measure:
            guard let hit = controller.hitTest(point) else {
                message = "Dotknij powierzchni modelu."
                return
            }
            pendingPoints.append(hit.position)
            Haptics.tap()
            if measureKind != .area && pendingPoints.count >= measureKind.requiredPoints {
                finishMeasurement()
            } else {
                refreshMeasurements()
            }
        case .select where !lassoDrawing:
            selectFragment(at: point)
        default:
            break
        }
    }

    var canFinishMeasurement: Bool {
        pendingPoints.count >= measureKind.requiredPoints
    }

    func finishMeasurement() {
        guard canFinishMeasurement else { return }
        measurements.append(SavedMeasurement(kind: measureKind, points: pendingPoints))
        pendingPoints.removeAll()
        refreshMeasurements()
        persistMeasurements()
        Haptics.success()
    }

    func undoMeasurementPoint() {
        guard !pendingPoints.isEmpty else { return }
        pendingPoints.removeLast()
        refreshMeasurements()
    }

    func deleteMeasurement(_ id: UUID) {
        measurements.removeAll { $0.id == id }
        refreshMeasurements()
        persistMeasurements()
    }

    /// Scales the whole model so that a measurement matches a dimension taken with a caliper.
    func calibrate(_ id: UUID, trueLength: Float) {
        guard var scaled = mesh, let measurement = measurements.first(where: { $0.id == id }),
              measurement.kind != .area, measurement.value > 0.001, trueLength > 0.0005 else {
            message = "Podaj poprawny wymiar w milimetrach."
            return
        }
        let factor = trueLength / measurement.value
        guard factor > 0.5, factor < 2 else {
            message = "Wymiar różni się od pomiaru ponad dwukrotnie – sprawdź punkty pomiaru."
            return
        }
        scaled.positions = scaled.positions.map { $0 * factor }
        let rescaled = measurements.map { item -> SavedMeasurement in
            var copy = item
            copy.points = item.points.map { $0 * factor }
            return copy
        }
        applyEdit(scaled)
        measurements = rescaled
        refreshMeasurements()
        controller.apply(preset: .fit)
        message = "Skala poprawiona o " + Fmt.number(Double(factor - 1) * 100, 2) + "%. Zapisz projekt."
        Haptics.success()
    }

    private func persistMeasurements() {
        // Unsaved geometry: measurements are written together with the mesh in save().
        guard !hasUnsavedChanges else { return }
        store?.updateMeasurements(projectID, measurements: measurements)
    }

    private func refreshMeasurements() {
        let pending = pendingPoints.isEmpty ? nil : SavedMeasurement(kind: measureKind, points: pendingPoints)
        controller.showMeasurements(measurements, pending: pending, unit: unit)
    }

    private func refreshDimensions() {
        controller.showDimensions(showDimensions, unit: unit)
    }

    // MARK: - Persistence

    @discardableResult
    func save() async -> Bool {
        guard let store, let mesh, hasUnsavedChanges else { return true }
        isBusy = true
        defer { isBusy = false }
        do {
            project = try await store.saveEditedMesh(projectID, mesh: mesh, measurements: measurements)
            hasUnsavedChanges = false
            undoStack.removeAll()
            canUndo = false
            Haptics.success()
            return true
        } catch {
            message = "Nie udało się zapisać: \(error.localizedDescription)"
            Haptics.error()
            return false
        }
    }

    func rename(to name: String) {
        store?.rename(projectID, to: name)
        project = store?.project(with: projectID)
    }

    /// Texture data for export (the atlas stays valid after edits).
    var textureData: Data? {
        store?.textureData(projectID)
    }

    /// Original RoomPlan / Object Capture model, only while geometry is unedited.
    var originalModelURL: URL? {
        guard !hasUnsavedChanges, project?.hasOriginalModel == true, let store else { return nil }
        return store.originalModelURL(for: projectID)
    }
}
