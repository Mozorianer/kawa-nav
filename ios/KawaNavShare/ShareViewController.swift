import KawaNavCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Share → KawaNav" in Google Maps: puts the link aside for the app, which opens it the next time it comes
/// up. iOS lets no share extension open its app. Nothing is sent from here: the app asks before it opens a
/// short link at Google.
final class ShareViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let link = await self.link()
            let kept = link.map(SharedLink.keep) ?? false
            self.show(kept)
            UINotificationFeedbackGenerator().notificationOccurred(kept ? .success : .error)
        }
    }

    /// The Google Maps link in what is shared: as an address, or in a text with the place's name.
    @MainActor private func link() async -> String? {
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
        var texts = items.compactMap { $0.attributedContentText?.string }
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            for type in [UTType.url, .plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                guard let item = try? await provider.loadItem(forTypeIdentifier: type.identifier) else { continue }
                if let url = item as? URL { texts.append(url.absoluteString) }
                else if let text = item as? String { texts.append(text) }
                else if let data = item as? Data, let text = String(data: data, encoding: .utf8) { texts.append(text) }
            }
        }
        return texts.compactMap(GoogleRoute.link(in:)).first {
            GoogleRoute.isShort($0) || GoogleRoute.stops($0) != nil || GoogleRoute.place(link: $0) != nil
        }
    }

    private func show(_ kept: Bool) {
        let host = UIHostingController(rootView: ShareCard(kept: kept) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct ShareCard: View {
    let kept: Bool
    let done: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: kept ? "checkmark.circle.fill" : "questionmark.circle").font(.system(size: 56))
                .foregroundStyle(kept ? Color.green : .secondary)
            Text(kept ? "Handed to KawaNav" : "No Google Maps link").font(.title2.bold())
            Text(kept ? "Open KawaNav: your route or place is waiting there." : "KawaNav takes places and routes shared from Google Maps.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Spacer()
            Button(action: done) { Text("Done").font(.headline).frame(maxWidth: .infinity, minHeight: 44) }
                .buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}
