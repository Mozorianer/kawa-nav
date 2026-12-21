import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var bike: BikeSession
    @EnvironmentObject private var nav: NavEngine
    @State private var pairing = false
    @State private var showLog = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Bike") {
                    if let name = bike.bikeName {
                        LabeledContent("Paired with", value: name)
                        Button("Forget this bike", role: .destructive) { bike.forget() }
                    } else {
                        Button("Pair your bike") { pairing = true }
                    }
                }
                Section {
                    Toggle("Spoken directions", isOn: $nav.speak)
                    Toggle("Avoid motorways", isOn: $nav.avoidHighways)
                    Toggle("Avoid toll roads", isOn: $nav.avoidTolls)
                    if !nav.recents.isEmpty {
                        Button("Clear recent places", role: .destructive) { nav.forgetRecents() }
                    }
                } header: {
                    Text("Navigation")
                }
                Section {
                    Toggle("Search and routes from Apple Maps", isOn: $nav.consent)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("KawaNav collects nothing and sends nothing off the phone on its own. With this switch on, your searches, your position and your destinations go to Apple to find places and plan routes. The bike's data, the recent places and the log stay on the phone.")
                }
                Section {
                    Button("Show the log") { showLog = true }
                } footer: {
                    Text("Independent project, not affiliated with or endorsed by Kawasaki or Apple. A riding aid, not a safety system: directions can be late, missing or wrong. Ride by what you see on the road.")
                }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $pairing) { PairingSheet() }
            .sheet(isPresented: $showLog) { LogSheet() }
        }
    }
}

/// The link's log: what was sent and what came back. English, like the Android app's.
private struct LogSheet: View {
    @EnvironmentObject private var bike: BikeSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: bike.logLines.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
