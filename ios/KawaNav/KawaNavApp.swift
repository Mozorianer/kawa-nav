import Combine
import KawaNavCore
import SwiftUI

/// The app's two halves and the clock between them: once a second, what the navigation says goes
/// through `DashArbiter` to the bike. One instance for the phone's screens and the CarPlay scene.
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let bike = BikeSession()
    let nav = NavEngine()
    private var timer: Timer?

    private init() {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        bike.tick(DashArbiter.decide(.init(nav: nav.dashNav)))
    }
}

@main
struct KawaNavApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model.bike)
                .environmentObject(model.nav)
                .tint(Theme.accentText)
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "house") }
            BikeView()
                .tabItem { Label("Bike", systemImage: "gauge.with.dots.needle.67percent") }
            NavView()
                .tabItem { Label("Navigation", systemImage: "location.north.line") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
