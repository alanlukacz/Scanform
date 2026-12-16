import SwiftUI

#if canImport(RoomPlan)
/// RoomPlan capture screen with Apple's live room visualisation and our controls.
struct RoomScanView: View {
    @StateObject private var model = RoomScanViewModel()
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var settings: AppSettings
    @State private var confirmExit = false

    var body: some View {
        ZStack {
            RoomCaptureContainer(model: model)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                topBar
                if let instruction = model.instruction, model.phase == .scanning {
                    HintBanner(text: instruction, isWarning: true)
                }
                Spacer()
                switch model.phase {
                case .scanning:
                    Button {
                        model.finishScanning()
                    } label: {
                        Label("Zakończ skanowanie", systemImage: "checkmark")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                case .processing:
                    HStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("RoomPlan przetwarza pomieszczenie…")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .padding(16)
                    .glass()
                case .review:
                    reviewPanel
                case .saving:
                    HStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("Zapisywanie projektu…")
                    }
                    .padding(16)
                    .glass()
                case .failed(let message):
                    VStack(spacing: 12) {
                        HintBanner(text: message, isWarning: true)
                        Button("Zamknij") { close() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                case .saved:
                    EmptyView()
                }
            }
            .padding(16)

            if case .saved(let id) = model.phase {
                ScanCompletedView(projectID: id) { close() }
            }
        }
        .onDisappear { model.teardown() }
        .confirmationDialog("Zakończyć bez zapisywania?", isPresented: $confirmExit, titleVisibility: .visible) {
            Button("Odrzuć skan", role: .destructive) { close() }
            Button("Kontynuuj", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            GlassIconButton(systemName: "xmark") {
                if model.phase == .scanning || model.phase == .review { confirmExit = true } else { close() }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Room Scan · RoomPlan")
                    .font(.system(size: 15, weight: .semibold))
                Text(Fmt.duration(model.elapsed))
                    .font(.monoSmall)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            HStack(spacing: 10) {
                RoomCounter(systemImage: "square.split.bottomrightquarter", value: model.wallCount)
                RoomCounter(systemImage: "door.left.hand.open", value: model.doorCount)
                RoomCounter(systemImage: "window.vertical.closed", value: model.windowCount)
                RoomCounter(systemImage: "sofa", value: model.objectCount)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glass(radius: 26)
    }

    private var reviewPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pomieszczenie gotowe")
                .font(.system(size: 18, weight: .semibold))
            if let summary = model.summary {
                HStack(spacing: 10) {
                    StatTile(title: "Podłoga", value: Fmt.area(summary.floorArea, .meters), systemImage: "square.dashed")
                    StatTile(title: "Wysokość", value: Fmt.length(summary.wallHeight, settings.unit), systemImage: "arrow.up.and.down")
                }
                HStack(spacing: 10) {
                    StatTile(title: "Ściany", value: "\(summary.wallCount)", systemImage: "square.split.bottomrightquarter")
                    StatTile(title: "Drzwi / okna", value: "\(summary.doorCount) / \(summary.windowCount)", systemImage: "door.left.hand.open")
                    StatTile(title: "Meble", value: "\(summary.objectCount)", systemImage: "sofa")
                }
            }
            Button {
                Task { await model.save(to: store) }
            } label: {
                Label("Zapisz projekt", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(16)
        .glass(radius: 24)
    }

    private func close() {
        model.teardown()
        router.activeScan = nil
    }
}

private struct RoomCounter: View {
    let systemImage: String
    let value: Int

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("\(value)")
                .font(.monoSmall)
        }
    }
}
#else
struct RoomScanView: View {
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        VStack(spacing: 16) {
            EmptyStateView(systemImage: "sofa", title: "RoomPlan niedostępny", message: "Ta kompilacja nie zawiera frameworka RoomPlan.")
            Button("Zamknij") { router.activeScan = nil }
                .buttonStyle(SecondaryButtonStyle())
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }
}
#endif
