import SwiftUI

/// PROJECTS tab: library of all saved scans.
struct ProjectsView: View {
    enum SortOrder: String, CaseIterable, Identifiable {
        case newest, oldest, name, size
        var id: String { rawValue }
        var title: String {
            switch self {
            case .newest: return "Najnowsze"
            case .oldest: return "Najstarsze"
            case .name: return "Nazwa"
            case .size: return "Rozmiar"
            }
        }
    }

    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var settings: AppSettings

    @State private var searchText = ""
    @State private var sortOrder: SortOrder = .newest
    @State private var modeFilter: ScanMode? = nil
    @State private var renaming: ScanProject? = nil
    @State private var renameText = ""
    @State private var deleting: ScanProject? = nil
    @State private var exporting: ScanProject? = nil

    private var filtered: [ScanProject] {
        var list = store.projects
        if let modeFilter { list = list.filter { $0.mode == modeFilter } }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(query) } }
        switch sortOrder {
        case .newest: list.sort { $0.createdAt > $1.createdAt }
        case .oldest: list.sort { $0.createdAt < $1.createdAt }
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: list.sort { $0.fileSizeBytes > $1.fileSizeBytes }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    filters
                    if !store.isLoaded {
                        ProgressView().frame(maxWidth: .infinity).padding(40)
                    } else if filtered.isEmpty {
                        EmptyStateView(
                            systemImage: "square.stack.3d.up",
                            title: store.projects.isEmpty ? "Biblioteka jest pusta" : "Brak wyników",
                            message: store.projects.isEmpty ? "Zeskanuj pierwszy obiekt lub pomieszczenie – projekt zapisze się tutaj automatycznie." : "Zmień wyszukiwanie lub filtr."
                        )
                        .card()
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(filtered) { project in
                                ProjectCard(project: project, unit: settings.unit)
                                    .onTapGesture { router.openEditor(for: project.id) }
                                    .contextMenu { menu(for: project) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .screenBackground()
            .navigationTitle("Projekty")
            .searchable(text: $searchText, prompt: "Szukaj projektów")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sortowanie", selection: $sortOrder) {
                            ForEach(SortOrder.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.circle")
                    }
                }
            }
            .refreshable { await store.reload() }
        }
        .alert("Zmień nazwę", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nazwa projektu", text: $renameText)
            Button("Anuluj", role: .cancel) { renaming = nil }
            Button("Zapisz") {
                if let project = renaming { store.rename(project.id, to: renameText) }
                renaming = nil
            }
        }
        .confirmationDialog(
            "Usunąć projekt „\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Usuń", role: .destructive) {
                if let project = deleting { store.delete(project.id) }
                deleting = nil
                Haptics.warning()
            }
            Button("Anuluj", role: .cancel) { deleting = nil }
        } message: {
            Text("Tej operacji nie można cofnąć.")
        }
        .sheet(item: $exporting) { project in
            ExportSheet(project: project, mesh: nil)
                .environmentObject(store)
                .environmentObject(settings)
        }
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                FilterChip(title: "Wszystkie", isSelected: modeFilter == nil) { modeFilter = nil }
                ForEach(ScanMode.allCases) { mode in
                    FilterChip(title: mode.title, systemImage: mode.systemImage, isSelected: modeFilter == mode) {
                        modeFilter = modeFilter == mode ? nil : mode
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func menu(for project: ScanProject) -> some View {
        Button { router.openEditor(for: project.id) } label: { Label("Otwórz", systemImage: "cube.transparent") }
        Button {
            renameText = project.name
            renaming = project
        } label: { Label("Zmień nazwę", systemImage: "pencil") }
        Button { exporting = project } label: { Label("Eksportuj", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { deleting = project } label: { Label("Usuń", systemImage: "trash") }
    }
}

struct FilterChip: View {
    let title: String
    var systemImage: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: {
            Haptics.tap()
            withAnimation(.easeOut(duration: 0.2)) { action() }
        }) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 12, weight: .semibold)) }
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(isSelected ? Color.white : Theme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(isSelected ? Theme.accent : Theme.surfaceElevated))
        }
        .buttonStyle(.plain)
    }
}

struct ProjectCard: View {
    let project: ScanProject
    let unit: LengthUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProjectThumbnail(project: project, cornerRadius: 12)
                .frame(height: 120)
                .overlay(alignment: .topLeading) {
                    Pill(text: project.mode.title.replacingOccurrences(of: " Scan", with: ""), systemImage: project.mode.systemImage, tint: .white)
                        .background(Capsule().fill(Color.black.opacity(0.35)))
                        .padding(8)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(Fmt.shortDate(project.createdAt))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                HStack(spacing: 6) {
                    Text(project.method.title)
                    Text("·")
                    Text(Fmt.bytes(project.fileSizeBytes))
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }
}
