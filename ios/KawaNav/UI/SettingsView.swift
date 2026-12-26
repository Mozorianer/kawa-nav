import KawaNavCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var maps: OfflineMaps
    @EnvironmentObject private var bike: BikeSession
    @EnvironmentObject private var nav: NavEngine
    @EnvironmentObject private var rides: RideRecorder
    @EnvironmentObject private var carPlay: CarPlayPass
    @State private var pairing = false
    @State private var showLog = false

    var body: some View {
        NavigationStack {
            Form {
                if carPlay.onSale {
                    Section {
                        if carPlay.owned {
                            Label("Unlocked", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accentText)
                        } else {
                            Button { Task { await carPlay.buy() } } label: {
                                LabeledContent("Unlock CarPlay", value: carPlay.price)
                            }
                            .disabled(carPlay.price == "…" || carPlay.busy)
                            Button("Restore purchase") { Task { await carPlay.restore() } }.disabled(carPlay.busy)
                        }
                        if let error = carPlay.error { Text(error).font(.footnote).foregroundStyle(Theme.danger) }
                    } header: {
                        Text(verbatim: "CarPlay")
                    } footer: {
                        Text("The map with your route and the next turns on the CarPlay screen. Paid once, no subscription. Should KawaNav show ads one day, you will not see any. Everything on the phone and on the bike's dash works without it.")
                    }
                    .task { await carPlay.refresh() }
                }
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
                    NavigationLink { OfflineMapsView() } label: {
                        LabeledContent("Offline maps", value: maps.maps.isEmpty ? String(localized: "None") : maps.maps.map(\.name).joined(separator: ", "))
                            .lineLimit(1)
                    }
                    Toggle("Spoken directions", isOn: $nav.speak)
                    Toggle("Avoid motorways", isOn: $nav.avoidHighways)
                    Toggle("Avoid toll roads", isOn: $nav.avoidTolls)
                    Toggle("Avoid gravel and bad tracks", isOn: $nav.avoidGravel)
                    Toggle("Avoid cobblestones and rough roads", isOn: $nav.avoidRough)
                    Toggle("Avoid speed bumps, fords, level crossings", isOn: $nav.avoidObstacles)
                    if !nav.recents.isEmpty {
                        Button("Clear recent places", role: .destructive) { nav.forgetRecents() }
                    }
                } header: {
                    Text("Navigation")
                } footer: {
                    Text("Surfaces and obstacles are only known where you have an offline map. They are avoided, not ruled out: where the way round is much longer, the route keeps them and KawaNav warns you.")
                }
                Section {
                    Picker("Announce bends", selection: $nav.warnBends) {
                        Text("Never").tag(RoadAlerts.Bends.off)
                        Text("Hairpins").tag(RoadAlerts.Bends.hairpins)
                        Text("Hairpins and sharp bends").tag(RoadAlerts.Bends.sharp)
                        Text("All bends").tag(RoadAlerts.Bends.all)
                    }
                    Toggle("Warn about hazards", isOn: $nav.warnHazards)
                    Toggle("Bends on the dash", isOn: $nav.bendsOnDash)
                } header: {
                    Text("Warnings")
                } footer: {
                    Text("A bend you come at too fast is always announced, unless bends are off. Hazards are gravel, level crossings, bumps, cattle grids, fords, wild animals and falling rocks, as far as OpenStreetMap knows them; they need an offline map. Speed cameras are not shown: German law forbids it while riding.")
                }
                Section {
                    Toggle("Search and routes from Apple Maps", isOn: $nav.consent)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("KawaNav collects nothing and sends nothing off the phone on its own. With this switch on, your searches and the part of the map you look at go to Apple; where you have no offline map, also your position, your destinations, round trips and imported routes, to plan the way. Loading an offline map asks download.geofabrik.de, which sees your IP address and the region. The bike's data, your rides, your routes, the recent places and the log stay on the phone.")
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
