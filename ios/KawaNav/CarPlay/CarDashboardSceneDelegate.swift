import CarPlay
import Combine
import UIKit

/// KawaNav's map in the CarPlay dashboard, the view with the map beside music and calendar. CarPlay chooses whose map
/// it shows there, and adds the next maneuver of the running navigation itself (`CarPlaySceneDelegate`'s session).
final class CarDashboardSceneDelegate: UIResponder, CPTemplateApplicationDashboardSceneDelegate {
    private var dashboard: CPDashboardController?
    private var map: CarMapViewController?
    private var subscriptions = Set<AnyCancellable>()
    private var isOpen = false

    private var nav: NavEngine { AppModel.shared.nav }
    private var pass: CarPlayPass { AppModel.shared.carPlay }

    func templateApplicationDashboardScene(_ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
                                           didConnect dashboardController: CPDashboardController, to window: UIWindow) {
        dashboard = dashboardController
        let controller = CarMapViewController(nav: nav)
        window.rootViewController = controller
        map = controller
        pass.objectWillChange.map { _ in () }.prepend(()).receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self, !self.isOpen, self.dashboard != nil, !self.pass.locked else { return }
            self.open()
        }.store(in: &subscriptions)
    }

    func templateApplicationDashboardScene(_ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
                                           didDisconnect dashboardController: CPDashboardController, from window: UIWindow) {
        subscriptions.removeAll()
        if isOpen { nav.unwatchPosition() }
        isOpen = false
        dashboard = nil
        map = nil
    }

    private func open() {
        isOpen = true
        nav.watchPosition()
        map?.open()
        nav.$phase.map { _ in () }.merge(with: nav.$home.map { _ in () }, nav.maps.$graph.map { _ in () })
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.updateButtons() }.store(in: &subscriptions)
    }

    /// Two at most; CarPlay shows them while no route is being followed.
    private func updateButtons() {
        func button(_ title: String, _ symbol: String, _ action: @escaping (NavEngine) -> Void) -> CPDashboardButton {
            CPDashboardButton(titleVariants: [title], subtitleVariants: [], image: UIImage(systemName: symbol) ?? UIImage()) { [weak self] _ in
                if let nav = self?.nav { action(nav) }
            }
        }
        var buttons: [CPDashboardButton] = []
        if let home = nav.home { buttons.append(button(String(localized: "Ride home"), "house.fill") { nav in
                nav.stop() // an arrival or a preview still on
                nav.calculate(to: home, riding: true)
            }) }
        if nav.phase == .free {
            buttons.append(button(String(localized: "Stop"), "stop.fill") { $0.stop() })
        } else if nav.maps.graph != nil {
            buttons.append(button(String(localized: "Just ride"), "speedometer") { $0.rideFree() })
        }
        dashboard?.shortcutButtons = buttons
    }
}
