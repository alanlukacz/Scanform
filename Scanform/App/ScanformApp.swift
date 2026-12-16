import SwiftUI

@main
struct ScanformApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var store = ProjectStore()
    @StateObject private var device = DeviceCapabilities()
    @StateObject private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(device)
                .environmentObject(router)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onAppear {
                    Haptics.enabled = settings.hapticsEnabled
                    FileStorage.clearStaleTemporaryFiles()
                }
                .onChange(of: settings.hapticsEnabled) { _, newValue in
                    Haptics.enabled = newValue
                }
        }
    }
}
