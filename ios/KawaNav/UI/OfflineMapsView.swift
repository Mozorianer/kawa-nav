import KawaNavCore
import SwiftUI

/// The offline maps: what is on the phone, and loading more by country and state, several at once.
struct OfflineMapsView: View {
    @EnvironmentObject private var maps: OfflineMaps
    @EnvironmentObject private var nav: NavEngine
    @State private var query = ""
    @State private var deleting: OfflineMaps.Map?
    /// What is ticked, in all countries: the smallest parts, which are what is loaded.
    @State private var chosen: Set<String> = []
    /// With `-demoMaps list` or a country's id: for pictures of the lists.
    @State private var demo: MapRegion?

    private var here: MapRegion? { nav.location.flatMap { maps.catalog.around(NavEngine.core($0.coordinate)) } }

    private var found: [MapRegion] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return maps.catalog.all.filter {
            $0.parentId != nil && ($0.title.localizedCaseInsensitiveContains(q) || $0.name.localizedCaseInsensitiveContains(q))
        }
    }

    var body: some View {
        List {
            if let job = maps.job { Section { running(job) } }
            if let error = maps.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            }
            if !maps.missing.isEmpty && maps.job == nil {
                Button { maps.loadMissing() } label: { Label("Load the \(maps.missing.count) missing maps", systemImage: "arrow.clockwise") }
            }
            if maps.maps.isEmpty && maps.job == nil && chosen.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        gain("point.topleft.down.to.point.bottomright.curvepath", "Winding routes and round trips, worked out on the phone")
                        gain("exclamationmark.triangle.fill", "Warnings before gravel, level crossings, bumps and more")
                        gain("speedometer", "Speed limits and petrol stations on the way")
                        gain("magnifyingglass", "Towns, streets, passes, food and workshops found without a network")
                        gain("antenna.radiowaves.left.and.right.slash", "Map and directions without a network")
                    }
                    .padding(.vertical, 6)
                }
            }
            if !maps.outdated.isEmpty && maps.job == nil {
                Section {
                    Button { maps.update() } label: { Label("Load your maps again", systemImage: "arrow.clockwise") }
                } footer: { Text("They are from an earlier version. The new ones also hold KawaNav's own map and the places to search without a network.") }
            }
            if !maps.maps.isEmpty { onPhone }
            if maps.catalog.isEmpty { ProgressView().frame(maxWidth: .infinity) } else { choice }
        }
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Offline maps")
        .navigationBarTitleDisplayMode(.inline)
        .tint(Theme.accentText)
        .safeAreaInset(edge: .bottom) { LoadBar(chosen: $chosen) }
        .navigationDestination(isPresented: Binding(get: { demo != nil }, set: { if !$0 { demo = nil } })) {
            if let demo { CountryView(country: demo, chosen: $chosen) }
        }
        .onAppear {
            nav.watchPosition()
            maps.loadList {
                guard BikeSession.demo, chosen.isEmpty, let id = UserDefaults.standard.string(forKey: "demoMaps"), let country = maps.catalog[id] else { return }
                demo = country
                chosen = ["schwaben", "tuebingen-regbez", "hessen"]
            }
        }
        .onDisappear { nav.unwatchPosition() }
        .confirmationDialog("Delete this map?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { map in
            Button("Delete map", role: .destructive) { maps.delete(map) }
        }
    }

    private var onPhone: some View {
        Section {
            DisclosureGroup {
                ForEach(maps.maps) { map in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(map.name).foregroundStyle(Theme.ink)
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(map.bytes), countStyle: .file)), loaded \(map.date.formatted(date: .abbreviated, time: .omitted))")
                                .font(.footnote).foregroundStyle(Theme.inkSecondary)
                        }
                        Spacer()
                        Button(role: .destructive) { deleting = map } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Delete map"))
                    }
                }
                Button { maps.update() } label: { Label("Load all of them again", systemImage: "arrow.clockwise") }
                    .disabled(maps.job != nil)
            } label: {
                LabeledContent {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(maps.maps.map(\.bytes).reduce(0, +)), countStyle: .file))
                } label: { Text("\(maps.maps.count) maps").foregroundStyle(Theme.ink) }
            }
        } header: { Text("On this phone") } footer: {
            Text("Roads change: load the maps again now and then.")
        }
    }

    @ViewBuilder private var choice: some View {
        Section { TextField("Search a country or region", text: $query).autocorrectionDisabled() } header: { Text("Load maps") } footer: {
            Text("The maps come from download.geofabrik.de, which sees your IP address and the regions you load. They are large: Wi-Fi is best. Map data © OpenStreetMap contributors.")
        }
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            Section { ForEach(found) { RegionRow(region: $0, showsParent: true, chosen: $chosen) } }
        } else {
            if let here {
                Section("Where you are") {
                    RegionRow(region: here, showsParent: true, chosen: $chosen)
                    if let country = maps.catalog.country(of: here.id), country.id != here.id { CountryRow(region: country, chosen: $chosen) }
                }
            }
            if let europe = maps.catalog["europe"] {
                Section(europe.title) { Countries(continent: europe, chosen: $chosen) }
            }
            Section("Other continents") {
                ForEach(maps.catalog.continents.filter { $0.id != "europe" }) { continent in
                    NavigationLink(continent.title) {
                        List { Countries(continent: continent, chosen: $chosen) }
                            .navigationTitle(continent.title)
                            .tint(Theme.accentText)
                            .safeAreaInset(edge: .bottom) { LoadBar(chosen: $chosen) }
                    }
                }
                if let russia = maps.catalog["russia"] { CountryRow(region: russia, chosen: $chosen) }
            }
        }
    }

    private func gain(_ icon: String, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accentText).frame(width: 28)
            Text(text).foregroundStyle(Theme.ink)
        }
    }

    private func running(_ job: OfflineMaps.Job) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(job.region.title).font(.headline).foregroundStyle(Theme.ink)
                Spacer()
                if job.count > 1 { Text("\(job.number) of \(job.count)").font(.subheadline).monospacedDigit().foregroundStyle(Theme.inkSecondary) }
            }
            if let done = job.done { ProgressView(value: min(1, done)).tint(Theme.accentText) } else { ProgressView() }
            HStack {
                Group {
                    if job.step == .converting {
                        Text("Reading the roads… Keep KawaNav open.")
                    } else {
                        Text("Loading, \(ByteCountFormatter.string(fromByteCount: job.bytes, countStyle: .file)) so far")
                    }
                }
                .font(.footnote).foregroundStyle(Theme.inkSecondary)
                Spacer()
                Button("Cancel", role: .cancel) { maps.cancel() }.buttonStyle(.borderless)
            }
            if !maps.queue.isEmpty {
                Text("Then: \(maps.queue.map(\.title).formatted(.list(type: .and)))")
                    .font(.footnote).foregroundStyle(Theme.inkSecondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

/// "approx. 262 MB"
private func about(_ megabytes: Int) -> String {
    String(localized: "approx. \(ByteCountFormatter.string(fromByteCount: Int64(megabytes) * 1_000_000, countStyle: .file))")
}

/// The countries of a continent, by their names in the rider's language.
private struct Countries: View {
    @EnvironmentObject private var maps: OfflineMaps
    let continent: MapRegion
    @Binding var chosen: Set<String>

    var body: some View {
        ForEach(maps.catalog.parts(continent.id).sorted { $0.title.localizedCompare($1.title) == .orderedAscending }) {
            CountryRow(region: $0, chosen: $chosen)
        }
    }
}

/// A country: opens its states, or is ticked itself when it is one map.
private struct CountryRow: View {
    @EnvironmentObject private var maps: OfflineMaps
    let region: MapRegion
    @Binding var chosen: Set<String>

    var body: some View {
        if maps.catalog.parts(region.id).isEmpty {
            RegionRow(region: region, chosen: $chosen)
        } else {
            NavigationLink { CountryView(country: region, chosen: $chosen) } label: {
                let ids = maps.catalog.toLoad(region.id), here = ids.filter { maps.catalog.isLoaded($0, maps.loaded) }.count
                let ticked = ids.filter(chosen.contains).count
                HStack(spacing: 12) {
                    Text(region.flag ?? "🗺️").font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(region.title).foregroundStyle(Theme.ink)
                        Group {
                            if here > 0 {
                                Text("\(here) of \(ids.count) maps on this phone")
                            } else {
                                Text("\(ids.count) maps, \(about(maps.catalog.megabytes(ids)))")
                            }
                        }
                        .font(.footnote).foregroundStyle(Theme.inkSecondary)
                    }
                    Spacer()
                    if ticked > 0 { Text(verbatim: "\(ticked)").font(.subheadline.bold()).monospacedDigit().foregroundStyle(Theme.accentText) }
                }
            }
        }
    }
}

/// The states of a country, those with districts to be opened, and all of it with one tap.
private struct CountryView: View {
    @EnvironmentObject private var maps: OfflineMaps
    let country: MapRegion
    @Binding var chosen: Set<String>

    var body: some View {
        List {
            Section { RegionRow(region: country, name: String(localized: "All of \(country.title)"), chosen: $chosen) }
            Section {
                ForEach(maps.catalog.parts(country.id)) { state in
                    let parts = maps.catalog.parts(state.id)
                    if parts.isEmpty {
                        RegionRow(region: state, chosen: $chosen)
                    } else {
                        DisclosureGroup { ForEach(parts) { RegionRow(region: $0, chosen: $chosen) } } label: { RegionRow(region: state, chosen: $chosen) }
                    }
                }
            } footer: {
                Text("The sizes are what is downloaded. On the phone a map then takes a tenth to a fifth of it.")
            }
        }
        .navigationTitle(country.title)
        .navigationBarTitleDisplayMode(.inline)
        .tint(Theme.accentText)
        .safeAreaInset(edge: .bottom) { LoadBar(chosen: $chosen) }
    }
}

/// A region to tick, with its size. One with parts ticks all of them.
private struct RegionRow: View {
    @EnvironmentObject private var maps: OfflineMaps
    let region: MapRegion
    var name: String?
    var showsParent = false
    @Binding var chosen: Set<String>

    var body: some View {
        let ids = maps.catalog.toLoad(region.id)
        let missing = ids.filter { !maps.catalog.isLoaded($0, maps.loaded) }
        // what is on the phone is left alone, unless there is nothing else: then the tick loads it anew
        let wanted = missing.isEmpty ? ids : missing
        let ticked = wanted.filter(chosen.contains).count
        Button {
            if ticked == wanted.count { chosen.subtract(ids) } else { chosen.formUnion(wanted) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: ticked == 0 ? "circle" : ticked == wanted.count ? "checkmark.circle.fill" : "minus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(ticked == 0 ? Theme.inkSecondary : Theme.accentText)
                if name == nil, let flag = region.flag { Text(flag).font(.title3) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? region.title).foregroundStyle(Theme.ink)
                    Group {
                        if ids.isEmpty {
                            Text("Too large for the phone")
                        } else if showsParent, let up = region.parentId.flatMap({ maps.catalog[$0] }) {
                            Text(verbatim: "\(up.title) · \(about(maps.catalog.megabytes(ids)))")
                        } else {
                            Text(about(maps.catalog.megabytes(ids)))
                        }
                    }
                    .font(.footnote).foregroundStyle(Theme.inkSecondary)
                }
                Spacer()
                if !ids.isEmpty && missing.isEmpty {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accentText).accessibilityLabel(Text("On this phone"))
                } else if missing.count < ids.count {
                    Text("\(ids.count - missing.count) of \(ids.count)").font(.footnote).foregroundStyle(Theme.inkSecondary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ids.isEmpty)
        .accessibilityAddTraits(ticked > 0 ? .isSelected : [])
    }
}

/// Loads all that is ticked.
private struct LoadBar: View {
    @EnvironmentObject private var maps: OfflineMaps
    @Binding var chosen: Set<String>

    var body: some View {
        if !chosen.isEmpty {
            HStack(spacing: 12) {
                Button {
                    // those of a country one after the other, in the order of the list
                    maps.load(maps.catalog.all.map(\.id).filter(chosen.contains))
                    if maps.error == nil { chosen = [] }
                } label: {
                    VStack(spacing: 2) {
                        Text("Load \(chosen.count) maps").font(.headline)
                        Text(about(maps.catalog.megabytes(chosen))).font(.footnote)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Theme.onAccent)
                    .background(Theme.accent, in: Capsule())
                }
                Button { chosen = [] } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(Theme.ink)
                        .frame(width: 52, height: 52)
                        .background(Theme.sunken, in: Circle())
                }
                .accessibilityLabel(Text("Untick all"))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }
}

/// Points to the offline maps where they would help, until there is one.
struct OfflineMapsHint: View {
    @EnvironmentObject private var maps: OfflineMaps

    var body: some View {
        if maps.graph == nil {
            NavigationLink { OfflineMapsView() } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Get better routes with an offline map").foregroundStyle(Theme.ink)
                        Text("Winding roads without gravel, hazards, speed limits").font(.footnote).foregroundStyle(Theme.inkSecondary)
                    }
                } icon: { Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accentText) }
            }
        }
    }
}
