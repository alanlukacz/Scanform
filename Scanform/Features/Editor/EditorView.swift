import SceneKit
import SwiftUI

struct ModelSceneView: UIViewRepresentable {
    let controller: ModelSceneController

    func makeUIView(context: Context) -> SCNView { controller.view }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

/// 3D model editor: viewing, selection & deletion, cropping, measurements, info and export.
struct EditorView: View {
    @StateObject private var model: EditorViewModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var settings: AppSettings

    @State private var showRename = false
    @State private var renameText = ""
    @State private var confirmDiscard = false
    @State private var confirmSaveOriginal = false
    @State private var showExport = false
    @State private var lassoPoints: [CGPoint] = []

    init(projectID: UUID) {
        _model = StateObject(wrappedValue: EditorViewModel(projectID: projectID))
    }

    var body: some View {
        ZStack {
            Color(Theme.uiViewerBackground).ignoresSafeArea()
            ModelSceneView(controller: model.controller)
                .ignoresSafeArea()

            if model.tool == .select && model.lassoDrawing {
                LassoOverlay(points: $lassoPoints) { polygon in
                    model.applyLasso(polygon)
                }
                .ignoresSafeArea()
            }

            VStack(spacing: 10) {
                topBar
                if let message = model.message {
                    HintBanner(text: message)
                        .onTapGesture { model.message = nil }
                        .task(id: message) {
                            try? await Task.sleep(nanoseconds: 3_500_000_000)
                            if model.message == message { model.message = nil }
                        }
                }
                Spacer()
                toolPanel
                toolBar
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .animation(.easeInOut(duration: 0.22), value: model.tool)

            if model.isLoading {
                ProgressView("Wczytywanie modelu…")
                    .padding(24)
                    .glass()
            } else if let error = model.errorMessage {
                VStack(spacing: 14) {
                    Text(error).multilineTextAlignment(.center)
                    Button("Zamknij") { router.openProject = nil }
                        .buttonStyle(SecondaryButtonStyle())
                }
                .padding(24)
                .glass()
                .padding(32)
            }
            if model.isBusy {
                ProgressView().scaleEffect(1.3).padding(24).glass()
            }
        }
        .preferredColorScheme(.dark)
        .task { await model.load(store: store, unit: settings.unit) }
        .onChange(of: settings.unit) { _, newUnit in model.unit = newUnit }
        .alert("Nazwa projektu", isPresented: $showRename) {
            TextField("Nazwa", text: $renameText)
            Button("Anuluj", role: .cancel) {}
            Button("Zapisz") { model.rename(to: renameText) }
        }
        .confirmationDialog("Masz niezapisane zmiany", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Zapisz i zamknij") {
                Task {
                    if await model.save() { router.openProject = nil }
                }
            }
            Button("Odrzuć zmiany", role: .destructive) { router.openProject = nil }
            Button("Anuluj", role: .cancel) {}
        }
        .confirmationDialog("Zapisać edycję?", isPresented: $confirmSaveOriginal, titleVisibility: .visible) {
            Button("Zapisz") { Task { await model.save() } }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Oryginalny model RoomPlan / Object Capture zostanie zastąpiony edytowaną siatką. Eksport USDZ będzie zawierał edytowaną wersję.")
        }
        .sheet(isPresented: $showExport) {
            if let project = model.project, let mesh = model.mesh {
                ExportSheet(
                    project: project,
                    mesh: mesh,
                    textureJPEG: model.textureData,
                    originalModelURL: model.originalModelURL
                )
                .environmentObject(store)
                .environmentObject(settings)
            }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            GlassIconButton(systemName: "chevron.left") {
                if model.hasUnsavedChanges { confirmDiscard = true } else { router.openProject = nil }
            }
            Button {
                renameText = model.project?.name ?? ""
                showRename = true
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(model.project?.name ?? "Projekt")
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            Spacer()
            GlassIconButton(systemName: "arrow.uturn.backward", size: 40) { model.undo() }
                .disabled(!model.canUndo)
                .opacity(model.canUndo ? 1 : 0.4)
            GlassIconButton(systemName: "square.and.arrow.down", size: 40, isActive: model.hasUnsavedChanges) {
                if model.project?.hasOriginalModel == true {
                    confirmSaveOriginal = true
                } else {
                    Task { await model.save() }
                }
            }
            .disabled(!model.hasUnsavedChanges)
            .opacity(model.hasUnsavedChanges ? 1 : 0.4)
            GlassIconButton(systemName: "square.and.arrow.up", size: 40) { showExport = true }
                .disabled(model.mesh == nil)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .glass(radius: 26)
    }

    private var subtitle: String {
        guard let mesh = model.mesh else { return model.project?.mode.title ?? "" }
        let unsaved = model.hasUnsavedChanges ? " · niezapisane" : ""
        return "\(Fmt.count(mesh.triangleCount)) trójkątów\(unsaved)"
    }

    // MARK: Tool bar

    private var toolBar: some View {
        HStack(spacing: 4) {
            ForEach(EditorViewModel.Tool.allCases) { tool in
                let selected = model.tool == tool
                Button {
                    model.tool = tool
                    Haptics.tap()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tool.systemImage)
                            .font(.system(size: 17, weight: .semibold))
                        Text(tool.title)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Theme.accent : Color.clear))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .glass(radius: 22)
    }

    @ViewBuilder
    private var toolPanel: some View {
        switch model.tool {
        case .view:
            ViewToolPanel(model: model)
        case .select:
            SelectToolPanel(model: model)
        case .crop:
            CropToolPanel(model: model)
        case .measure:
            MeasureToolPanel(model: model)
        case .info:
            InfoToolPanel(model: model)
        }
    }
}

/// Freehand lasso drawn with one finger; the polygon is handed over when the finger lifts.
struct LassoOverlay: View {
    @Binding var points: [CGPoint]
    let onComplete: ([CGPoint]) -> Void

    var body: some View {
        Canvas { context, _ in
            guard points.count > 1 else { return }
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            context.fill(path, with: .color(Theme.accent.opacity(0.15)))
            context.stroke(path, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [6, 4]))
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if let last = points.last {
                        let dx = last.x - value.location.x, dy = last.y - value.location.y
                        if dx * dx + dy * dy < 16 { return }
                    }
                    points.append(value.location)
                }
                .onEnded { _ in
                    let polygon = points
                    points.removeAll()
                    if polygon.count >= 3 { onComplete(polygon) }
                }
        )
    }
}
