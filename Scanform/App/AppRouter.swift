import SwiftUI

/// Global navigation state: selected tab, active scan session and the project open in the editor.
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable {
        case home, scan, projects, settings
    }

    @Published var selectedTab: Tab = .home
    @Published var activeScan: ScanLaunch? = nil
    @Published var openProject: ProjectRoute? = nil
    /// Mode preselected when the user jumps from Home to the Scan tab.
    @Published var preselectedMode: ScanMode? = nil

    func showScanTab(mode: ScanMode? = nil) {
        preselectedMode = mode
        selectedTab = .scan
    }

    func startScan(_ launch: ScanLaunch) {
        activeScan = launch
    }

    func openEditor(for projectID: UUID) {
        openProject = ProjectRoute(id: projectID)
    }
}

struct ProjectRoute: Identifiable, Hashable {
    let id: UUID
}
