import AppKit

/// Pure geometry, including displays to the left/below the primary display.
enum WindowGeometry {
    static func fittingHeight(_ height: CGFloat, frame: NSRect, visible: NSRect) -> NSRect {
        let top = min(frame.maxY, visible.maxY)
        let fitted = min(height, max(1, top - visible.minY))
        return constrain(NSRect(x: frame.minX, y: top - fitted, width: frame.width, height: fitted), to: visible)
    }

    @MainActor static func minimumSize(on screen: NSScreen, titleBar: CGFloat = 0) -> NSSize {
        NSSize(width: min(Preferences.widthRange.lowerBound, screen.visibleFrame.width),
               height: min(Preferences.heightRange.lowerBound, max(1, screen.visibleFrame.height - titleBar)))
    }

    static func constrain(_ frame: NSRect, to visibleFrame: NSRect) -> NSRect {
        let width = min(max(1, frame.width), max(1, visibleFrame.width))
        let height = min(max(1, frame.height), max(1, visibleFrame.height))
        let x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - width)
        let y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }
    @MainActor static func screen(for frame: NSRect) -> NSScreen? {
        NSScreen.screens.max { a, b in
            let x = frame.intersection(a.frame), y = frame.intersection(b.frame)
            return (x.isNull ? 0 : x.width*x.height) < (y.isNull ? 0 : y.width*y.height)
        } ?? NSScreen.main
    }
}
