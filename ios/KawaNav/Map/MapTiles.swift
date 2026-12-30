import KawaNavCore
import MapKit
import UIKit

/// KawaNav's own map over the whole world, drawn on the phone from the offline maps: nothing is loaded for it.
final class MapTiles: NSObject, MKOverlay {
    let dark: Bool
    let painter: MapPainter
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world

    init(_ painter: MapPainter, dark: Bool) {
        self.painter = painter
        self.dark = dark
    }

    /// Apple's map is not needed below it.
    func canReplaceMapContent() -> Bool { true }
}

/// Draws the map at once where MapKit asks for it. What was drawn before stays, only larger or smaller, until
/// then: with tiles that come later (`MKTileOverlay`) the map went blank at each step of a zoom.
final class MapTilesRenderer: MKOverlayRenderer {
    private final class Tile {
        let items: [MapPainter.Item]
        init(_ items: [MapPainter.Item]) { self.items = items }
    }

    private let tiles: MapTiles
    /// What the tiles show, for the parts of one that MapKit asks for one by one. Safe from several threads.
    private let known = NSCache<NSString, Tile>()

    init(_ tiles: MapTiles) {
        self.tiles = tiles
        known.countLimit = 60
        super.init(overlay: tiles)
    }

    override func canDraw(_ mapRect: MKMapRect, zoomScale: MKZoomScale) -> Bool { true }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in c: CGContext) {
        c.setFillColor(UIColor(rgb: MapPainter.ground(dark: tiles.dark)).cgColor)
        c.fill(rect(for: mapRect))
        let world = MKMapSize.world.width, z = max(3, min(19, Int(log2(world * Double(zoomScale) / 256).rounded())))
        let n = 1 << z, side = world / Double(n)
        func number(_ v: Double) -> Int { max(0, min(n - 1, Int((v / side).rounded(.down)))) }
        // the last one begins before the edge
        let last = side * 1e-6
        for y in number(mapRect.minY)...number(mapRect.maxY - last) {
            for x in number(mapRect.minX)...number(mapRect.maxX - last) {
                let area = rect(for: MKMapRect(x: Double(x) * side, y: Double(y) * side, width: side, height: side))
                c.saveGState()
                c.clip(to: area)
                c.translateBy(x: area.minX, y: area.minY)
                c.scaleBy(x: area.width / 256, y: area.height / 256)
                paint(tile(z, x, y), c)
                c.restoreGState()
            }
        }
    }

    private func tile(_ z: Int, _ x: Int, _ y: Int) -> Tile {
        let key = "\(z) \(x) \(y)" as NSString
        if let t = known.object(forKey: key) { return t }
        let t = Tile(tiles.painter.tile(z: z, x: x, y: y, dark: tiles.dark))
        known.setObject(t, forKey: key)
        return t
    }

    private func paint(_ tile: Tile, _ c: CGContext) {
        c.setLineJoin(.round)
        for item in tile.items {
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
