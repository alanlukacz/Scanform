import RealityKit
import SwiftUI

#if !targetEnvironment(simulator)
/// Guided Object Capture (photogrammetry) flow.
struct ObjectCaptureFlowView: View {
    @StateObject private var model: ObjectCaptureViewModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: ProjectStore
    @State private var confirmExit = false

    init(importDirectory: URL? = nil) {
        _model = StateObject(wrappedValue: ObjectCaptureViewModel(importDirectory: importDirectory))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session = model.session {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
            }

            VStack(spacing: 12) {
                topBar
                ForEach(model.feedback, id: \.self) { message in
                    HintBanner(text: message, isWarning: true)
                }
                Spacer()
                controls
            }
            .padding(16)

            switch model.phase {
            case .reconstructing, .saving:
                ProcessingOverlay(
                    title: "Rekonstrukcja 3D",
                    stage: model.reconstructionStatus + " Może to potrwać kilka minut – nie zamykaj aplikacji.",
                    progress: model.reconstructionProgress,
                    onCancel: model.phase == .reconstructing ? { model.cancelReconstruction() } : nil
                )
            case .saved(let id):
                ScanCompletedView(projectID: id) { close() }
            case .failed(let message):
                failedView(message)
            default:
                EmptyView()
            }
        }
        .onAppear {
            model.attach(store: store)
            model.start()
        }
        .onDisappear { model.teardown() }
        .confirmationDialog("Przerwać Object Capture?", isPresented: $confirmExit, titleVisibility: .visible) {
            Button("Przerwij i usuń zdjęcia", role: .destructive) {
                model.cancel()
                router.activeScan = nil
            }
            Button("Kontynuuj", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            GlassIconButton(systemName: "xmark") { confirmExit = true }
            VStack(alignment: .leading, spacing: 2) {
                Text("Object Scan · Object Capture")
                    .font(.system(size: 15, weight: .semibold))
                Text(statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if model.phase == .capturing || model.phase == .finishing {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(model.shotCount)")
                        .font(.monoBody)
                    Text("zdjęć · przejście \(model.passNumber)")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glass(radius: 26)
    }

    private var statusText: String {
        switch model.phase {
        case .initializing: return "Uruchamianie kamery…"
        case .ready: return "Wyceluj w obiekt"
        case .detecting: return "Dopasuj ramkę do obiektu"
        case .capturing: return model.scanPassCompleted ? "Przejście zakończone" : "Obejdź obiekt dookoła"
        case .finishing: return "Kończenie przechwytywania…"
        case .reconstructing: return "Rekonstrukcja"
        case .saving: return "Zapisywanie"
        case .saved: return "Gotowe"
        case .failed: return "Błąd"
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch model.phase {
        case .ready:
            Button { model.detectObject() } label: { Label("Wykryj obiekt", systemImage: "viewfinder") }
                .buttonStyle(PrimaryButtonStyle())
        case .detecting:
            Button { model.startCapturing() } label: { Label("Rozpocznij przechwytywanie", systemImage: "camera.aperture") }
                .buttonStyle(PrimaryButtonStyle())
        case .capturing:
            if model.scanPassCompleted {
                VStack(spacing: 10) {
                    Text("Okrążenie ukończone. Zrób kolejne z innej wysokości lub odwróć obiekt, aby zeskanować spód.")
                        .font(.system(size: 14))
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .glass(radius: 16)
                    HStack(spacing: 10) {
                        Button("Kolejne przejście") { model.beginNewPass(flipped: false) }
                            .buttonStyle(SecondaryButtonStyle())
                        Button("Obiekt odwrócony") { model.beginNewPass(flipped: true) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    Button { model.finishCapture() } label: { Label("Zakończ i przetwórz", systemImage: "checkmark") }
                        .buttonStyle(PrimaryButtonStyle())
                }
            } else {
                Button { model.finishCapture() } label: { Label("Zakończ wcześniej", systemImage: "checkmark") }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(model.shotCount < 20)
                    .opacity(model.shotCount < 20 ? 0.5 : 1)
            }
        default:
            EmptyView()
        }
    }

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(Theme.warning)
            Text(message)
                .multilineTextAlignment(.center)
            if model.canRetry {
                Button("Spróbuj ponownie") { model.retryReconstruction() }
                    .buttonStyle(PrimaryButtonStyle(height: 48))
                    .frame(width: 200)
            }
            Button("Zamknij") { close() }
                .buttonStyle(SecondaryButtonStyle())
                .frame(width: 200)
        }
        .padding(28)
        .glass(radius: 28)
        .padding(32)
    }

    private func close() {
        model.teardown()
        router.activeScan = nil
    }
}
#else
struct ObjectCaptureFlowView: View {
    var importDirectory: URL? = nil
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        VStack(spacing: 16) {
            EmptyStateView(systemImage: "camera.aperture", title: "Object Capture niedostępny", message: "Object Capture działa tylko na fizycznym iPhonie z LiDAR.")
            Button("Zamknij") { router.activeScan = nil }
                .buttonStyle(SecondaryButtonStyle())
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }
}
#endif
