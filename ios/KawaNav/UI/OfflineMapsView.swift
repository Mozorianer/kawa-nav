import KawaNavCore
import SwiftUI

/// The offline maps: what is on the phone, and loading another region.
struct OfflineMapsView: View {
    @EnvironmentObject private var maps: OfflineMaps
    @EnvironmentObject private var nav: NavEngine
    @State private var query = ""
    @State private var deleting: OfflineMaps.Map?

    private var here: MapRegion? { nav.location.flatMap { MapRegion.around(NavEngine.core($0.coordinate), maps.regions) } }

    private var found: [MapRegion] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? maps.regions : maps.regions.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.parent.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if let job = maps.job { Section { running(job) } }
            if let error = maps.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
            }
            if maps.maps.isEmpty && maps.job == nil {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        gain("point.topleft.down.to.point.bottomright.curvepath", "Winding routes and round trips, worked out on the phone")
                        gain("exclamationmark.triangle.fill", "Warnings before gravel, level crossings, bumps and more")
                        gain("speedometer", "Speed limits and petrol stations on the way")
                        gain("antenna.radiowaves.left.and.right.slash", "Directions without a network")
                    }
                    .padding(.vertical, 6)
                }
            }
            if !maps.maps.isEmpty {
                Section {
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
                } header: { Text("On this phone") } footer: {
                    Text("Roads change: load a region again now and then.")
                }
            }
            if maps.regions.isEmpty {
                Section {
                    Button { maps.loadList() } label: {
                        HStack {
                            Text("Choose a region")
                            if maps.loadingList {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(maps.loadingList)
                } footer: {
                    Text("The list and the maps come from download.geofabrik.de, which sees your IP address and the region you load. A region is often several hundred megabytes: Wi-Fi is best. Map data © OpenStreetMap contributors.")
                }
            } else {
                if let here, query.isEmpty { Section("Where you are") { row(here) } }
                Section("All regions") {
                    TextField("Search a region", text: $query).autocorrectionDisabled()
                    ForEach(found) { row($0) }
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Offline maps")
        .navigationBarTitleDisplayMode(.inline)
        .tint(Theme.accentText)
        .onAppear { nav.watchPosition() }
        .onDisappear { nav.unwatchPosition() }
        .confirmationDialog("Delete this map?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { map in
            Button("Delete map", role: .destructive) { maps.delete(map) }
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
            Text(job.region.name).font(.headline).foregroundStyle(Theme.ink)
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
        }
        .padding(.vertical, 4)
    }

    private func row(_ region: MapRegion) -> some View {
        Button {
            query = ""
            maps.load(region)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(region.name).foregroundStyle(Theme.ink)
                    if !region.parent.isEmpty { Text(region.parent).font(.footnote).foregroundStyle(Theme.inkSecondary) }
                }
                Spacer()
                Image(systemName: maps.maps.contains { $0.id == region.id } ? "arrow.clockwise" : "arrow.down.circle").foregroundStyle(Theme.accentText)
            }
        }
        .disabled(maps.job != nil)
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
