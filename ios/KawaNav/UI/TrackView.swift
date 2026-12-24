import KawaNavCore
import SwiftUI
import UIKit

/// The live values as big as the screen allows, for a phone in a holder on the race track: engine
/// speed with a shift light, gear, speed, lean angle, and the highest values since the last reset.
/// Turns to landscape, and keeps the screen on. The values come over Bluetooth, about ten a second.
struct TrackView: View {
    @EnvironmentObject private var bike: BikeSession
    @Environment(\.dismiss) private var dismiss
    @AppStorage("shiftRpm") private var shiftRpm = 9500
    @State private var settingShift = false

    private static let shiftRange = 4000...16000
    private let ink = Color.white, dim = Color(white: 0.65)

    private var rpm: Int { bike.live.rpm ?? 0 }
    private var shift: Bool { rpm >= shiftRpm }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            VStack(spacing: 12) {
                bar
                rpmBar.frame(height: wide ? 44 : 64)
                if wide {
                    HStack(spacing: 24) {
                        speed(geo.size.height * 0.38)
                        gear(geo.size.height * 0.52)
                        lean(geo.size.height * 0.26)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    Spacer(minLength: 0)
                    gear(geo.size.width * 0.6)
                    speed(geo.size.width * 0.34)
                    lean(geo.size.width * 0.2)
                    Spacer(minLength: 0)
                }
                peaks
            }
            .padding(16)
        }
        .background((shift ? Color(uiColor: UIColor(rgb: 0xB3261E)) : .black).ignoresSafeArea())
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            Orientation.allow(.allButUpsideDown)
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            Orientation.allow(.portrait)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var bar: some View {
        HStack(spacing: 20) {
            Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 48, height: 48) }
                .accessibilityLabel(Text("Done"))
            if bike.state != .ready { Text("Waiting for the bike").font(.subheadline).foregroundStyle(dim) }
            Spacer()
            Button("Reset") { bike.resetPeaks() }.frame(minHeight: 48)
            Button { settingShift = true } label: { Image(systemName: "lightbulb").frame(width: 48, height: 48) }
                .accessibilityLabel(Text("Shift light"))
                .popover(isPresented: $settingShift) {
                    Stepper(value: $shiftRpm, in: TrackView.shiftRange, step: 250) {
                        Text("Shift light at \(shiftRpm) rpm")
                    }
                    .padding(20)
                    .presentationCompactAdaptation(.popover)
                }
        }
        .font(.headline)
        .foregroundStyle(ink)
    }

    /// Fills up to the shift light's engine speed.
    private var rpmBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.15))
                RoundedRectangle(cornerRadius: 10)
                    .fill(shift ? Color.white : Theme.accent)
                    .frame(width: geo.size.width * min(1, CGFloat(rpm) / CGFloat(shiftRpm)))
                Text("\(bike.live.rpm.map(Format.number) ?? "–") rpm")
                    .font(Theme.numbers(24)).foregroundStyle(ink).shadow(color: .black, radius: 3)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func gear(_ size: CGFloat) -> some View {
        Text(bike.live.gear.map { $0 == 0 ? "N" : String($0) } ?? "–")
            .font(Theme.numbers(size)).foregroundStyle(Theme.accent)
            .lineLimit(1).minimumScaleFactor(0.5)
            .accessibilityLabel(Text("Gear"))
            .accessibilityValue(bike.live.gear.map { $0 == 0 ? "N" : String($0) } ?? "–")
    }

    private func speed(_ size: CGFloat) -> some View {
        value(bike.live.speedKmh.map { String(Int($0.rounded())) } ?? "–", "km/h", size)
    }

    private func lean(_ size: CGFloat) -> some View {
        let l = bike.live.leanDeg
        return value(l.map { "\(Int(abs($0).rounded()))°" } ?? "–", (l ?? 0) < -1 ? "◀" : (l ?? 0) > 1 ? "▶" : " ", size)
    }

    private func value(_ text: String, _ unit: String, _ size: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(text).font(Theme.numbers(size)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.5)
            Text(verbatim: unit).font(.title3).foregroundStyle(dim)
        }
        .frame(maxWidth: .infinity)
    }

    private var peaks: some View {
        let p = bike.peaks
        return HStack {
            peak("Speed", p.speedKmh.map { "\(Int($0.rounded()))" })
            peak("Engine speed", p.rpm.map(Format.number))
            peak("Lean left", p.leanLeftDeg.map { "\(Int($0.rounded()))°" })
            peak("Lean right", p.leanRightDeg.map { "\(Int($0.rounded()))°" })
        }
    }

    private func peak(_ label: LocalizedStringKey, _ text: String?) -> some View {
        VStack(spacing: 2) {
            Text(text ?? "–").font(Theme.numbers(24)).foregroundStyle(ink)
            Text(label).font(.caption).foregroundStyle(dim).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The app is portrait; only the track display turns with the phone.
final class Orientation: NSObject, UIApplicationDelegate {
    private static var mask: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Orientation.mask
    }

    static func allow(_ mask: UIInterfaceOrientationMask) {
        self.mask = mask
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }
}
