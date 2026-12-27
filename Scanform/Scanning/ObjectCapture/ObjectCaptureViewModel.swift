#if !targetEnvironment(simulator)
import Foundation
import RealityKit
import simd
import SwiftUI
import UIKit

/// Apple Object Capture flow (iOS 17+, LiDAR devices): guided image capture with
/// `ObjectCaptureSession`, then on-device reconstruction with `PhotogrammetrySession`.
@MainActor
final class ObjectCaptureViewModel: ObservableObject {
    enum Phase: Equatable {
        case initializing, ready, detecting, capturing, finishing
        case reconstructing
        case saving
        case saved(UUID)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .initializing
    @Published private(set) var session: ObjectCaptureSession? = nil
    @Published private(set) var feedback: [String] = []
    @Published private(set) var shotCount = 0
    @Published private(set) var scanPassCompleted = false
    @Published private(set) var passNumber = 1
    @Published private(set) var reconstructionProgress: Double = 0
    @Published private(set) var reconstructionStatus = ""

    private let workDirectory: URL
    private let imagesDirectory: URL
    private let checkpointDirectory: URL
    private let modelURL: URL
    private var listeners: [Task<Void, Never>] = []
    private var pollTimer: Timer?
    private var reconstructionTask: Task<Void, Never>?
    private var photogrammetrySession: PhotogrammetrySession?
    private weak var store: ProjectStore?
    private var startDate = Date()
    private var captureDuration: TimeInterval = 0

    private let isImport: Bool
    private var attempt = 0

    init(importDirectory: URL? = nil) {
        isImport = importDirectory != nil
        workDirectory = FileStorage.tempRoot.appendingPathComponent("capture-\(UUID().uuidString)", isDirectory: true)
        imagesDirectory = importDirectory ?? workDirectory.appendingPathComponent("Images", isDirectory: true)
        checkpointDirectory = workDirectory.appendingPathComponent("Checkpoint", isDirectory: true)
        modelURL = workDirectory.appendingPathComponent("model.usdz")
    }

    func attach(store: ProjectStore) {
        self.store = store
    }

    func start() {
        guard session == nil, phase == .initializing else { return }
        do {
            try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: checkpointDirectory, withIntermediateDirectories: true)
        } catch {
            phase = .failed("Nie można utworzyć katalogu roboczego: \(error.localizedDescription)")
            return
        }
        if isImport {
            UIApplication.shared.isIdleTimerDisabled = true
            startReconstruction()
            return
        }
        let newSession = ObjectCaptureSession()
        var configuration = ObjectCaptureSession.Configuration()
        configuration.checkpointDirectory = checkpointDirectory
        newSession.start(imagesDirectory: imagesDirectory, configuration: configuration)
        session = newSession
        startDate = Date()
        listen(to: newSession)
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func listen(to session: ObjectCaptureSession) {
        listeners.append(Task { [weak self] in
            for await state in session.stateUpdates {
                self?.handle(state: state)
            }
        })
        listeners.append(Task { [weak self] in
            for await feedback in session.feedbackUpdates {
                self?.handle(feedback: feedback)
            }
        })
    }

    private func poll() {
        guard let session else { return }
        shotCount = session.numberOfShotsTaken
        let completed = session.userCompletedScanPass
        if completed != scanPassCompleted {
            scanPassCompleted = completed
            if completed { Haptics.success() }
        }
    }

    private func handle(state: ObjectCaptureSession.CaptureState) {
        switch state {
        case .initializing: phase = .initializing
        case .ready: phase = .ready
        case .detecting: phase = .detecting
        case .capturing: phase = .capturing
        case .finishing: phase = .finishing
        case .completed:
            captureDuration = Date().timeIntervalSince(startDate)
            startReconstruction()
        case .failed(let error):
            if phase != .reconstructing && phase != .saving {
                phase = .failed(error.localizedDescription)
            }
        @unknown default:
            break
        }
    }

    private func handle(feedback: Set<ObjectCaptureSession.Feedback>) {
        self.feedback = feedback.compactMap { item -> String? in
            switch item {
            case .objectTooClose: return "Za blisko – odsuń telefon"
            case .objectTooFar: return "Za daleko – podejdź bliżej"
            case .movingTooFast: return "Za szybki ruch – zwolnij"
            case .environmentLowLight: return "Słabe oświetlenie"
            case .environmentTooDark: return "Za ciemno – potrzeba więcej światła"
            case .outOfFieldOfView: return "Skieruj kamerę na obiekt"
            default: return nil
            }
        }.sorted()
    }

    // MARK: - Controls

    func detectObject() {
        _ = session?.startDetecting()
        Haptics.tap()
    }

    func startCapturing() {
        session?.startCapturing()
        Haptics.impact()
    }

    func beginNewPass(flipped: Bool) {
        guard let session else { return }
        if flipped {
            session.beginNewScanPassAfterFlip()
        } else {
            session.beginNewScanPass()
        }
        scanPassCompleted = false
        passNumber += 1
    }

    func finishCapture() {
        session?.finish()
        Haptics.impact()
    }

    func cancel() {
        session?.cancel()
        photogrammetrySession?.cancel()
        reconstructionTask?.cancel()
        teardown()
        try? FileManager.default.removeItem(at: workDirectory)
    }

    func cancelReconstruction() {
        photogrammetrySession?.cancel()
        reconstructionTask?.cancel()
    }

    func teardown() {
        pollTimer?.invalidate()
        pollTimer = nil
        listeners.forEach { $0.cancel() }
        listeners.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Reconstruction

    /// The photos are kept after a failure so the reconstruction can be repeated.
    @Published private(set) var canRetry = false

    func retryReconstruction() {
        guard canRetry else { return }
        startReconstruction()
    }

    private func startReconstruction() {
        guard phase != .reconstructing else { return }
        phase = .reconstructing
        canRetry = false
        reconstructionProgress = 0
        reconstructionStatus = "Przygotowanie zdjęć…"
        pollTimer?.invalidate()
        pollTimer = nil
        session = nil // releases the camera and the capture session before photogrammetry

        let images = imagesDirectory
        let checkpoint = checkpointDirectory
        let output = modelURL
        let sensitive = attempt % 2 == 0
        let ordered = !isImport && attempt < 2
        attempt += 1
        reconstructionTask = Task { [weak self] in
            do {
                var configuration = PhotogrammetrySession.Configuration()
                configuration.checkpointDirectory = checkpoint
                // Metal and plastic parts have few details: use the more sensitive matcher.
                // A retry uses the other setting, which often helps when matching failed.
                configuration.featureSensitivity = sensitive ? .high : .normal
                configuration.sampleOrdering = ordered ? .sequential : .unordered
                let photogrammetry = try PhotogrammetrySession(input: images, configuration: configuration)
                self?.photogrammetrySession = photogrammetry
                try photogrammetry.process(requests: [.modelFile(url: output)])
                self?.reconstructionStatus = "Rekonstrukcja modelu 3D…"
                for try await event in photogrammetry.outputs {
                    switch event {
                    case .requestProgress(_, let fraction):
                        self?.reconstructionProgress = fraction
                    case .requestComplete(_, _):
                        self?.reconstructionStatus = "Model gotowy"
                    case .requestError(_, let error):
                        throw error
                    case .processingCancelled:
                        throw CancellationError()
                    default:
                        break
                    }
                }
                guard FileManager.default.fileExists(atPath: output.path) else {
                    throw ModelImportError.noGeometry
                }
                await self?.saveModel(at: output)
            } catch is CancellationError {
                self?.phase = .failed("Rekonstrukcja anulowana.")
                self?.canRetry = true
            } catch {
                self?.phase = .failed("Rekonstrukcja nie powiodła się: \(error.localizedDescription)\n\nGładkie i błyszczące części lepiej skanuje metoda „Siatka LiDAR”.")
                self?.canRetry = true
            }
        }
    }

    private func saveModel(at url: URL) async {
        guard let store else { return }
        phase = .saving
        reconstructionStatus = "Zapisywanie projektu…"
        do {
            let imported = try await Task.detached(priority: .userInitiated) { () throws -> ImportedModel in
                try ModelImporter.importModel(at: url)
            }.value
            var mesh = imported.mesh
            // Model I/O ignores the unit stored in the file; RealityKit honours it, so its size is the reference.
            if let reference = try? Entity.load(contentsOf: url) {
                let expected = simd_length(reference.visualBounds(relativeTo: nil).extents)
                let actual = mesh.bounds().diagonal
                if expected > 0.001, actual > 0, abs(expected / actual - 1) > 0.05 {
                    let factor = expected / actual
                    mesh.positions = mesh.positions.map { $0 * factor }
                }
            }
            let analysis = await Task.detached(priority: .userInitiated) { [mesh] in MeshAnalyzer.analyze(mesh) }.value
            let result = ScanResult(
                name: ScanProject.defaultName(for: .object),
                mode: .object,
                method: .objectCapture,
                mesh: mesh,
                textureJPEG: imported.textureJPEG,
                sourceModelURL: url,
                duration: captureDuration,
                roomSummary: nil,
                analysis: analysis
            )
            let project = try await store.createProject(result)
            phase = .saved(project.id)
            Haptics.success()
            try? FileManager.default.removeItem(at: imagesDirectory)
            try? FileManager.default.removeItem(at: checkpointDirectory)
        } catch {
            phase = .failed("Nie udało się zapisać modelu: \(error.localizedDescription)")
        }
        teardown()
    }
}
#endif
