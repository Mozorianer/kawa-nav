import KawaNavCore
import UIKit

/// The small pictures on the map: signs, dots, names. Main thread only.
enum MapArt {
    private static let kept = NSCache<NSString, UIImage>()

    private static func make(_ key: String, _ size: CGSize, _ draw: (CGRect) -> Void) -> UIImage {
        if let image = kept.object(forKey: key as NSString) { return image }
        let image = UIGraphicsImageRenderer(size: size).image { _ in draw(CGRect(origin: .zero, size: size)) }
        kept.setObject(image, forKey: key as NSString)
        return image
    }

    private static func centre(_ text: NSAttributedString, in r: CGRect) {
        let s = text.size()
        text.draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
    }

    /// The speed limit as on the sign.
    static func limit(_ kmh: Int, size: CGFloat) -> UIImage {
        make("limit \(kmh) \(size)", CGSize(width: size, height: size)) { r in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: r).fill()
            let ring = size * 0.12
            let circle = UIBezierPath(ovalIn: r.insetBy(dx: ring / 2 + 0.5, dy: ring / 2 + 0.5))
            circle.lineWidth = ring
            UIColor(rgb: 0xC8102E).setStroke()
            circle.stroke()
            let font = UIFont.systemFont(ofSize: size * (kmh > 99 ? 0.36 : 0.46), weight: .bold, width: .condensed)
            centre(NSAttributedString(string: "\(kmh)", attributes: [.font: font, .foregroundColor: UIColor.black]), in: r)
        }
    }

    /// A round mark with a symbol.
    static func dot(_ symbol: String, size: CGFloat, fill: UIColor, ink: UIColor) -> UIImage {
        make("dot \(symbol) \(size) \(fill) \(ink)", CGSize(width: size, height: size)) { r in
            fill.setFill()
            UIBezierPath(ovalIn: r).fill()
            UIColor.white.setStroke()
            let rim = UIBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
            rim.lineWidth = 1.5
            rim.stroke()
            let config = UIImage.SymbolConfiguration(pointSize: size * 0.48, weight: .bold)
            guard let image = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(ink, renderingMode: .alwaysOriginal) else { return }
            image.draw(at: CGPoint(x: r.midX - image.size.width / 2, y: r.midY - image.size.height / 2))
        }
    }

    /// A round mark with a number.
    static func number(_ text: String, size: CGFloat, fill: UIColor, ink: UIColor) -> UIImage {
        // as large as a finger, the mark in the middle
        make("number \(text) \(size) \(fill)", CGSize(width: 44, height: 44)) { all in
            let r = all.insetBy(dx: (44 - size) / 2, dy: (44 - size) / 2)
            fill.setFill()
            UIBezierPath(ovalIn: r).fill()
            UIColor.white.setStroke()
            let rim = UIBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            rim.lineWidth = 2
            rim.stroke()
            centre(NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: ink]), in: r)
        }
    }

    /// A name of the map, with its symbol where it has one.
    static func label(_ p: MapPlace, dark: Bool) -> UIImage {
        let ink = dark ? UIColor.white : UIColor(rgb: 0x171717), halo = dark ? UIColor.black : UIColor.white
        if p.kind == .roadNumber {
            let text = NSAttributedString(string: p.name, attributes: [.font: UIFont.systemFont(ofSize: 11, weight: .bold, width: .condensed), .foregroundColor: ink])
            let s = text.size()
            return make("road \(p.name) \(dark)", CGSize(width: s.width + 10, height: s.height + 4)) { r in
                (dark ? UIColor(rgb: 0x232826) : UIColor.white).setFill()
                let box = UIBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 4)
                box.fill()
                UIColor(rgb: dark ? 0x6E7A73 : 0x8A948E).setStroke()
                box.stroke()
                centre(text, in: r)
            }
        }
        let size: CGFloat
        switch p.kind {
        case .city: size = 18
        case .town: size = 15
        case .village: size = 13
        default: size = 12
        }
        let symbol = PlaceKinds.symbol(p.kind), settlement = p.kind.isSettlement
        // a petrol station's sign says enough
        let name = p.kind == .fuel || p.name.isEmpty ? "" : p.name.count > 26 ? p.name.prefix(25) + "…" : p.name
        let text = NSAttributedString(string: String(name), attributes: [.font: UIFont.systemFont(ofSize: size, weight: settlement ? .bold : .semibold), .foregroundColor: ink])
        let s = name.isEmpty ? .zero : text.size(), sign: CGFloat = settlement ? 0 : 20
        let width = max(s.width + 6, sign), key = "label \(p.kind.rawValue) \(name) \(dark)"
        return make(key, CGSize(width: width, height: sign + s.height + 4)) { r in
            if !settlement {
                dot(symbol, size: 20, fill: PlaceKinds.colour(p.kind), ink: .white).draw(at: CGPoint(x: r.midX - 10, y: 0))
            }
            guard !name.isEmpty else { return }
            let at = CGPoint(x: r.midX - s.width / 2, y: sign + 2)
            let edge = NSMutableAttributedString(attributedString: text)
            edge.addAttributes([.strokeColor: halo, .strokeWidth: 24, .foregroundColor: halo], range: NSRange(location: 0, length: edge.length))
            edge.draw(at: at)
            text.draw(at: at)
        }
    }

    /// The speed ridden beside the rider on the CarPlay map: red when it is too much.
    static func speed(_ kmh: Int, tooFast: Bool, dark: Bool, scale s: CGFloat) -> UIImage {
        let font = UIFont.systemFont(ofSize: 26 * s, weight: .bold, width: .condensed), small = UIFont.systemFont(ofSize: 10 * s, weight: .semibold)
        return make("speed \(kmh) \(tooFast) \(dark) \(s)", CGSize(width: 46 * s, height: 42 * s)) { r in
            (tooFast ? UIColor(rgb: 0xC62828) : dark ? UIColor(rgb: 0x0E0F10) : .white).withAlphaComponent(0.92).setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 10 * s).fill()
            let ink = tooFast || dark ? UIColor.white : UIColor(rgb: 0x171717)
            centre(NSAttributedString(string: "\(kmh)", attributes: [.font: font, .foregroundColor: ink]), in: CGRect(x: 0, y: 0, width: 46 * s, height: 29 * s))
            centre(NSAttributedString(string: "km/h", attributes: [.font: small, .foregroundColor: ink]), in: CGRect(x: 0, y: 27 * s, width: 46 * s, height: 12 * s))
        }
    }
}

/// How the kinds of places of the offline map look and are called.
enum PlaceKinds {
    /// What can be looked for around the rider.
    static let around: [MapPlace.Kind] = [.fuel, .food, .cafe, .viewpoint, .stay, .camping, .workshop, .hospital, .pharmacy, .toilets]

    static func symbol(_ k: MapPlace.Kind) -> String {
        switch k {
        case .city, .town, .village, .suburb, .hamlet: return "building.2"
        case .street, .roadNumber: return "road.lanes"
        case .peak: return "mountain.2.fill"
        case .pass: return "point.topleft.down.to.point.bottomright.curvepath"
        case .fuel: return "fuelpump.fill"
        case .food: return "fork.knife"
        case .cafe: return "cup.and.saucer.fill"
        case .stay: return "bed.double.fill"
        case .camping: return "tent.fill"
        case .viewpoint: return "binoculars.fill"
        case .sight: return "camera.fill"
        case .hospital: return "cross.fill"
        case .pharmacy: return "pills.fill"
        case .toilets: return "toilet.fill"
        case .workshop: return "wrench.and.screwdriver.fill"
        case .station: return "tram.fill"
        }
    }

    static func colour(_ k: MapPlace.Kind) -> UIColor {
        switch k {
        case .fuel: return UIColor(rgb: 0x1F6FD1)
        case .hospital, .pharmacy: return UIColor(rgb: 0xC62828)
        case .peak: return UIColor(rgb: 0x7A5A3A)
        case .pass, .viewpoint, .camping: return UIColor(rgb: 0x2F7A12)
        case .food, .cafe: return UIColor(rgb: 0xB35A00)
        default: return UIColor(rgb: 0x5B6660)
        }
    }

    static func name(_ k: MapPlace.Kind) -> String {
        switch k {
        case .city, .town, .village, .suburb, .hamlet: return String(localized: "Place")
        case .street, .roadNumber: return String(localized: "Street")
        case .peak: return String(localized: "Peak")
        case .pass: return String(localized: "Pass")
        case .fuel: return String(localized: "Petrol station")
        case .food: return String(localized: "Restaurant")
        case .cafe: return String(localized: "Café")
        case .stay: return String(localized: "Hotel")
        case .camping: return String(localized: "Campsite")
        case .viewpoint: return String(localized: "Viewpoint")
        case .sight: return String(localized: "Sight")
        case .hospital: return String(localized: "Hospital")
        case .pharmacy: return String(localized: "Pharmacy")
        case .toilets: return String(localized: "Toilets")
        case .workshop: return String(localized: "Workshop")
        case .station: return String(localized: "Station")
        }
    }
}
