import SwiftUI

/// Export settings, conversion progress and the system share sheet.
struct ExportSheet: View {
    let project: ScanProject
    let providedMesh: ScanMesh?
    let providedTexture: Data?
    let providedOriginalURL: URL?

    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var format: ExportFormat = .usdz
    @State private var scale: ExportScale = .meters
    @State private var zUp = false
    @State private var center = true
    @State private var includeColors = true
    @State private var preferOriginal = true
    @State private var isExporting = false
    @State private var progress: Double = 0
    @State private var errorMessage: String? = nil
    @State private var shareItem: ShareItem? = nil
    @State private var exportTask: Task<Void, Never>? = nil

    init(project: ScanProject, mesh: ScanMesh?, textureJPEG: Data? = nil, originalModelURL: URL? = nil) {
        self.project = project
        self.providedMesh = mesh
        self.providedTexture = textureJPEG
        self.providedOriginalURL = originalModelURL
    }

    private var hasOriginal: Bool {
        providedMesh == nil ? project.hasOriginalModel : providedOriginalURL != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        ProjectThumbnail(project: project, cornerRadius: 12)
                            .frame(width: 72, height: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(project.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                            if let analysis = project.analysis {
                                Text("\(Fmt.count(analysis.triangleCount)) trójkątów · \(Fmt.bytes(project.fileSizeBytes))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Format")
                        ForEach(ExportFormat.allCases) { item in
                            Button {
                                format = item
                                Haptics.tap()
                            } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Text(item.title)
                                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                                        .foregroundStyle(format == item ? Color.white : Theme.accent)
                                        .frame(width: 54, height: 34)
                                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(format == item ? Theme.accent : Theme.accentSoft))
                                    Text(item.details)
                                        .font(.system(size: 13))
                                        .foregroundStyle(Theme.textSecondary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(format == item ? Theme.accent : Theme.stroke, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Opcje")
                        VStack(spacing: 12) {
                            Picker("Jednostki pliku", selection: $scale) {
                                ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            Toggle("Wyśrodkuj i postaw na podłożu", isOn: $center)
                            if format != .usdz {
                                Toggle("Oś Z w górę (druk 3D / CAD)", isOn: $zUp)
                            }
                            if format != .stl {
                                Toggle(format == .ply ? "Kolory wierzchołków" : "Tekstura i kolory", isOn: $includeColors)
                            }
                            if format == .usdz && hasOriginal {
                                Toggle("Oryginalny model (RoomPlan / Object Capture)", isOn: $preferOriginal)
                            }
                        }
                        .font(.system(size: 14))
                        .tint(Theme.accent)
                        .card(padding: 14)
                    }

                    if let errorMessage {
                        HintBanner(text: errorMessage, isWarning: true)
                    }

                    if isExporting {
                        VStack(spacing: 10) {
                            ProgressView(value: progress)
                                .tint(Theme.accent)
                            HStack {
                                Text("Konwersja do \(format.title)…")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Button("Anuluj") { exportTask?.cancel() }
                                    .font(.system(size: 13, weight: .semibold))
                            }
                        }
                    } else {
                        Button {
                            startExport()
                        } label: {
                            Label("Eksportuj i udostępnij", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle("Eksport")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zamknij") {
                        exportTask?.cancel()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            format = settings.defaultExportFormat
            scale = settings.exportScale
            zUp = settings.exportZUp
            center = settings.exportCenterModel
            includeColors = settings.exportIncludeColors
            if format == .stl {
                scale = .millimeters
                zUp = true
            }
        }
        .onChange(of: format) { _, newFormat in
            // Slicers read STL numbers as millimetres with Z up.
            if newFormat == .stl {
                scale = .millimeters
                zUp = true
            } else {
                scale = settings.exportScale
                zUp = settings.exportZUp
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: item.urls)
                .presentationDetents([.medium, .large])
        }
    }

    private func startExport() {
        errorMessage = nil
        isExporting = true
        progress = 0
        let options = ExportOptions(
            format: format,
            scale: scale,
            zUp: zUp,
            centerOnOrigin: center,
            includeColors: includeColors,
            includeTexture: includeColors,
            preferOriginalModel: preferOriginal
        )
        let projectID = project.id
        let name = project.name
        let original: URL? = providedMesh == nil
            ? (project.hasOriginalModel ? store.originalModelURL(for: projectID) : nil)
            : providedOriginalURL
        let texture = providedMesh == nil ? store.textureData(projectID) : providedTexture
        let preloaded = providedMesh

        exportTask = Task {
            do {
                let mesh: ScanMesh
                if let preloaded {
                    mesh = preloaded
                } else {
                    mesh = try await store.loadMesh(projectID)
                }
                let input = ModelExporter.Input(name: name, mesh: mesh, textureJPEG: texture, originalModelURL: original, options: options)
                let work = Task.detached(priority: .userInitiated) { () throws -> URL in
                    try ModelExporter.export(input) { value in
                        Task { @MainActor in progress = value }
                    }
                }
                let url = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }
                isExporting = false
                Haptics.success()
                shareItem = ShareItem(urls: [url])
            } catch is CancellationError {
                isExporting = false
            } catch {
                isExporting = false
                errorMessage = error.localizedDescription
                Haptics.error()
            }
        }
    }
}
