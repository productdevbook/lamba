import CoreGraphics

/// Where the user put the Lamba bar.
///
/// Stored as a share of the free room rather than as a point: the bar grows and shrinks with what it
/// shows, and one at the right edge should then grow to the left, one in the middle to both sides.
/// It also keeps the bar on the screen when the resolution or the macOS Dock changes.
public struct BarPlacement: Codable, Equatable, Sendable {
    /// 0: left edge, 1: right edge.
    public var x: Double
    /// 0: bottom edge, 1: top edge.
    public var y: Double
    /// The display's UUID; `nil` is the main one.
    public var display: String?

    /// Bottom center, right above the macOS Dock.
    public static let standard = BarPlacement(x: 0.5, y: 0)

    /// Distance to the edges of the usable screen area.
    public static let margin: CGFloat = 8
    private static let snapDistance: CGFloat = 12

    public init(x: Double, y: Double, display: String? = nil) {
        self.x = x
        self.y = y
        self.display = display
    }

    /// The placement of a bar whose lower left corner is at `origin`; outside of `area` counts as its edge.
    public init(origin: CGPoint, size: CGSize, in area: CGRect, display: String?) {
        let room = Self.room(for: size, in: area)
        self.init(
            x: Self.share(of: origin.x, from: room.minX, length: room.width, fallback: 0.5),
            y: Self.share(of: origin.y, from: room.minY, length: room.height, fallback: 0),
            display: display
        )
    }

    /// The bar's lower left corner.
    public func origin(for size: CGSize, in area: CGRect) -> CGPoint {
        let room = Self.room(for: size, in: area)
        return CGPoint(x: room.minX + room.width * x, y: room.minY + room.height * y)
    }

    /// Snaps to the edges and the horizontal center while the bar is dragged.
    public func snapped(for size: CGSize, in area: CGRect) -> BarPlacement {
        let room = Self.room(for: size, in: area)
        var result = self
        for stop in [0, 0.5, 1] where abs(x - stop) * room.width <= Self.snapDistance { result.x = stop }
        for stop in [0, 1.0] where abs(y - stop) * room.height <= Self.snapDistance { result.y = stop }
        return result
    }

    /// Where the lower left corner can be. A bar too wide for the screen is centered.
    private static func room(for size: CGSize, in area: CGRect) -> CGRect {
        let width = area.width - margin * 2 - size.width, height = area.height - margin * 2 - size.height
        return CGRect(
            x: width > 0 ? area.minX + margin : area.midX - size.width / 2, y: area.minY + margin,
            width: max(width, 0), height: max(height, 0)
        )
    }

    private static func share(of value: CGFloat, from start: CGFloat, length: CGFloat, fallback: Double) -> Double {
        length > 0 ? min(max(Double((value - start) / length), 0), 1) : fallback
    }
}

/// Where a popover of the bar opens: above its item, or below when the bar is near the top.
public enum PopoverPlacement {
    private static let gap: CGFloat = 8

    /// Lower left corner; `anchor` and `screen` have a bottom-left origin.
    public static func origin(for size: CGSize, anchor: CGRect, in screen: CGRect) -> CGPoint {
        let above = screen.maxY - anchor.maxY, below = anchor.minY - screen.minY
        let opensAbove = size.height + gap * 2 <= above || above >= below
        let y = opensAbove ? anchor.maxY + gap : anchor.minY - gap - size.height
        return CGPoint(
            x: min(max(anchor.midX - size.width / 2, screen.minX + gap), screen.maxX - size.width - gap),
            y: max(min(y, screen.maxY - size.height - gap), screen.minY + gap)
        )
    }
}
