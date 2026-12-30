import KawaNavCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var maps: OfflineMaps
    @EnvironmentObject private var bike: BikeSession
    @EnvironmentObject private var nav: NavEngine
    @EnvironmentObject private var rides: RideRecorder
    @EnvironmentObject private var carPlay: CarPlayPass
    @AppStorage(CarSize.key) private var carSize = CarSize.medium.rawValue
    @State private var pairing = false
    @State private var showLog = false
    @State private var homing = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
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
                }
                Section {
                    Picker("Signs on CarPlay", selection: $carSize) {
                        Text("Small").tag(CarSize.small.rawValue)
                        Text("Normal").tag(CarSize.medium.rawValue)
                        Text("Large").tag(CarSize.large.rawValue)
                    }
                } footer: {
                    Text("Your position, the speed, the limits and the route on the CarPlay map. They fit themselves to the screen; this makes them smaller or larger still.")
                }
                Section {
                    Picker("Map", selection: $maps.look) {
                        Text(verbatim: "KawaNav").tag(RideMapView.Look.own)
                        Text("Apple Maps").tag(RideMapView.Look.apple)
                    }
                    if let home = nav.home {
                        LabeledContent("Your home", value: home.name)
                        Button("Forget home", role: .destructive) { nav.home = nil }
                    } else {
                        Button("Set your home") { homing = true }
                    }
                } header: { Text("Map") } footer: {
                    Text("KawaNav's own map: winding roads in green, unpaved ones dashed. It is drawn on the phone wherever you have an offline map; Apple's shows the rest if you allow it below.")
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
                    if nav.speak { NavigationLink("Voice") { VoiceView() } }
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
                    Text("KawaNav collects nothing and sends nothing off the phone on its own. With this switch on, your searches go to Apple, and where you have no offline map also the part of the map you look at, your position, your destinations, round trips and imported routes. With it off, search, map and routes come from your offline maps alone. Loading an offline map asks download.geofabrik.de, which sees your IP address and the region. The bike's data, your rides, your routes, your home, the recent places and the log stay on the phone.")
                }
                if let price = carPlay.supportPrice {
                    Section {
                        if carPlay.thanked {
                            Label("Thank you! That helps KawaNav along.", systemImage: "heart.fill").foregroundStyle(Theme.accentText)
                        } else {
                            Button { Task { await carPlay.giveSupport() } } label: { LabeledContent("Support the development", value: price) }.disabled(carPlay.busy)
                        }
                    } footer: {
                        Text("Voluntary, and it unlocks nothing: the app stays the same for everyone.")
                    }
                }
                Section {
                    Button("Show the log") { showLog = true }.id("end")
                } footer: {
                    Text("Independent project, not affiliated with or endorsed by Kawasaki or Apple. A riding aid, not a safety system: directions can be late, missing or wrong. Ride by what you see on the road.")
                }
            }
            .task {
                // for pictures of the lower half
                guard BikeSession.demo, UserDefaults.standard.bool(forKey: "settingsEnd") else { return }
                try? await Task.sleep(for: .seconds(1))
                scroll.scrollTo("end", anchor: .bottom)
            }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $pairing) { PairingSheet() }
            .sheet(isPresented: $showLog) { LogSheet() }
            .sheet(isPresented: $homing) { HomeSheet(nav: nav) }
            .task { await carPlay.refresh() }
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
