import CoreGraphics

public enum WindowFit {
    /// The window content size in points for a remote screen of `pixels`. Uses the wanted
    /// scale when it fits into `available`, and otherwise the largest scale that fits.
    public static func contentSize(pixels: CGSize, pointsPerPixel: CGFloat, available: CGSize) -> CGSize {
        let wanted = CGSize(width: pixels.width * pointsPerPixel, height: pixels.height * pointsPerPixel)
        guard wanted.width > 0, wanted.height > 0, available.width > 0, available.height > 0 else { return wanted }
        let shrink = min(available.width / wanted.width, available.height / wanted.height)
        guard shrink < 1 else { return wanted }
        return CGSize(width: (wanted.width * shrink).rounded(.down), height: (wanted.height * shrink).rounded(.down))
    }

    /// Moves `frame` the shortest way to lie inside `visible`.
    public static func moved(_ frame: CGRect, into visible: CGRect) -> CGRect {
        var f = frame
        f.origin.x = max(visible.minX, min(f.minX, visible.maxX - f.width))
        f.origin.y = min(visible.maxY - f.height, max(f.minY, visible.minY))
        return f
    }
}
