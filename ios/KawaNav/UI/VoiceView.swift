import AVFoundation
import SwiftUI

/// Which voice says the directions; a tap lets it speak.
struct VoiceView: View {
    @EnvironmentObject private var nav: NavEngine
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var chosen = Voices.chosen

    var body: some View {
        List {
            Section {
                row(nil, name: String(localized: "Automatic"), detail: String(localized: "The best voice on this iPhone"))
                ForEach(voices, id: \.identifier) { v in row(v.identifier, name: v.name, detail: detail(v)) }
            } footer: {
                Text("Tap a voice to hear it. For a much more natural one: in the iPhone's Settings, open Accessibility, then Spoken Content (Read & Speak on newer versions), Voices, your language, and load one marked Enhanced or Premium. KawaNav then takes it by itself.")
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: look)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in look() }
    }

    private func look() {
        Voices.lookAgain()
        voices = Voices.all
    }

    private func detail(_ v: AVSpeechSynthesisVoice) -> String {
        let country = Locale(identifier: v.language).region.flatMap { Locale.current.localizedString(forRegionCode: $0.identifier) } ?? v.language
        switch v.quality {
        case .premium: return country + " · " + String(localized: "Premium")
        case .enhanced: return country + " · " + String(localized: "Enhanced")
        default: return country
        }
    }

    private func row(_ id: String?, name: String, detail: String) -> some View {
        Button {
            Voices.chosen = id
            chosen = id
            nav.trySpeaking()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).foregroundStyle(Theme.ink)
                    Text(verbatim: detail).font(.footnote).foregroundStyle(Theme.inkSecondary)
                }
                Spacer()
                if chosen == id { Image(systemName: "checkmark").foregroundStyle(Theme.accentText) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(chosen == id ? .isSelected : [])
    }
}
