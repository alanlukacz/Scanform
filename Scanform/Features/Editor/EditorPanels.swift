import SwiftUI
import simd

struct ViewToolPanel: View {
    @ObservedObject var model: EditorViewModel

    var body: some View {
        VStack(spacing: 12) {
            ChipPicker(items: DisplayMode.allCases, selection: $model.displayMode, title: { $0.title }, systemImage: { $0.systemImage })
            HStack(spacing: 6) {
                ForEach(CameraPreset.allCases) { preset in
                    Button {
                        model.applyCameraPreset(preset)
                        Haptics.tap()
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: preset.systemImage).font(.system(size: 14, weight: .semibold))
                            Text(preset.title).font(.system(size: 10, weight: .medium))
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 16) {
                Toggle("Orto", isOn: $model.orthographic)
                Toggle("Wymiary", isOn: $model.showDimensions)
                Toggle("Dziury", isOn: $model.showHoles)
            }
            .font(.system(size: 13, weight: .medium))
            .toggleStyle(.button)
            .tint(Theme.accent)
        }
        .padding(12)
        .glass(radius: 22)
    }
}

struct SelectToolPanel: View {
    @ObservedObject var model: EditorViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.lassoDrawing ? "Rysuj lasso wokół fragmentu" : "Dotknij fragmentu, aby zaznaczyć całą część")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text("\(Fmt.count(model.selectedCount)) zazn.")
                    .font(.monoSmall)
                    .foregroundStyle(model.selectedCount > 0 ? Theme.danger : Theme.textTertiary)
            }
            HStack(spacing: 8) {
                Picker("Narzędzie", selection: $model.lassoDrawing) {
                    Label("Lasso", systemImage: "lasso").tag(true)
                    Label("Fragment", systemImage: "hand.tap").tag(false)
                }
                .pickerStyle(.segmented)
                Picker("Tryb", selection: $model.selectionMode) {
                    ForEach(EditorViewModel.SelectionMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Toggle("Zaznaczaj przez model (także tylne ściany)", isOn: $model.selectThrough)
                .font(.system(size: 13))
                .tint(Theme.accent)
            HStack(spacing: 8) {
                Button(role: .destructive) { model.deleteSelection() } label: {
                    Label("Usuń", systemImage: "trash")
                }
                .buttonStyle(SecondaryButtonStyle(height: 42, tint: Theme.danger))
                .disabled(model.selectedCount == 0)
                Button { model.keepSelection() } label: {
                    Label("Zachowaj", systemImage: "scissors")
                }
                .buttonStyle(SecondaryButtonStyle(height: 42))
                .disabled(model.selectedCount == 0)
                Menu {
                    Button("Odwróć zaznaczenie") { model.invertSelection() }
                    Button("Wyczyść zaznaczenie") { model.clearSelection() }
                    Divider()
                    Button("Zamknij otwory (druk 3D)") { model.fillHoles() }
                    Button("Usuń luźne fragmenty (szum)") { model.removeFloatingFragments() }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 42, height: 42)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surfaceElevated))
                }
            }
        }
        .padding(12)
        .glass(radius: 22)
    }
}

struct CropToolPanel: View {
    @ObservedObject var model: EditorViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Przytnij model ramką – zostaje to, co wewnątrz")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            axisRow("X", axis: 0)
            axisRow("Y", axis: 1)
            axisRow("Z", axis: 2)
            HStack(spacing: 8) {
                Button("Resetuj") { model.resetCrop() }
                    .buttonStyle(SecondaryButtonStyle(height: 42))
                Button { model.applyCrop() } label: { Label("Przytnij", systemImage: "crop") }
                    .buttonStyle(PrimaryButtonStyle(height: 42))
            }
        }
        .padding(12)
        .glass(radius: 22)
    }

    private func axisRow(_ title: String, axis: Int) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 16)
            Slider(value: Binding(
                get: { Double(model.cropMin[axis]) },
                set: { model.cropMin[axis] = min(Float($0), model.cropMax[axis] - 0.02) }
            ), in: 0...1)
            Slider(value: Binding(
                get: { Double(model.cropMax[axis]) },
                set: { model.cropMax[axis] = max(Float($0), model.cropMin[axis] + 0.02) }
            ), in: 0...1)
        }
    }
}

struct MeasureToolPanel: View {
    @ObservedObject var model: EditorViewModel
    @State private var calibrating: SavedMeasurement? = nil
    @State private var trueLength = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChipPicker(items: MeasurementKind.allCases, selection: $model.measureKind, title: { $0.title }, systemImage: { $0.systemImage })
            HStack {
                Text(model.measureKind.instruction)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text("\(model.pendingPoints.count) pkt")
                    .font(.monoSmall)
            }
            if !model.pendingPoints.isEmpty {
                HStack(spacing: 8) {
                    Button("Cofnij punkt") { model.undoMeasurementPoint() }
                        .buttonStyle(SecondaryButtonStyle(height: 40))
                    if model.measureKind == .area {
                        Button("Zakończ") { model.finishMeasurement() }
                            .buttonStyle(PrimaryButtonStyle(height: 40))
                            .disabled(!model.canFinishMeasurement)
                    }
                }
            }
            if !model.measurements.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.measurements.reversed()) { measurement in
                            HStack {
                                Image(systemName: measurement.kind.systemImage)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 20)
                                Text(measurement.kind.title)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Text(measurement.formatted(model.unit))
                                    .font(.monoBody)
                                if measurement.kind != .area {
                                    Button {
                                        trueLength = Fmt.number(Double(measurement.value) * 1000, 1)
                                        calibrating = measurement
                                    } label: {
                                        Image(systemName: "scope")
                                            .foregroundStyle(Theme.accent)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Kalibruj wymiar")
                                }
                                Button {
                                    model.deleteMeasurement(measurement.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(Theme.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .frame(maxHeight: 130)
            }
        }
        .padding(12)
        .glass(radius: 22)
        .alert("Kalibracja wymiaru", isPresented: Binding(get: { calibrating != nil }, set: { if !$0 { calibrating = nil } })) {
            TextField("Wymiar w mm", text: $trueLength)
                .keyboardType(.decimalPad)
            Button("Anuluj", role: .cancel) { calibrating = nil }
            Button("Przeskaluj") {
                let cleaned = trueLength.filter { $0.isNumber || $0 == "," || $0 == "." }.replacingOccurrences(of: ",", with: ".")
                if let item = calibrating { model.calibrate(item.id, trueLength: (Float(cleaned) ?? 0) / 1000) }
                calibrating = nil
            }
        } message: {
            Text("Zmierz ten sam odcinek na prawdziwej części suwmiarką i wpisz wynik w milimetrach. Cały model zostanie dopasowany.")
        }
    }
}

struct InfoToolPanel: View {
    @ObservedObject var model: EditorViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let analysis = model.analysis {
                    let unit = model.unit
                    let size = analysis.size
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        StatTile(title: "Szerokość", value: Fmt.length(size.x, unit))
                        StatTile(title: "Wysokość", value: Fmt.length(size.y, unit))
                        StatTile(title: "Głębokość", value: Fmt.length(size.z, unit))
                    }
                    VStack(spacing: 8) {
                        InfoRow(title: "Rzut: długość × szerokość", value: Fmt.length(analysis.footprintLength, unit) + " × " + Fmt.length(analysis.footprintWidth, unit), systemImage: "square.dashed")
                        InfoRow(title: "Powierzchnia siatki", value: Fmt.area(analysis.surfaceArea, unit), systemImage: "skew")
                        if model.project?.mode == .room, let room = model.project?.roomSummary {
                            InfoRow(title: "Powierzchnia podłogi", value: Fmt.area(room.floorArea, .meters), systemImage: "square.split.bottomrightquarter")
                            InfoRow(title: "Kubatura (szac.)", value: Fmt.volume(room.estimatedVolume, .meters), systemImage: "cube")
                            InfoRow(title: "Ściany / drzwi / okna", value: "\(room.wallCount) / \(room.doorCount) / \(room.windowCount)", systemImage: "door.left.hand.open")
                            InfoRow(title: "Meble", value: "\(room.objectCount)", systemImage: "sofa")
                        } else if model.project?.mode != .space {
                            InfoRow(
                                title: analysis.isWatertight ? "Objętość" : "Objętość (szacowana)",
                                value: Fmt.volume(analysis.volume, unit),
                                systemImage: "cube.fill"
                            )
                        }
                        InfoRow(title: "Trójkąty / wierzchołki", value: Fmt.count(analysis.triangleCount) + " / " + Fmt.count(analysis.vertexCount), systemImage: "triangle")
                        InfoRow(
                            title: "Brakujące fragmenty",
                            value: analysis.isWatertight ? "Brak – siatka zamknięta" : "\(analysis.holeCount) otw. · krawędź \(Fmt.length(analysis.largestLoopPerimeter, unit))",
                            systemImage: "circle.dashed",
                            valueColor: analysis.holeCount > 0 ? Theme.warning : Theme.success
                        )
                        if let project = model.project {
                            InfoRow(title: "Metoda", value: project.method.title, systemImage: "viewfinder")
                            InfoRow(title: "Utworzono", value: Fmt.date(project.createdAt), systemImage: "calendar")
                            InfoRow(title: "Czas skanowania", value: Fmt.duration(project.scanDuration), systemImage: "timer")
                            InfoRow(title: "Rozmiar plików", value: Fmt.bytes(project.fileSizeBytes), systemImage: "internaldrive")
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surfaceElevated))
                    if !analysis.isWatertight && analysis.holeCount > 0 {
                        Button {
                            model.tool = .view
                            model.showHoles = true
                        } label: {
                            Label("Pokaż brakujące fragmenty na modelu", systemImage: "eye")
                        }
                        .buttonStyle(SecondaryButtonStyle(height: 40))
                    }
                } else {
                    ProgressView("Analiza geometrii…").frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxHeight: 360)
        .padding(12)
        .glass(radius: 22)
    }
}
