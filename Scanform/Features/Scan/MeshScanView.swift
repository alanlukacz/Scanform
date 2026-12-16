import ARKit
import RealityKit
import SwiftUI

struct ARViewContainer: UIViewRepresentable {
    let arView: ARView

    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

/// Live LiDAR scanning screen: camera + mesh preview, quality, timer, coverage, controls.
struct MeshScanView: View {
    @StateObject private var model: MeshScanViewModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmExit = false
    @State private var showStats = true

    init(launch: ScanLaunch) {
        _model = StateObject(wrappedValue: MeshScanViewModel(launch: launch))
    }

    var body: some View {
        ZStack {
            ARViewContainer(arView: model.arView)
                .ignoresSafeArea()
                .gesture(SpatialTapGesture().onEnded { value in
                    model.handleTap(at: value.location)
                })

            if model.phase == .scanning || model.phase == .placingTarget {
                Reticle(active: model.phase == .scanning)
                    .allowsHitTesting(false)
            }

            VStack(spacing: 12) {
                topBar
                if let hint = model.hint {
                    HintBanner(text: hint, isWarning: model.quality.level == .poor && model.phase == .scanning)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let warning = model.warning {
                    HintBanner(text: warning, isWarning: true, systemImage: "thermometer.high")
                }
                HStack(alignment: .top) {
                    Spacer()
                    if showStats { statsPanel }
                }
                Spacer()
                if model.phase == .placingTarget, model.region != nil {
                    TargetSizePanel(model: model, unit: settings.unit)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if model.isObjectMode && (model.phase == .scanning || model.phase == .paused) && model.region != nil {
                    CoverageRing(coverage: model.coverage)
                        .frame(width: 110, height: 110)
                        .allowsHitTesting(false)
                }
                controls
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .animation(.easeInOut(duration: 0.25), value: model.hint)
            .animation(.easeInOut(duration: 0.25), value: model.phase)

            if model.phase == .processing {
                ProcessingOverlay(
                    title: "Przetwarzanie skanu",
                    stage: model.processingStage,
                    progress: model.processingProgress,
                    onCancel: { model.cancelProcessing() }
                )
                .transition(.opacity)
            }

            if case .completed(let id) = model.phase {
                ScanCompletedView(projectID: id) { close() }
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            model.attach(store: store)
            model.start()
        }
        .onDisappear { model.teardown() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.handleBackground() }
        }
        .alert("Skanowanie", isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
        .confirmationDialog("Zakończyć bez zapisywania?", isPresented: $confirmExit, titleVisibility: .visible) {
            Button("Odrzuć skan", role: .destructive) { close() }
            Button("Kontynuuj skanowanie", role: .cancel) {}
        } message: {
            Text("Zeskanowana geometria zostanie utracona.")
        }
    }

    // MARK: Subviews

    private var topBar: some View {
        HStack(spacing: 10) {
            GlassIconButton(systemName: "xmark") {
                if model.triangleCount > 0, model.phase != .processing {
                    if model.phase == .scanning { model.pause() }
                    confirmExit = true
                } else {
                    close()
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.launch.mode.title)
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.isRecording ? Theme.danger : Theme.textTertiary)
                        .frame(width: 7, height: 7)
                    Text(Fmt.duration(model.elapsed))
                        .font(.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            QualityPill(report: model.quality)
            GlassIconButton(systemName: showStats ? "chart.bar.fill" : "chart.bar", size: 40) {
                withAnimation { showStats.toggle() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glass(radius: 26)
    }

    private var statsPanel: some View {
        VStack(alignment: .trailing, spacing: 6) {
            StatLine(title: "Trójkąty", value: Fmt.count(model.triangleCount))
            StatLine(title: "Wierzchołki", value: Fmt.count(model.vertexCount))
            StatLine(title: "Powierzchnia", value: Fmt.area(model.scannedArea, .meters))
            if let distance = model.quality.distance {
                StatLine(title: "Odległość", value: Fmt.length(distance, .meters))
            }
            if model.launch.options.textureEnabled {
                StatLine(title: "Klatki tekstury", value: "\(model.keyframeCount)/\(model.launch.options.maxKeyframes)")
            }
            if model.isObjectMode && model.region != nil {
                StatLine(title: "Pokrycie", value: "\(Int((model.coverage.completeness * 100).rounded()))%")
            }
        }
        .padding(10)
        .glass(radius: 14)
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    private var controls: some View {
        HStack(alignment: .center) {
            VStack(spacing: 6) {
                GlassIconButton(systemName: "arrow.counterclockwise", size: 48) {
                    model.restart()
                    Haptics.tap()
                }
                .disabled(model.phase == .processing)
                Text("Od nowa").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            .frame(width: 80)

            Spacer()

            centerButton

            Spacer()

            VStack(spacing: 6) {
                if model.phase == .placingTarget {
                    GlassIconButton(systemName: "rectangle.dashed", size: 48) { model.skipTarget() }
                    Text("Bez ramki").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else if model.phase == .ready && model.isObjectMode {
                    GlassIconButton(systemName: "cube.transparent", size: 48) { model.editTarget() }
                    Text("Ramka").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else {
                    GlassIconButton(systemName: "checkmark", size: 48, isActive: model.canFinish) {
                        model.finish()
                    }
                    .disabled(!model.canFinish)
                    .opacity(model.canFinish ? 1 : 0.5)
                    Text("Zakończ").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: 80)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .glass(radius: 30)
        .overlay(alignment: .topTrailing) {
            Menu {
                Picker("Podgląd siatki", selection: $model.liveStyle) {
                    ForEach(LiveMeshStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                Toggle("Pokaż siatkę", isOn: $model.meshVisible)
            } label: {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(.ultraThinMaterial))
            }
            .offset(x: -6, y: -40)
        }
    }

    @ViewBuilder
    private var centerButton: some View {
        if model.phase == .placingTarget {
            Button {
                model.confirmTarget()
            } label: {
                Text("Potwierdź")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 120, height: 56)
                    .background(Capsule().fill(model.region == nil ? AnyShapeStyle(Color.gray.opacity(0.4)) : AnyShapeStyle(Theme.accentGradient)))
            }
            .disabled(model.region == nil)
        } else {
            RecordButton(state: recordState) {
                model.toggleRecording()
            }
            .disabled(!(model.phase == .ready || model.phase == .scanning || model.phase == .paused))
        }
    }

    private var recordState: RecordButton.Kind {
        switch model.phase {
        case .scanning: return .recording
        case .paused: return .paused
        default: return .idle
        }
    }

    private func close() {
        model.teardown()
        router.activeScan = nil
    }
}

// MARK: - HUD components

struct RecordButton: View {
    enum Kind { case idle, recording, paused }
    let state: Kind
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.9), lineWidth: 4)
                    .frame(width: 76, height: 76)
                Group {
                    switch state {
                    case .idle:
                        Circle().fill(Theme.danger).frame(width: 60, height: 60)
                    case .recording:
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.danger).frame(width: 30, height: 30)
                    case .paused:
                        Image(systemName: "play.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 60, height: 60)
                            .background(Circle().fill(Theme.accent))
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: state)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == .recording ? "Wstrzymaj skanowanie" : "Rozpocznij skanowanie")
    }
}

struct QualityPill: View {
    let report: ScanQualityReport

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(report.level.color).frame(width: 8, height: 8)
            Text(report.level.title)
                .font(.system(size: 12, weight: .semibold))
            Text("\(report.score)")
                .font(.monoSmall)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(report.level.color.opacity(0.16)))
        .animation(.easeOut(duration: 0.2), value: report.level)
    }
}

struct HintBanner: View {
    let text: String
    var isWarning = false
    var systemImage = "info.circle.fill"

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : systemImage)
                .foregroundStyle(isWarning ? Theme.warning : Theme.accent)
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glass(radius: 16)
    }
}

struct StatLine: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
            Text(value)
                .font(.monoSmall)
                .foregroundStyle(Theme.textPrimary)
        }
    }
}

struct Reticle: View {
    let active: Bool

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Color.white.opacity(active ? 0.8 : 0.5), lineWidth: 1.5)
                .frame(width: 34, height: 34)
            Circle()
                .fill(active ? Theme.accent : Color.white.opacity(0.7))
                .frame(width: 5, height: 5)
        }
    }
}

/// Ring of 24 sectors showing from which directions the object has been scanned.
struct CoverageRing: View {
    let coverage: CoverageSnapshot

    var body: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2 - 8
                let count = coverage.sectors.count
                for i in 0..<count {
                    let start = Angle.degrees(Double(i) / Double(count) * 360 - 90 + 1.5)
                    let end = Angle.degrees(Double(i + 1) / Double(count) * 360 - 90 - 1.5)
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
                    let value = coverage.sectors[i]
                    let color: Color = value >= 1 ? Theme.success : (value > 0 ? Theme.accent : Color.white.opacity(0.18))
                    context.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: 9, lineCap: .butt))
                }
                let inner = radius - 14
                var top = Path()
                top.addArc(center: center, radius: inner, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * Double(coverage.top)), clockwise: false)
                context.stroke(top, with: .color(Theme.success.opacity(0.9)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            VStack(spacing: 0) {
                Text("\(Int((coverage.completeness * 100).rounded()))%")
                    .font(.system(size: 18, weight: .bold))
                    .monospacedDigit()
                Text("pokrycia")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(6)
        .background(Circle().fill(.ultraThinMaterial))
        .animation(.easeOut(duration: 0.3), value: coverage)
    }
}

/// Sliders that resize the object target box.
struct TargetSizePanel: View {
    @ObservedObject var model: MeshScanViewModel
    let unit: LengthUnit

    var body: some View {
        if let region = model.region {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Ramka obiektu")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button {
                        model.nudgeRegionBase(by: -0.01)
                    } label: { Image(systemName: "arrow.down.to.line") }
                    Button {
                        model.nudgeRegionBase(by: 0.01)
                    } label: { Image(systemName: "arrow.up.to.line") }
                }
                .font(.system(size: 14, weight: .semibold))
                sizeSlider("Szerokość", value: region.size.x) { model.updateRegionSize(width: $0) }
                sizeSlider("Głębokość", value: region.size.z) { model.updateRegionSize(depth: $0) }
                sizeSlider("Wysokość", value: region.size.y) { model.updateRegionSize(height: $0) }
                Text("Dotknij innego miejsca, aby przenieść ramkę.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(14)
            .glass(radius: 20)
        }
    }

    private func sizeSlider(_ title: String, value: Float, onChange: @escaping (Float) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 72, alignment: .leading)
            Slider(
                value: Binding(get: { Double(value) }, set: { onChange(Float($0)) }),
                in: Double(TargetRegion.minimumSize)...Double(TargetRegion.maximumSize)
            )
            Text(Fmt.length(value, unit))
                .font(.monoSmall)
                .frame(width: 70, alignment: .trailing)
        }
    }
}
