import Foundation

/// How large the rider, its speed and the signs are drawn on a CarPlay screen. The screens run from 400 x 240 points on a
/// motorcycle to three times that in a car, and CarPlay's own panels cover up to half of the small ones.
public enum CarSize: Int, CaseIterable, Sendable {
    case small, medium, large

    private var factor: Double {
        switch self {
        case .small: 0.8
        case .medium: 1
        case .large: 1.3
        }
    }

    /// The dot, the speed on its one side and the limit on the other, with some air at the edges.
    public static let clusterWidth = 164.0

    /// The factor to draw with, where `width` x `height` points of the map are free of panels. What stands beside
    /// the rider always fits between the panel and the edge of the screen.
    public func scale(width: Double, height: Double) -> Double {
        guard width > 0, height > 0 else { return factor }
        let screen = min(1.4, max(0.9, height / 260))
        return max(0.6, min(screen * factor, width / CarSize.clusterWidth))
    }
}
