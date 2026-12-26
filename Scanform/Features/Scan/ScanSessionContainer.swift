import SwiftUI

/// Full-screen host for the selected capture method.
struct ScanSessionContainer: View {
    let launch: ScanLaunch

    var body: some View {
        Group {
            switch launch.method {
            case .lidarMesh:
                MeshScanView(launch: launch)
            case .roomPlan:
                RoomScanView()
            case .objectCapture:
                ObjectCaptureFlowView(importDirectory: launch.importDirectory)
            }
        }
        .statusBarHidden(true)
    }
}

/// Final screen shown after a project has been saved.
struct ScanCompletedView: View {
    let projectID: UUID
    let onClose: () -> Void
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                Circle().fill(Theme.success.opacity(0.15)).frame(width: 96, height: 96)
                Image(systemName: "checkmark")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(Theme.success)
            }
            VStack(spacing: 8) {
                Text("Skan zapisany")
                    .font(.display(28))
                if let project = store.project(with: projectID) {
                    Text(project.name)
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if let project = store.project(with: projectID) {
                ProjectThumbnail(project: project, cornerRadius: 20)
                    .frame(height: 220)
                    .padding(.horizontal, 24)
                if let analysis = project.analysis {
                    HStack(spacing: 10) {
                        StatTile(title: "Trójkąty", value: Fmt.count(analysis.triangleCount), systemImage: "triangle")
                        StatTile(title: "Wymiary", value: dimensions(analysis), systemImage: "cube")
                    }
                    .padding(.horizontal, 24)
                }
            }
            Spacer()
            VStack(spacing: 12) {
                Button {
                    let id = projectID
                    onClose()
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        router.openEditor(for: id)
                    }
                } label: {
                    Label("Otwórz w edytorze", systemImage: "cube.transparent")
                }
                .buttonStyle(PrimaryButtonStyle())
                Button("Gotowe", action: onClose)
                    .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }

    private func dimensions(_ analysis: MeshAnalysisReport) -> String {
        let s = analysis.size
        let unit = settings.unit
        let values = [s.x, s.y, s.z].map { Fmt.number(Double($0) / unit.metersPerUnit, unit == .meters ? 2 : 0) }
        return values.joined(separator: "×") + " " + unit.symbol
    }
}

/// Processing overlay with progress and cancel.
struct ProcessingOverlay: View {
    let title: String
    let stage: String
    let progress: Double
    var onCancel: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()
            VStack(spacing: 22) {
                ProgressRing(progress: progress, size: 132)
                VStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 20, weight: .semibold))
                    Text(stage)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .animation(.easeOut, value: stage)
                }
                if let onCancel {
                    Button("Anuluj", role: .cancel, action: onCancel)
                        .buttonStyle(SecondaryButtonStyle(height: 44, tint: Theme.danger))
                        .frame(width: 180)
                }
            }
            .padding(28)
            .glass(radius: 28)
            .padding(.horizontal, 32)
        }
    }
}
