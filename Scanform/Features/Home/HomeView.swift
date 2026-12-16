import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var device: DeviceCapabilities

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let base: String
        switch hour {
        case 5..<12: base = "Dzień dobry"
        case 12..<18: base = "Cześć"
        default: base = "Dobry wieczór"
        }
        let name = settings.userName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? base : "\(base), \(name)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    LiDARStatusCard()
                    if device.hasLiDAR {
                        startCard
                    } else {
                        UnsupportedDeviceView()
                    }
                    modes
                    recent
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .screenBackground()
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SCANFORM")
                .font(.system(size: 12, weight: .bold))
                .tracking(2.5)
                .foregroundStyle(Theme.accent)
            Text(greeting)
                .font(.display(32))
                .foregroundStyle(Theme.textPrimary)
            Text("Profesjonalny skaner 3D z sensorem LiDAR")
                .font(.system(size: 15))
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.top, 12)
    }

    private var startCard: some View {
        Button {
            Haptics.impact()
            router.showScanTab(mode: .object)
        } label: {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Theme.accentGradient)
                ScanGridDecoration()
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 30, weight: .semibold))
                    Text("Rozpocznij skanowanie")
                        .font(.system(size: 24, weight: .bold))
                    Text("Obiekty, pomieszczenia i całe przestrzenie")
                        .font(.system(size: 14, weight: .medium))
                        .opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(22)
            }
            .frame(height: 190)
            .shadow(color: Theme.accentGlow, radius: 24, y: 10)
        }
        .buttonStyle(.plain)
    }

    private var modes: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Tryby skanowania")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(ScanMode.allCases) { mode in
                    Button {
                        Haptics.tap()
                        router.showScanTab(mode: mode)
                    } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            IconBadge(systemName: mode.systemImage, tint: mode.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mode.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                Text(mode.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
                        .card(padding: 14)
                    }
                    .buttonStyle(.plain)
                    .disabled(!device.hasLiDAR)
                    .opacity(device.hasLiDAR ? 1 : 0.5)
                }
            }
        }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Ostatnie projekty", actionTitle: store.projects.isEmpty ? nil : "Wszystkie") {
                router.selectedTab = .projects
            }
            if store.projects.isEmpty {
                EmptyStateView(systemImage: "cube.transparent", title: "Brak skanów", message: "Twoje modele 3D pojawią się tutaj po pierwszym skanowaniu.")
                    .card()
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(store.projects.prefix(8)) { project in
                            Button {
                                router.openEditor(for: project.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ProjectThumbnail(project: project)
                                        .frame(width: 170, height: 128)
                                    Text(project.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                        .lineLimit(1)
                                    Text(Fmt.shortDate(project.createdAt))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                .frame(width: 170)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// Subtle perspective grid on the start card.
struct ScanGridDecoration: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            let step: CGFloat = 22
            var x: CGFloat = 0
            while x <= size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += step
            }
            var y: CGFloat = 0
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += step
            }
            context.stroke(path, with: .color(.white.opacity(0.08)), lineWidth: 1)
            let scanY = size.height * 0.62
            var scan = Path()
            scan.move(to: CGPoint(x: 0, y: scanY))
            scan.addLine(to: CGPoint(x: size.width, y: scanY))
            context.stroke(scan, with: .color(.white.opacity(0.35)), lineWidth: 2)
        }
    }
}
