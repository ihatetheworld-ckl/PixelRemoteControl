import CoreGraphics

/// Latch the driving edge for a resize gesture; do not switch axes on every noisy mouse sample.
public struct LiveResizeAxis {
    private var useWidth: Bool?
    public init() {}
    public mutating func reset() { useWidth = nil }
    public mutating func width(proposed: CGSize, current: CGSize, ratio: CGFloat,
                               toolbar: CGFloat, bezel: CGFloat) -> CGFloat {
        if useWidth == nil {
            useWidth = abs(proposed.width - current.width) >= abs((proposed.height - current.height) * ratio)
        }
        return useWidth == true ? proposed.width : (proposed.height - toolbar - 2 * bezel) * ratio + 2 * bezel
    }
}
