import KawaNavCore
import MapKit
import UIKit

/// KawaNav's own map as tiles, drawn on the phone from the offline maps: nothing is loaded for it.
final class MapTiles: MKTileOverlay, @unchecked Sendable {
    let dark: Bool
    let painter: MapPainter

    init(_ painter: MapPainter, dark: Bool) {
        self.painter = painter
        self.dark = dark
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
        minimumZ = 3
        maximumZ = 19
        tileSize = CGSize(width: 256, height: 256)
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        let painter = painter, dark = dark
        DispatchQueue.global(qos: .userInitiated).async {
            let items = painter.tile(z: path.z, x: path.x, y: path.y, dark: dark)
            result(MapTiles.picture(items, dark: dark, scale: max(1, path.contentScaleFactor)), nil)
        }
    }

    static func picture(_ items: [MapPainter.Item], dark: Bool, scale: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format).pngData { r in
            let c = r.cgContext
            c.setFillColor(UIColor(rgb: MapPainter.ground(dark: dark)).cgColor)
            c.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            c.setLineJoin(.round)
            for item in items {
                let path = CGMutablePath()
                for line in item.lines where line.count > 1 {
                    path.addLines(between: line.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
                }
                c.addPath(path)
                if let fill = item.fill {
                    c.setFillColor(UIColor(rgb: fill).cgColor)
                    c.fillPath(using: .evenOdd)
                } else if let stroke = item.stroke {
                    c.setStrokeColor(UIColor(rgb: stroke).cgColor)
                    c.setLineWidth(CGFloat(item.width))
                    c.setLineCap(item.dash.isEmpty ? .round : .butt)
                    c.setLineDash(phase: 0, lengths: item.dash.map { CGFloat($0) })
                    c.strokePath()
                }
            }
        }
    }
}
