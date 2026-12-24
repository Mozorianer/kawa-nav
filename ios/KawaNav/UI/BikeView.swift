import SwiftUI

/// The bike's own data: what the dash last reported, and the live values while the link is up.
struct BikeView: View {
    @EnvironmentObject private var bike: BikeSession

    /// `-track YES` opens the track display (the screenshots in CI use it).
    @State private var track = UserDefaults.standard.bool(forKey: "track")

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if bike.state == .ready { liveCard }
                    Button("Track display") { track = true }.buttonStyle(PrimaryButtonStyle())
                    Card {
                        Text("From the dash").font(.headline).foregroundStyle(Theme.ink)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                            let s = bike.snapshot
                            Stat(value: s.rangeKm.map(Format.number) ?? "–", unit: "km", label: "Range")
                            Stat(value: s.odometerKm.map(Format.number) ?? "–", unit: "km", label: "Odometer")
                            Stat(value: decimal(s.tripAKm), unit: "km", label: "Trip A")
                            Stat(value: decimal(s.tripBKm), unit: "km", label: "Trip B")
                            Stat(value: decimal(s.batteryV), unit: "V", label: "Battery")
                            Stat(value: decimal(s.avgMileageKmL.map { 100 / $0 }), unit: "L/100 km", label: "Average consumption")
                            Stat(value: hours(s.totalTimeMin), unit: "h", label: "Total time")
                        }
                        FuelGauge(bars: bike.snapshot.fuelBars)
                    }
                    if bike.snapshot.readAt == nil {
                        Text("The values appear once the bike has been connected.")
                            .font(.footnote).foregroundStyle(Theme.inkSecondary)
                    }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("Your bike")
            .fullScreenCover(isPresented: $track) { TrackView() }
        }
    }

    private var liveCard: some View {
        let l = bike.live
        return Card {
            Text("Live").font(.headline).foregroundStyle(Theme.ink)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                Stat(value: l.speedKmh.map { String(Int($0.rounded())) } ?? "–", unit: "km/h", label: "Speed")
                Stat(value: l.rpm.map(Format.number) ?? "–", unit: String(localized: "rpm"), label: "Engine speed")
                Stat(value: l.gear.map { $0 == 0 ? "N" : String($0) } ?? "–", unit: "", label: "Gear")
                Stat(value: l.leanDeg.map { String(Int(abs($0).rounded())) } ?? "–", unit: "°", label: "Lean angle")
                Stat(value: l.throttlePct.map { String(Int($0.rounded())) } ?? "–", unit: "%", label: "Throttle")
                Stat(value: l.waterC.map { String(Int($0)) } ?? "–", unit: "°C", label: "Coolant")
            }
        }
    }

    private func decimal(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "–" }
        return v.formatted(.number.precision(.fractionLength(1)))
    }

    private func hours(_ minutes: Int?) -> String {
        guard let minutes else { return "–" }
        return "\(minutes / 60):" + (minutes % 60 < 10 ? "0" : "") + "\(minutes % 60)"
    }
}
