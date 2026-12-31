import Foundation
import StoreKit

/// Navigation on CarPlay as a purchase, paid once. Who has it sees no ads either: whatever shows one asks `owned` first. Where the App Store does not know the purchase, as in a build
/// of one's own or before it is on sale, CarPlay is open to everyone. Main thread only.
final class CarPlayPass: ObservableObject, @unchecked Sendable {
    static let productId = (Bundle.main.bundleIdentifier ?? "") + ".carplay"

    /// What the App Store sells, nil until it has answered.
    @Published private(set) var product: Product?
    /// Kept, so that the answer is there at once and without a network.
    @Published private(set) var owned = UserDefaults.standard.bool(forKey: "carPlayOwned") {
        didSet { UserDefaults.standard.set(owned, forKey: "carPlayOwned") }
    }
    @Published private(set) var onSale = UserDefaults.standard.bool(forKey: "carPlayOnSale") {
        didSet { UserDefaults.standard.set(onSale, forKey: "carPlayOnSale") }
    }
    @Published private(set) var busy = false
    /// A voluntary payment to the project, as often as one likes. It unlocks nothing.
    @Published private(set) var support: Product?
    @Published private(set) var thanked = false
    @Published var error: String?

    /// `-demoPrice` stands in for the App Store in the screenshots.
    var price: String { product?.displayPrice ?? (BikeSession.demo ? UserDefaults.standard.string(forKey: "demoPrice") : nil) ?? "…" }

    /// Not from the App Store but from TestFlight, Xcode or signed by oneself: the dash test is for these.
    @Published private(set) var testBuild = BikeSession.demo

    static let supportId = (Bundle.main.bundleIdentifier ?? "") + ".support"
    var supportPrice: String? { support?.displayPrice ?? (BikeSession.demo ? UserDefaults.standard.string(forKey: "demoSupportPrice") : nil) }

    var locked: Bool { onSale && !owned }

    init() {
        Task { @MainActor [weak self] in
            if case .verified(let app)? = try? await AppTransaction.shared, app.environment == .production {
                self?.testBuild = false
            } else {
                self?.testBuild = true
            }
        }
        Task { @MainActor [weak self] in
            await self?.refresh()
            // bought on another device, approved by a parent, refunded
            for await change in Transaction.updates {
                if case .verified(let t) = change { await t.finish() }
                await self?.checkOwned()
            }
        }
    }

    /// Asks the App Store again: the price, and what was bought.
    @MainActor func refresh() async {
        await checkOwned()
        guard let found = try? await Product.products(for: [CarPlayPass.productId, CarPlayPass.supportId]) else { return }
        support = found.first { $0.id == CarPlayPass.supportId }
        guard let pass = found.first(where: { $0.id == CarPlayPass.productId }) else { return }
        product = pass
        onSale = true
    }

    @MainActor private func checkOwned() async {
        var found = false
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let t) = entitlement, t.productID == CarPlayPass.productId, t.revocationDate == nil { found = true }
        }
        if owned != found { owned = found }
    }

    @MainActor func buy() async { await buy(product) }

    @MainActor func giveSupport() async { await buy(support) }

    @MainActor private func buy(_ product: Product?) async {
        guard let product, !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            switch try await product.purchase() {
            case .success(.verified(let t)):
                await t.finish()
                if t.productID == CarPlayPass.supportId { thanked = true } else { await checkOwned() }
            case .success(.unverified):
                error = String(localized: "The App Store could not confirm the purchase.")
            case .pending:
                error = String(localized: "The purchase waits for approval.")
            case .userCancelled: break
            @unknown default: break
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// For a new phone; asks for the Apple Account's password.
    @MainActor func restore() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await AppStore.sync()
            await checkOwned()
            if !owned { error = String(localized: "No earlier purchase found.") }
        } catch StoreKitError.userCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
