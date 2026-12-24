import KawaNavCore
import SwiftUI

/// Home: the link to the bike, what the dash shows now, and the bike's last values.
struct HomeView: View {
    @EnvironmentObject private var bike: BikeSession
    @EnvironmentObject private var nav: NavEngine
    @State private var pairing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if bike.state == .bluetoothOff || bike.state == .notAllowed { bluetoothBanner }
                    dashCard
                    Card { RecordingCard() }
                    vehicleCard
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("KawaNav")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { LinkBadge(state: bike.state) }
            }
            .sheet(isPresented: $pairing) { PairingSheet() }
        }
    }

    private var bluetoothBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(bluetoothTitle, systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text("KawaNav cannot reach the bike without Bluetooth.")
                .font(.subheadline)
            if bike.state == .notAllowed, let url = URL(string: UIApplication.openSettingsURLString) {
                Link("Open Settings", destination: url).font(.subheadline.bold())
            }
        }
        .foregroundStyle(Color(uiColor: UIColor(rgb: 0x1A1A1A)))
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warnFill, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    private var bluetoothTitle: LocalizedStringKey {
        bike.state == .notAllowed ? "Allow Bluetooth" : "Turn on Bluetooth"
    }

    /// What the dash shows, on a panel that looks like one.
    private var dashCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On the dash now").font(.footnote).foregroundStyle(Theme.inkSecondary)
            if let out = bike.onDash {
                HStack(spacing: 16) {
                    TurnIcon(turn: out.turn)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Format.distance(Double(out.distanceM))).font(Theme.numbers(40)).foregroundStyle(Theme.accentText)
                        if let text = nav.progress?.next?.instruction, !text.isEmpty {
                            Text(text).font(.subheadline).foregroundStyle(Theme.inkSecondary)
                        }
                    }
                }
            } else {
                Text(dashTitle).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(dashHint).font(.subheadline).foregroundStyle(Theme.inkSecondary)
            }
            if bike.noTurnByTurn {
                Label("This dash reports no turn-by-turn support: the arrows will probably not appear.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.warn)
            }
            if bike.bikeName == nil {
                Button("Pair your bike") { pairing = true }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sunken, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.outline))
    }

    private var dashTitle: LocalizedStringKey {
        switch bike.state {
        case .ready: return "Connected, nothing to show"
        case .olderDash: return "Older Kawasaki dash: not supported"
        case .noBike, .scanning: return "No bike paired"
        default: return "Nothing sent to the bike"
        }
    }

    private var dashHint: LocalizedStringKey {
        switch bike.state {
        case .ready: return "Start a route under Navigation and the arrows appear here and on the dash."
        case .olderDash: return "KawaNav needs a dash that shows Rideology's turn-by-turn navigation."
        case .noBike, .scanning: return "Switch the ignition on and pair the bike once."
        default: return "KawaNav connects by itself when the ignition is switched on."
        }
    }

    private var vehicleCard: some View {
        let s = bike.snapshot
        return Card {
            Label("My vehicle", systemImage: "gauge.with.needle").font(.headline).foregroundStyle(Theme.ink)
            Text(bike.bikeName ?? s.model ?? String(localized: "No bike yet"))
                .font(.title3.weight(.semibold)).foregroundStyle(Theme.ink)
            if let at = s.readAt {
                Text("Read \(at, format: .relative(presentation: .named))").font(.footnote).foregroundStyle(Theme.inkSecondary)
            }
            if s.lowFuel == true {
                Label("Fuel is low", systemImage: "fuelpump.exclamationmark").font(.subheadline.bold()).foregroundStyle(Theme.warn)
            }
            HStack(alignment: .top, spacing: 20) {
                Stat(value: s.rangeKm.map(Format.number) ?? "–", unit: "km", label: "Range")
                FuelGauge(bars: s.fuelBars)
                Stat(value: s.odometerKm.map(Format.number) ?? "–", unit: "km", label: "Odometer")
            }
        }
    }
}

/// The link's state as a small pill: a dot and a word.
struct LinkBadge: View {
    let state: BikeLink.State

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(state == .ready ? Theme.accent : Theme.gaugeEmpty).frame(width: 8, height: 8)
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surface, in: Capsule())
    }

    private var label: LocalizedStringKey {
        switch state {
        case .ready: return "Connected"
        case .connecting: return "Connecting"
        case .waiting: return "Waiting"
        case .scanning: return "Searching"
        default: return "Off"
        }
    }
}

/// The fuel gauge as on the dash: six segments.
struct FuelGauge: View {
    let bars: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                ForEach(0..<6, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i < (bars ?? 0) ? Theme.accent : Theme.gaugeEmpty)
                        .frame(width: 14, height: 14)
                }
            }
            .padding(.top, 10)
            Group {
                if let bars {
                    Text("Fuel · \(bars) bars")
                } else {
                    Text("Fuel")
                }
            }
            .font(.footnote).foregroundStyle(Theme.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Lists the Kawasakis nearby; picking one makes it the app's bike. iOS asks to pair on the first
/// connection.
struct PairingSheet: View {
    @EnvironmentObject private var bike: BikeSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(bike.found) { found in
                        Button {
                            bike.choose(found)
                            dismiss()
                        } label: {
                            HStack {
                                Text(found.name).foregroundStyle(Theme.ink)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Theme.inkSecondary)
                            }
                        }
                    }
                    if bike.found.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Looking for your bike…").foregroundStyle(Theme.inkSecondary)
                        }
                    }
                } footer: {
                    Text("Switch the ignition on. If Rideology is installed, close it first: the bike talks to one app at a time.")
                }
            }
            .navigationTitle("Pair your bike")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear { bike.startScan() }
            .onDisappear { bike.stopScan() }
        }
    }
}
