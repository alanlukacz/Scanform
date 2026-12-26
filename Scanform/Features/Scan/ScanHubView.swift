import PhotosUI
import SwiftUI

/// SCAN tab: choose a mode and method, adjust custom settings and start a session.
struct ScanHubView: View {
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var device: DeviceCapabilities

    @State private var mode: ScanMode = .object
    @State private var method: CaptureMethod = .lidarMesh
    @State private var customRegion = false
    @State private var customRemoveGround = false
    @State private var customSmoothing = 1
    @State private var isChecking = false
    @State private var blocked: PreflightResult? = nil
    @State private var warningMessage: String? = nil
    @State private var pendingLaunch: ScanLaunch? = nil
    @State private var pickedMedia: [PhotosPickerItem] = []
    @State private var importProgress: Double? = nil
    @State private var importError: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Skanowanie")
                            .font(.display(32))
                        Text("Wybierz tryb i metodę skanowania")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.top, 12)

                    if !device.hasLiDAR {
                        UnsupportedDeviceView()
                    }

                    modeGrid
                    if mode.supportedMethods.count > 1 { methodPicker }
                    if mode == .custom && method == .lidarMesh { customSettings }
                    instructions
                    qualitySummary

                    Button {
                        Task { await start() }
                    } label: {
                        HStack(spacing: 10) {
                            if isChecking {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "record.circle")
                            }
                            Text("Rozpocznij \(mode.title)")
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!device.hasLiDAR || isChecking)
                    .opacity(device.hasLiDAR ? 1 : 0.5)

                    if mode == .object, device.supportsObjectCapture { importSection }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .screenBackground()
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear(perform: applyPreselection)
        .onChange(of: pickedMedia) { _, items in
            guard !items.isEmpty else { return }
            Task { await importMedia(items) }
        }
        .alert("Import nie powiódł się", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .onChange(of: router.preselectedMode) { _, _ in applyPreselection() }
        .onChange(of: mode) { _, newMode in
            if !newMode.supportedMethods.contains(method) { method = newMode.defaultMethod }
            customSmoothing = settings.smoothingLevel
        }
        .alert(blockedTitle, isPresented: Binding(get: { blocked != nil }, set: { if !$0 { blocked = nil } })) {
            if case .blocked(_, _, true) = blocked {
                Button("Ustawienia") { CameraPermission.openSystemSettings() }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(blockedMessage)
        }
        .alert("Uwaga", isPresented: Binding(get: { warningMessage != nil }, set: { if !$0 { warningMessage = nil } })) {
            Button("Anuluj", role: .cancel) { pendingLaunch = nil }
            Button("Kontynuuj") {
                if let launch = pendingLaunch { router.startScan(launch) }
                pendingLaunch = nil
            }
        } message: {
            Text(warningMessage ?? "")
        }
    }

    // MARK: Sections

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let importProgress {
                ProgressView(value: importProgress) {
                    Text("Wczytywanie zdjęć i filmów…").font(.system(size: 13))
                }
                .tint(Theme.accent)
            } else {
                PhotosPicker(selection: $pickedMedia, maxSelectionCount: 200, matching: .any(of: [.images, .videos])) {
                    Label("Model ze zdjęć lub filmu z galerii", systemImage: "photo.on.rectangle.angled")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surfaceElevated))
                }
                Text("Wybierz 40–100 zdjęć części z każdej strony albo film, na którym powoli ją obchodzisz.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func importMedia(_ items: [PhotosPickerItem]) async {
        importProgress = 0
        defer {
            importProgress = nil
            pickedMedia = []
        }
        do {
            let folder = try await MediaImporter.importItems(items) { importProgress = $0 }
            router.startScan(ScanLaunch(mode: .object, method: .objectCapture, options: MeshScanOptions.make(mode: .object, settings: settings, device: device), importDirectory: folder))
        } catch {
            importError = error.localizedDescription
        }
    }

    private var modeGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Tryb")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(ScanMode.allCases) { item in
                    let selected = item == mode
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { mode = item }
                        Haptics.tap()
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                IconBadge(systemName: item.systemImage, tint: item.tint, size: 36)
                                Spacer()
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Theme.accent : Theme.textTertiary)
                            }
                            Text(item.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text(item.subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(selected ? Theme.accentSoft : Theme.surface))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                                .strokeBorder(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var methodPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Metoda")
            VStack(spacing: 10) {
                ForEach(mode.supportedMethods) { item in
                    let available = isAvailable(item)
                    Button {
                        guard available else { return }
                        withAnimation(.easeOut(duration: 0.2)) { method = item }
                        Haptics.tap()
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            IconBadge(systemName: item.systemImage, tint: available ? Theme.accent : Theme.textTertiary, size: 36)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    if !available { Pill(text: "Niedostępne", tint: Theme.warning) }
                                }
                                Text(item.details)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.textSecondary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: method == item ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(method == item ? Theme.accent : Theme.textTertiary)
                        }
                        .card(padding: 14)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                                .strokeBorder(method == item ? Theme.accent.opacity(0.7) : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .opacity(available ? 1 : 0.55)
                }
            }
        }
    }

    private var customSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Ustawienia Custom Scan")
            VStack(spacing: 14) {
                Toggle(isOn: $customRegion) {
                    Label("Ramka obiektu (przycinanie)", systemImage: "cube.transparent")
                }
                Toggle(isOn: $customRemoveGround) {
                    Label("Usuń podłoże", systemImage: "square.3.layers.3d.down.right")
                }
                .disabled(!customRegion)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Wygładzanie", systemImage: "wand.and.stars")
                        Spacer()
                        Text(["Wyłączone", "Lekkie", "Średnie", "Mocne"][customSmoothing])
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Picker("Wygładzanie", selection: $customSmoothing) {
                        Text("0").tag(0)
                        Text("1").tag(1)
                        Text("2").tag(2)
                        Text("3").tag(3)
                    }
                    .pickerStyle(.segmented)
                }
                Toggle(isOn: $settings.textureEnabled) {
                    Label("Tekstura z kamery", systemImage: "photo")
                }
            }
            .font(.system(size: 15))
            .tint(Theme.accent)
            .card()
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Jak skanować")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(mode.instructions(for: method).enumerated()), id: \.offset) { index, text in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Theme.accentSoft))
                        Text(text)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }

    private var qualitySummary: some View {
        HStack(spacing: 10) {
            Image(systemName: "dial.medium")
                .foregroundStyle(Theme.accent)
            Text("Jakość: \(settings.quality.title) · Tekstura: \(settings.textureEnabled ? "tak" : "nie") · \(device.tier.title)")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
        }
    }

    // MARK: Logic

    private var blockedTitle: String {
        if case .blocked(let title, _, _) = blocked { return title }
        return ""
    }

    private var blockedMessage: String {
        if case .blocked(_, let message, _) = blocked { return message }
        return ""
    }

    private func isAvailable(_ method: CaptureMethod) -> Bool {
        switch method {
        case .lidarMesh: return device.hasLiDAR
        case .roomPlan: return device.supportsRoomPlan
        case .objectCapture: return device.supportsObjectCapture
        }
    }

    private func applyPreselection() {
        guard let preselected = router.preselectedMode else { return }
        mode = preselected
        if !preselected.supportedMethods.contains(method) || !isAvailable(method) {
            method = preselected.supportedMethods.first(where: isAvailable) ?? preselected.defaultMethod
        }
        router.preselectedMode = nil
    }

    private func start() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let result = await ScanPreflight.check(mode: mode, method: method, device: device)
        var options = MeshScanOptions.make(mode: mode, settings: settings, device: device)
        if mode == .custom {
            options.useTargetRegion = customRegion
            options.removeGround = customRegion && customRemoveGround
            options.smoothingIterations = [0, 2, 4, 7][customSmoothing]
            options.textureEnabled = settings.textureEnabled
        }
        let launch = ScanLaunch(mode: mode, method: method, options: options)
        switch result {
        case .ready:
            Haptics.impact()
            router.startScan(launch)
        case .warning(let message):
            pendingLaunch = launch
            warningMessage = message
        case .blocked:
            blocked = result
            Haptics.error()
        }
    }
}
