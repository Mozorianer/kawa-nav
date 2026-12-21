import KawaNavCore
import SwiftUI
import UIKit

/// The app's colours and type, the same tokens as the Android app's `Ui.java`: black surfaces with
/// lime values in the dark theme, white surfaces with dark green values in the light one.
enum Theme {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }

    /// Page background.
    static let bg = pair(0xF2F2F2, 0x111111)
    /// Grouped list and card background.
    static let surface = pair(0xFFFFFF, 0x1C1C1C)
    /// Inset wells: the dash panel, stat tiles.
    static let sunken = pair(0xEFEFEF, 0x000000)
    static let outline = pair(0xD9D9D9, 0x545454)
    static let ink = pair(0x171717, 0xFFFFFF)
    static let inkSecondary = pair(0x646464, 0xC2C2C2)
    /// Lime, for what is filled: the main buttons, the turn arrows, gauges.
    static let accent = Color(uiColor: UIColor(rgb: 0x80EE2D))
    /// The values as text: the lime in the dark theme, a dark green on white (lime on white is 1.4:1).
    static let accentText = pair(0x2F7A12, 0x80EE2D)
    static let onAccent = Color(uiColor: UIColor(rgb: 0x111111))
    static let gaugeEmpty = pair(0xD9D9D9, 0x4E4E4E)
    static let warn = pair(0x9A5A00, 0xFFB74D)
    static let warnFill = Color(uiColor: UIColor(rgb: 0xFB8C00))
    static let danger = pair(0xC62828, 0xFF6B6B)

    /// Big numbers: condensed and bold, like the figures on an instrument.
    static func numbers(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold).width(.condensed).monospacedDigit()
    }

    static let radius: CGFloat = 14
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

/// A grouped card.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}

/// A number with its unit and what it is: "168 km / Range".
struct Stat: View {
    let value: String
    let unit: String
    let label: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(Theme.numbers(30)).foregroundStyle(Theme.accentText)
                Text(unit).font(.subheadline).foregroundStyle(Theme.inkSecondary)
            }
            Text(label).font(.footnote).foregroundStyle(Theme.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The main action of a screen: lime, full width, big enough for a gloved thumb.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.75 : 1),
                        in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}

/// A maneuver as an arrow, drawn from its dash turn id in a 100 × 100 box: the same shapes as the
/// Android app's `TurnIcon.java`. An image, so the phone's screens and CarPlay share it.
enum TurnArt {

    static func image(turn: Int, size: CGFloat, color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
            let c = context.cgContext
            c.scaleBy(x: size / 100, y: size / 100)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.setLineWidth(11)
            c.setStrokeColor(color.cgColor)
            c.setFillColor(color.cgColor)
            draw(c, turn, color)
        }
    }

    private static func side(_ t: Int) -> CGFloat {
        t % 2 == 1 ? -1 : 1 // odd ids go left, even ones right
    }

    private static func draw(_ c: CGContext, _ t: Int, _ color: UIColor) {
        switch t {
        case 0, 11, 42: bend(c, 0, 0, false, color)
        case 1, 2: bend(c, 90, side(t), false, color)
        case 3, 4: bend(c, 135, side(t), false, color)
        case 5, 6: bend(c, 45, side(t), false, color)
        case 7, 8: uTurn(c, side(t))
        case 9, 10, 12, 13, 14, 15: bend(c, 40, side(t), true, color)
        case 16, 17: merge(c, side(t), color)
        case 43: flag(c)
        case 18...29: roundabout(c, t - 17, false, color)
        case 30...41: roundabout(c, t - 29, true, color)
        default: break
        }
    }

    private static func line(_ c: CGContext, _ points: [CGPoint]) {
        c.addLines(between: points)
        c.strokePath()
    }

    private static func faint(_ c: CGContext, _ color: UIColor, _ from: CGPoint, _ to: CGPoint) {
        c.saveGState()
        c.setStrokeColor(color.withAlphaComponent(0.33).cgColor)
        c.setLineWidth(8)
        line(c, [from, to])
        c.restoreGState()
    }

    /// A filled head at the line's end pointing along `a` (radians, 0 = up, clockwise).
    private static func head(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ len: CGFloat = 20, _ half: CGFloat = 15) {
        let sx = sin(a), sy = -cos(a)
        c.move(to: CGPoint(x: x + sx * len, y: y + sy * len))
        c.addLine(to: CGPoint(x: x - sy * half, y: y + sx * half))
        c.addLine(to: CGPoint(x: x + sy * half, y: y - sx * half))
        c.closePath()
        c.fillPath()
    }

    /// Up to the junction, then off at `angle` degrees to the side; a fork shows the way on faintly.
    private static func bend(_ c: CGContext, _ angle: CGFloat, _ side: CGFloat, _ fork: Bool, _ color: UIColor) {
        let a = angle * .pi / 180 * side
        let jy: CGFloat = angle > 100 ? 48 : 56, leg: CGFloat = angle == 0 ? 34 : 28
        let jx = 50 - sin(a) * (angle > 100 ? 14 : 18)
        if fork { faint(c, color, CGPoint(x: jx, y: jy), CGPoint(x: jx, y: 14)) }
        let ex = jx + sin(a) * leg, ey = jy - cos(a) * leg
        line(c, [CGPoint(x: jx, y: 92), CGPoint(x: jx, y: jy), CGPoint(x: ex, y: ey)])
        head(c, ex, ey, a)
    }

    /// Up, round and back down on the side it turns to.
    private static func uTurn(_ c: CGContext, _ side: CGFloat) {
        let up = 50 - side * 14, down = 50 + side * 14
        c.move(to: CGPoint(x: up, y: 92))
        c.addLine(to: CGPoint(x: up, y: 42))
        c.addArc(center: CGPoint(x: 50, y: 42), radius: 14, startAngle: side < 0 ? 0 : .pi,
                 endAngle: side < 0 ? .pi : 0, clockwise: side < 0)
        c.addLine(to: CGPoint(x: down, y: 58))
        c.strokePath()
        head(c, down, 58, .pi)
    }

    /// Joining the road drawn faintly straight up, from the other side.
    private static func merge(_ c: CGContext, _ side: CGFloat, _ color: UIColor) {
        let road = 50 + side * 6, from = 50 - side * 24
        faint(c, color, CGPoint(x: road, y: 92), CGPoint(x: road, y: 14))
        c.move(to: CGPoint(x: from, y: 92))
        c.addCurve(to: CGPoint(x: road, y: 38), control1: CGPoint(x: from, y: 62), control2: CGPoint(x: road, y: 60))
        c.strokePath()
        head(c, road, 38, 0)
    }

    /// The ring with the exit number, entered from below; a head on the ring shows the way it turns.
    private static func roundabout(_ c: CGContext, _ exit: Int, _ counterClockwise: Bool, _ color: UIColor) {
        line(c, [CGPoint(x: 50, y: 92), CGPoint(x: 50, y: 70)])
        c.strokeEllipse(in: CGRect(x: 25, y: 17, width: 50, height: 50))
        head(c, counterClockwise ? 57 : 43, 17, counterClockwise ? -CGFloat.pi / 2 : CGFloat.pi / 2, 14, 10)
        let text = NSAttributedString(string: String(exit), attributes: [
            .font: UIFont.boldSystemFont(ofSize: exit >= 10 ? 24 : 30), .foregroundColor: color,
        ])
        let box = text.size()
        text.draw(at: CGPoint(x: 50 - box.width / 2, y: 42 - box.height / 2))
    }

    private static func flag(_ c: CGContext) {
        line(c, [CGPoint(x: 32, y: 92), CGPoint(x: 32, y: 12)])
        c.move(to: CGPoint(x: 32, y: 12))
        c.addLine(to: CGPoint(x: 80, y: 28))
        c.addLine(to: CGPoint(x: 32, y: 46))
        c.closePath()
        c.fillPath()
    }
}

/// The arrow of a turn id, in the accent colour.
struct TurnIcon: View {
    let turn: Int
    var size: CGFloat = 72
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(uiImage: TurnArt.image(turn: turn, size: size,
                                     color: UIColor(rgb: scheme == .dark ? 0x80EE2D : 0x2F7A12)))
            .accessibilityHidden(true) // the text next to it says it
    }
}

enum Format {
    /// "250 m", "1.2 km", "12 km": metres as the dash shows them.
    static func distance(_ metres: Double) -> String {
        if metres < 1000 { return "\(Int((metres / 10).rounded()) * 10) m" }
        let km = metres / 1000
        return km < 10 ? "\(km.formatted(.number.precision(.fractionLength(1)))) km" : "\(Int(km.rounded())) km"
    }

    static func number(_ n: Int) -> String {
        n.formatted(.number)
    }
}
