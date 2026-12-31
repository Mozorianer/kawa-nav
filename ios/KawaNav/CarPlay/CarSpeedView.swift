import KawaNavCore
import UIKit

/// The speed, the limit as on the sign, and above them the one coming up with the way to it: the iPhone's badge, upright
/// for the edge of a CarPlay screen. Red when it is too fast.
final class CarSpeedView: UIView {
    private let stack = UIStackView()
    private let coming = UIImageView(), way = UILabel(), limit = UIImageView(), speed = UILabel(), unit = UILabel()
    private var width: NSLayoutConstraint!
    private var edges: [NSLayoutConstraint] = []
    private var now: (kmh: Int, limit: Int?, next: LimitAhead?) = (0, nil, nil)

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        stack.axis = .vertical
        stack.alignment = .center
        for v in [coming, way, limit, speed, unit] { stack.addArrangedSubview(v) }
        for l in [way, speed, unit] {
            l.textAlignment = .center
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.6
        }
        unit.text = "km/h"
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        width = widthAnchor.constraint(equalToConstant: CarSize.badgeWidth)
        edges = [stack.topAnchor.constraint(equalTo: topAnchor), bottomAnchor.constraint(equalTo: stack.bottomAnchor)]
        NSLayoutConstraint.activate([width, stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                                     stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)] + edges)
        isAccessibilityElement = true
        resize()
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    var scale: CGFloat = 1 { didSet { if scale != oldValue { resize() } } }

    private func resize() {
        width.constant = CarSize.badgeWidth * scale
        edges.forEach { $0.constant = 6 * scale }
        layer.cornerRadius = 14 * scale
        speed.font = .systemFont(ofSize: 30 * scale, weight: .bold, width: .condensed)
        way.font = .systemFont(ofSize: 13 * scale, weight: .bold, width: .condensed)
        unit.font = .systemFont(ofSize: 10 * scale, weight: .semibold)
        stack.setCustomSpacing(6 * scale, after: way)
        stack.setCustomSpacing(2 * scale, after: limit)
        stack.setCustomSpacing(-4 * scale, after: speed)
        show(kmh: now.kmh, limit: now.limit, next: now.next)
    }

    func show(kmh: Int, limit max: Int?, next: LimitAhead?) {
        now = (kmh, max, next)
        let tooFast = max.map { kmh > $0 + LimitAhead.tolerance } ?? false
        let ink = UIColor { tooFast || $0.userInterfaceStyle != .light ? .white : UIColor(rgb: 0x171717) }
        backgroundColor = UIColor {
            (tooFast ? UIColor(rgb: 0xC62828) : $0.userInterfaceStyle != .light ? UIColor(rgb: 0x1A1C1E) : .white).withAlphaComponent(0.94)
        }
        speed.text = "\(kmh)"
        for l in [speed, unit, way] { l.textColor = ink }
        limit.image = max.map { MapArt.limit($0, size: 42 * scale) }
        limit.isHidden = max == nil
        coming.image = next.map { MapArt.limit($0.kmh, size: 28 * scale) }
        coming.isHidden = next == nil
        way.text = next.map { ($0.isLower ? "↓ " : "↑ ") + Format.distance($0.distance) }
        way.isHidden = next == nil
        var said = ["\(kmh) km/h"]
        if let max { said.append(String(localized: "Speed limit \(max)")) }
        if let next { said.append(String(localized: "Speed limit \(next.kmh) in \(Format.distance(next.distance))")) }
        accessibilityLabel = said.joined(separator: ", ")
    }
}
