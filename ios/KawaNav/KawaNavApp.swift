import Combine
import KawaNavCore
import SwiftUI

/// The app's parts and the clock between them: once a second, what the navigation says goes
/// through `DashArbiter` to the bike, and the ride recorder looks at the bike. One instance for the phone's screens and the CarPlay scene.
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let bike = BikeSession()
    let maps = OfflineMaps()
    let nav: NavEngine
    let rides: RideRecorder
    let carPlay = CarPlayPass()
    private var timer: Timer?

    private init() {
        nav = NavEngine(maps: maps)
        rides = RideRecorder(bike: bike)
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        nav.demo()
    }

    private func tick() {
        bike.tick(DashArbiter.decide(.init(nav: nav.dashNav, bend: nav.dashBend)))
        rides.tick()
    }
}

@main
struct KawaNavApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model.bike)
                .environmentObject(model.nav)
                .environmentObject(model.rides)
                .environmentObject(model.maps)
                .environmentObject(model.carPlay)
                .tint(Theme.accentText)
        }
    }
}

/// iOS also starts the app in the background, without a screen, when the paired bike comes in range:
/// everything has to be up for that too.
final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = AppModel.shared
        return true
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Orientation.mask
    }
}

struct RootView: View {
    /// `-tab 2` opens on that tab (the screenshots in CI use it).
    @State private var tab = UserDefaults.standard.integer(forKey: "tab")
    @EnvironmentObject private var nav: NavEngine
    @Environment(\.scenePhase) private var scene

    var body: some View {
        TabView(selection: $tab) {
            HomeView()
                .tabItem { Label("Home", systemImage: "house") }
                .tag(0)
            BikeView()
                .tabItem { Label("Bike", systemImage: "gauge.with.dots.needle.67percent") }
                .tag(1)
            NavView()
                .tabItem { Label("Navigation", systemImage: "location.north.line") }
                .tag(2)
            RidesView()
                .tabItem { Label("Rides", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                .tag(4)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(3)
        }
        // a GPX file from Kurviger, Files, Mail…: "Open with KawaNav"
        .onOpenURL { url in
            tab = 2
            nav.importGpx(url)
        }
        // a link shared to KawaNav since the app was last in front
        .onChange(of: scene, initial: true) { _, now in
            guard now == .active, let link = SharedLink.take() else { return }
            tab = 2
            nav.sharedLink = link
        }
    }
}
