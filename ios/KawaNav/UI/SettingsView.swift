import KawaNavCore
import SwiftUI

struct SettingsView: View {
    @AppStorage(SurfaceCheck.key) private var gravel = false
    @EnvironmentObject private var bike: BikeSession
    @EnvironmentObject private var nav: NavEngine
    @EnvironmentObject private var rides: RideRecorder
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
                    Toggle("Record rides by itself", isOn: $rides.auto)
                    Picker("A stop ends the ride", selection: $rides.stopMinutes) {
                        ForEach(AutoRide.stopChoices, id: \.self) { minutes in
                            if minutes == 0 { Text("At once") } else { Text("After \(minutes) minutes") }
                        }
                    }
                } header: {
                    Text("Rides")
                } footer: {
                    Text("Starts when the bike has been moving for ten seconds. A stop shorter than this, for fuel or a coffee, stays in the same ride. Do not swipe KawaNav out of the app switcher: iOS then no longer wakes it for the bike until you open it again.")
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
                    Toggle("Check routes for gravel", isOn: $gravel)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("KawaNav collects nothing and sends nothing off the phone on its own. With the first switch on, your searches, your position, your destinations, round trips and imported routes go to Apple to find places and plan routes. With the gravel check on, planned and imported routes also go to overpass-api.de, a server of the OpenStreetMap community, which sees them and your IP address. The bike's data, your rides, your routes, the recent places and the log stay on the phone.")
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
