#if canImport(RoomPlan)
import Foundation
import RoomPlan
import SwiftUI
import UIKit

/// Hosts Apple's `RoomCaptureView` (live coaching, wall/door/window/furniture detection).
final class RoomCaptureViewController: UIViewController, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {
    var onUpdate: ((CapturedRoom) -> Void)?
    var onInstruction: ((RoomCaptureSession.Instruction) -> Void)?
    var onFinished: ((CapturedRoom?, Error?) -> Void)?

    private var captureView: RoomCaptureView?
    private var isRunning = false
    private let configuration = RoomCaptureSession.Configuration()

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let roomView = RoomCaptureView(frame: view.bounds)
        roomView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        roomView.delegate = self
        roomView.captureSession.delegate = self
        view.addSubview(roomView)
        captureView = roomView
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startSession()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isRunning {
            isRunning = false
            captureView?.captureSession.stop()
        }
    }

    func startSession() {
        guard !isRunning, let captureView else { return }
        isRunning = true
        captureView.captureSession.run(configuration: configuration)
    }

    /// Stops capturing; RoomPlan then processes the data and calls `captureView(didPresent:error:)`.
    func stopSession() {
        guard isRunning, let captureView else { return }
        isRunning = false
        captureView.captureSession.stop()
    }

    // MARK: RoomCaptureViewDelegate

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        onFinished?(processedResult, error)
    }

    // MARK: RoomCaptureSessionDelegate

    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        onUpdate?(room)
    }

    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        onInstruction?(instruction)
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        if let error {
            onFinished?(nil, error)
        }
    }
}

struct RoomCaptureContainer: UIViewControllerRepresentable {
    let model: RoomScanViewModel

    func makeUIViewController(context: Context) -> RoomCaptureViewController {
        let controller = RoomCaptureViewController()
        model.connect(controller)
        return controller
    }

    func updateUIViewController(_ uiViewController: RoomCaptureViewController, context: Context) {}
}

@MainActor
final class RoomScanViewModel: ObservableObject {
    enum Phase: Equatable {
        case scanning, processing, review, saving, saved(UUID), failed(String)
    }

    @Published private(set) var phase: Phase = .scanning
    @Published private(set) var wallCount = 0
    @Published private(set) var doorCount = 0
    @Published private(set) var windowCount = 0
    @Published private(set) var objectCount = 0
    @Published private(set) var instruction: String? = nil
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var summary: RoomSummary? = nil

    private weak var controller: RoomCaptureViewController?
    private var capturedRoom: CapturedRoom?
    private var startDate = Date()
    private var timer: Timer?

    func connect(_ controller: RoomCaptureViewController) {
        self.controller = controller
        controller.onUpdate = { [weak self] room in
            Task { @MainActor in self?.update(room) }
        }
        controller.onInstruction = { [weak self] instruction in
            Task { @MainActor in self?.instruction = Self.text(for: instruction) }
        }
        controller.onFinished = { [weak self] room, error in
            Task { @MainActor in self?.finished(room, error: error) }
        }
        startDate = Date()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .scanning else { return }
                self.elapsed = Date().timeIntervalSince(self.startDate)
            }
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func teardown() {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func finishScanning() {
        guard phase == .scanning else { return }
        phase = .processing
        controller?.stopSession()
        Haptics.impact()
    }

    func save(to store: ProjectStore) async {
        guard let room = capturedRoom else { return }
        phase = .saving
        do {
            let directory = try FileStorage.makeTempDirectory("room-\(UUID().uuidString)")
            let usdzURL = directory.appendingPathComponent("room.usdz")
            try room.export(to: usdzURL, exportOptions: .parametric)
            let mesh = RoomGeometryBuilder.mesh(from: room)
            let summary = RoomGeometryBuilder.summary(from: room)
            let analysis = await Task.detached(priority: .userInitiated) { MeshAnalyzer.analyze(mesh) }.value
            let result = ScanResult(
                name: ScanProject.defaultName(for: .room),
                mode: .room,
                method: .roomPlan,
                mesh: mesh,
                textureJPEG: nil,
                sourceModelURL: usdzURL,
                duration: elapsed,
                roomSummary: summary,
                analysis: analysis
            )
            let project = try await store.createProject(result)
            phase = .saved(project.id)
            Haptics.success()
        } catch {
            phase = .failed(error.localizedDescription)
            Haptics.error()
        }
    }

    private func update(_ room: CapturedRoom) {
        wallCount = room.walls.count
        doorCount = room.doors.count
        windowCount = room.windows.count
        objectCount = room.objects.count
    }

    private func finished(_ room: CapturedRoom?, error: Error?) {
        if let room {
            capturedRoom = room
            update(room)
            summary = RoomGeometryBuilder.summary(from: room)
            phase = .review
            Haptics.success()
        } else {
            phase = .failed(error?.localizedDescription ?? "Nie udało się przetworzyć pomieszczenia.")
            Haptics.error()
        }
    }

    private static func text(for instruction: RoomCaptureSession.Instruction) -> String? {
        switch instruction {
        case .moveCloseToWall: return "Podejdź bliżej ściany"
        case .moveAwayFromWall: return "Odsuń się od ściany"
        case .slowDown: return "Zwolnij ruch telefonu"
        case .turnOnLight: return "Za ciemno – włącz światło"
        case .lowTexture: return "Za mało detali – skieruj telefon na inny fragment"
        case .normal: return nil
        @unknown default: return nil
        }
    }
}
#endif
