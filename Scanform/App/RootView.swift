import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var device: DeviceCapabilities

    init() {
        if #unavailable(iOS 26.0) {
            let appearance = UITabBarAppearance()
            appearance.configureWithDefaultBackground()
            appearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterialDark)
            appearance.backgroundColor = UIColor(red: 0.02, green: 0.024, blue: 0.031, alpha: 0.72)
            appearance.shadowColor = UIColor.white.withAlphaComponent(0.06)
            UITabBar.appearance().standardAppearance = appearance
            UITabBar.appearance().scrollEdgeAppearance = appearance
        }
    }

    var body: some View {
        TabView(selection: $router.selectedTab) {
            HomeView()
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(AppRouter.Tab.home)

            ScanHubView()
                .tabItem { Label("Scan", systemImage: "viewfinder") }
                .tag(AppRouter.Tab.scan)

            ProjectsView()
                .tabItem { Label("Projects", systemImage: "square.stack.3d.up.fill") }
                .tag(AppRouter.Tab.projects)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(AppRouter.Tab.settings)
        }
        .fullScreenCover(item: $router.activeScan) { launch in
            ScanSessionContainer(launch: launch)
                .environmentObject(router)
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(device)
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(item: $router.openProject) { route in
            EditorView(projectID: route.id)
                .environmentObject(router)
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(device)
                .preferredColorScheme(.dark)
        }
    }
}
