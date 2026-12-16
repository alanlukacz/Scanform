import SwiftUI

/// SETTINGS tab: units, scan quality, export defaults, storage, device and app information.
struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var device: DeviceCapabilities

    @State private var freeBytes: Int64? = nil
    @State private var totalBytes: Int64? = nil
    @State private var tempBytes: Int64 = 0
    @State private var confirmDeleteAll = false

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Twoje imię (powitanie)", text: $settings.userName)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("Profil")
                }

                Section {
                    Picker("Jednostki", selection: $settings.unit) {
                        ForEach(LengthUnit.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Pomiary")
                } footer: {
                    Text("Wyniki pomiarów i wymiary modeli są pokazywane w wybranych jednostkach.")
                }

                Section {
                    Picker("Jakość", selection: $settings.quality) {
                        ForEach(ScanQuality.allCases) { Text($0.title).tag($0) }
                    }
                    Text(settings.quality.details)
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                    Toggle("Tekstura z kamery", isOn: $settings.textureEnabled)
                    Picker("Wygładzanie siatki", selection: $settings.smoothingLevel) {
                        Text("Wyłączone").tag(0)
                        Text("Lekkie").tag(1)
                        Text("Średnie").tag(2)
                        Text("Mocne").tag(3)
                    }
                    Picker("Podgląd siatki na żywo", selection: $settings.liveMeshStyle) {
                        ForEach(LiveMeshStyle.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Haptyka", isOn: $settings.hapticsEnabled)
                } header: {
                    Text("Skanowanie")
                } footer: {
                    Text("Parametry są dodatkowo dopasowywane do urządzenia (\(device.tier.title)) i trybu oszczędzania energii.")
                }

                Section {
                    Picker("Domyślny format", selection: $settings.defaultExportFormat) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Jednostki pliku", selection: $settings.exportScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Oś Z w górę (OBJ/PLY/STL)", isOn: $settings.exportZUp)
                    Toggle("Wyśrodkuj model", isOn: $settings.exportCenterModel)
                    Toggle("Tekstura i kolory", isOn: $settings.exportIncludeColors)
                } header: {
                    Text("Eksport")
                }

                Section {
                    InfoRow(title: "Projekty", value: "\(store.projects.count) · \(Fmt.bytes(store.totalBytes))")
                    if let freeBytes {
                        InfoRow(
                            title: "Wolne miejsce",
                            value: Fmt.bytes(freeBytes) + (totalBytes.map { " z " + Fmt.bytes($0) } ?? ""),
                            valueColor: freeBytes < FileStorage.lowFreeBytesWarning ? Theme.warning : Theme.textPrimary
                        )
                    }
                    InfoRow(title: "Pliki tymczasowe", value: Fmt.bytes(tempBytes))
                    Button("Wyczyść pliki tymczasowe") {
                        FileStorage.clearTemporaryFiles()
                        refreshStorage()
                        Haptics.success()
                    }
                    Button("Usuń wszystkie projekty", role: .destructive) {
                        confirmDeleteAll = true
                    }
                    .disabled(store.projects.isEmpty)
                } header: {
                    Text("Pamięć")
                } footer: {
                    if let freeBytes, freeBytes < FileStorage.lowFreeBytesWarning {
                        Text("Mało wolnego miejsca – duże skany mogą się nie zapisać.")
                            .foregroundStyle(Theme.warning)
                    }
                }

                Section {
                    InfoRow(title: "Model", value: device.modelName)
                    InfoRow(title: "Identyfikator", value: device.modelIdentifier)
                    InfoRow(title: "iOS", value: device.systemVersion)
                    InfoRow(title: "LiDAR", value: device.hasLiDAR ? "Tak" : "Nie", valueColor: device.hasLiDAR ? Theme.success : Theme.danger)
                    InfoRow(title: "Głębia sceny", value: device.supportsSceneDepth ? "Tak" : "Nie")
                    InfoRow(title: "Klasyfikacja siatki", value: device.supportsMeshClassification ? "Tak" : "Nie")
                    InfoRow(title: "RoomPlan", value: device.supportsRoomPlan ? "Tak" : "Nie")
                    InfoRow(title: "Object Capture", value: device.supportsObjectCapture ? "Tak" : "Nie")
                    InfoRow(title: "Pamięć RAM", value: device.memoryDescription)
                    InfoRow(title: "Wydajność", value: device.tier.title)
                    InfoRow(title: "Temperatura", value: device.thermalDescription)
                    InfoRow(title: "Tryb oszczędzania", value: device.isLowPowerMode ? "Włączony" : "Wyłączony")
                } header: {
                    Text("Urządzenie")
                }

                Section {
                    InfoRow(title: "Wersja", value: appVersion)
                    InfoRow(title: "Technologie", value: "ARKit · RealityKit · RoomPlan · Model I/O · SceneKit")
                    InfoRow(title: "Formaty eksportu", value: "USDZ · OBJ · PLY · STL")
                } header: {
                    Text("O aplikacji")
                } footer: {
                    Text("Scanform – skaner 3D LiDAR. Wszystkie dane są zapisywane wyłącznie lokalnie na urządzeniu.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.screenGradient.ignoresSafeArea())
            .navigationTitle("Ustawienia")
            .tint(Theme.accent)
            .onAppear(perform: refreshStorage)
            .confirmationDialog("Usunąć wszystkie projekty?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Usuń \(store.projects.count) projektów", role: .destructive) {
                    store.deleteAll()
                    refreshStorage()
                    Haptics.warning()
                }
                Button("Anuluj", role: .cancel) {}
            } message: {
                Text("Wszystkie skany zostaną trwale usunięte z urządzenia.")
            }
        }
    }

    private func refreshStorage() {
        freeBytes = FileStorage.availableBytes()
        totalBytes = FileStorage.totalBytes()
        Task.detached(priority: .utility) {
            let size = FileStorage.temporaryFilesSize()
            await MainActor.run { tempBytes = size }
        }
    }
}
