import AppKit
import SwiftUI

enum Metric {
    static func percent(_ value: Double?) -> String {
        guard let value, (0...100).contains(value) else { return "—" }
        for cutoff in [80.0, 90.0, 95.0] where value < cutoff && value.rounded() == cutoff {
            return "<\(Int(cutoff))%"
        }
        return "\(Int(value.rounded()))%"
    }

    // Quota colors still use the raw consumption. Keep the displayed balance on
    // the correct side of the same cutoffs even when rounding to whole numbers.
    static func remainingQuota(used: Double?) -> String {
        guard let used, (0...100).contains(used) else { return "—" }
        let balance = 100 - used
        if used > 0 && balance.rounded() == 100 { return "<100%" }
        if used < 100 && balance.rounded() == 0 { return "<1%" }
        for cutoff in [80.0, 90.0, 95.0] where used < cutoff && balance.rounded() == 100 - cutoff {
            return ">\(Int(100 - cutoff))%"
        }
        return "\(Int(balance.rounded()))%"
    }

    static func ratio(_ used: Int64?, _ total: Int64?) -> Double? {
        guard let used, let total, total > 0, (0...total).contains(used) else { return nil }
        return Double(used) / Double(total) * 100
    }

    static func gib(_ bytes: Int64?, trim: Bool = false) -> String {
        guard let bytes, bytes >= 0 else { return "—" }
        let value = String(format: "%.1f", Double(bytes) / 1_073_741_824)
        return trim && value.hasSuffix(".0") ? String(value.dropLast(2)) : value
    }

    static func temperature(_ value: Double?) -> String {
        guard let value, (-20...150).contains(value) else { return "—" }
        return value < 85 && value.rounded() == 85 ? "<85°C" : "\(Int(value.rounded()))°C"
    }

    static func elapsed(_ seconds: Int) -> String {
        guard seconds >= 0 else { return "—" }
        return String(format: "%02ld:%02ld:%02ld", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

enum Palette {
    private static func pair(_ light: Int, _ dark: Int, _ alpha: (Double, Double) = (1, 1),
                             contrast: (Int, Int)? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = appearance.bestMatch(from: [.accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
            let increased = highContrast == .accessibilityHighContrastAqua || highContrast == .accessibilityHighContrastDarkAqua
            let colors = increased ? contrast ?? (light, dark) : (light, dark)
            let value = isDark ? colors.1 : colors.0
            let opacity = increased && contrast != nil ? 1 : isDark ? alpha.1 : alpha.0
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: opacity)
        })
    }

    static let window = pair(0xFCFCFD, 0x232426)
    static let text = pair(0x16181B, 0xF5F6F8)
    static let muted = pair(0x525963, 0xC2C6CD)
    static let quiet = pair(0x686E78, 0xA4AAB3, contrast: (0x363B42, 0xE3E5E8))
    static let line = pair(0xE5E7EB, 0x393B40, contrast: (0x81858D, 0x92969D))
    static let subtle = pair(0xF0F2F4, 0x303134)
    static let control = pair(0xEBEDEF, 0x17181A)
    static let active = pair(0xFFFFFF, 0x505155)
    static let green = pair(0x08815B, 0x67D9AF, contrast: (0x00563E, 0x8BF5CF))
    static let summary = pair(0x196B54, 0x8AD8BE, contrast: (0x004934, 0xAEF9D9))
    static let red = pair(0xC6323B, 0xFF8488, contrast: (0x98101D, 0xFFADB0))
    static let sparkHigh = pair(0xD04D50, 0xFF9191)
    static let orange = pair(0xAB5E09, 0xF8BC6C, contrast: (0x793B00, 0xFFDC96))
    static let highlight = pair(0xE3F5EC, 0x173D32)
    static let ink = pair(0x128765, 0x5BD8AA, contrast: (0x00563E, 0x8BF5CF))
    static let bar = pair(0x14A276, 0x4ED4A4, contrast: (0x006146, 0x83F9CA))
    static let track = pair(0xE6EDEA, 0x384440)
    static let claude = pair(0xCB6338, 0xED936A)
    static let thin = pair(0x1C2026, 0xFFFFFF, (0.118, 0.125), contrast: (0x717680, 0xC0C2C7))
    static let shadow = pair(0x1B2332, 0x000000, (0.098, 0.267))

    static func utilization(_ percent: Double?, stale: Bool = false) -> Color {
        guard !stale, let percent, (0...100).contains(percent) else { return muted }
        return percent >= 90 ? red : green
    }

    static func temperature(_ degrees: Double?, stale: Bool = false) -> Color {
        guard !stale, let degrees, (-20...150).contains(degrees) else { return muted }
        return degrees >= 85 ? red : text
    }

    static func quota(_ percent: Double?, stale: Bool = false) -> Color {
        guard !stale, let percent, (0...100).contains(percent) else { return muted }
        return percent >= 95 ? red : percent >= 80 ? orange : bar
    }
}

// The reference breakpoints depend on the content width, not the screen or saved panel size.
struct MonitorLayout: Equatable {
    var width: CGFloat = 410
    var colorNormal = true
    var showHistory = true
    var differentiate = false
    var compact: Bool { width <= 390 }
    var narrow: Bool { width <= 349 }
    var gutter: CGFloat { narrow ? 12 : compact ? 16 : 20 }
    var segmentInset: CGFloat { narrow ? 12 : 16 }
    var ring: CGFloat { narrow ? 42 : compact ? 48 : 56 }
    var gap: CGFloat { narrow ? 5 : compact ? 7 : 10 }
    var summaryGap: CGFloat { narrow ? 7 : compact ? 9 : 14 }
    var summarySize: CGFloat { narrow ? 11.5 : 12 }
    var readingSize: CGFloat { narrow ? 12 : 13 }
    var captionSize: CGFloat { narrow ? 11 : 11.5 }

    func usage(_ value: Double?, stale: Bool, summary: Bool = false) -> Color {
        let color = Palette.utilization(value, stale: stale)
        guard color == Palette.green else { return color }
        return colorNormal ? (summary ? Palette.summary : Palette.green) : Palette.text
    }
}

private struct MonitorLayoutKey: EnvironmentKey {
    static let defaultValue = MonitorLayout()
}

extension EnvironmentValues {
    var monitorLayout: MonitorLayout {
        get { self[MonitorLayoutKey.self] }
        set { self[MonitorLayoutKey.self] = newValue }
    }
}

struct MonitorIcon: View {
    private let name: String
    private let size: CGFloat
    init(_ name: String, size: CGFloat) { self.name = name; self.size = size }

    var body: some View {
        Image(nsImage: Self.image(name)).resizable().renderingMode(.template)
            .frame(width: size, height: size).accessibilityHidden(true)
    }

    private static var images: [String: NSImage] = [:]
    private static func image(_ name: String) -> NSImage {
        if let image = images[name] { return image }
        let url = name == "MenuCat" ? Bundle.main.url(forResource: name, withExtension: "png")
            : Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Icons")
        let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage(size: .zero)
        image.isTemplate = true
        images[name] = image
        return image
    }
}

// Small line symbols alongside the bundled template icons.
enum MonitorGlyph: Shape {
    case sliders, activity, thermometer, layers

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func line(_ points: CGPoint...) { path.addLines(points) }
        switch self {
        case .sliders:
            for (x, y) in [(14.0, 5.0), (8.0, 12.0), (16.0, 19.0)] {
                line(.init(x: 3, y: y), .init(x: x == 8 ? x : x - 4, y: y))
                line(.init(x: x, y: y - 2), .init(x: x, y: y + 2))
                line(.init(x: x == 8 ? x + 4 : x, y: y), .init(x: 21, y: y))
            }
        case .activity:
            line(.init(x: 2, y: 12), .init(x: 6, y: 12), .init(x: 9, y: 2),
                 .init(x: 15, y: 22), .init(x: 18, y: 12), .init(x: 22, y: 12))
        case .thermometer:
            path.addArc(center: .init(x: 12, y: 4), radius: 2, startAngle: .degrees(180),
                        endAngle: .degrees(360), clockwise: false)
            path.addArc(center: .init(x: 12, y: 18), radius: 4, startAngle: .degrees(-60),
                        endAngle: .degrees(240), clockwise: false)
            path.closeSubpath()
        case .layers:
            line(.init(x: 2, y: 8), .init(x: 12, y: 2.5), .init(x: 22, y: 8), .init(x: 12, y: 13.5))
            path.closeSubpath()
            line(.init(x: 4, y: 14.5), .init(x: 2, y: 16), .init(x: 12, y: 21.5),
                 .init(x: 22, y: 16), .init(x: 20, y: 14.5))
        }
        return path.applying(.init(scaleX: rect.width / 24, y: rect.height / 24))
    }

    func icon(size: CGFloat) -> some View {
        stroke(style: StrokeStyle(lineWidth: size * 1.85 / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct DisclosureArrow: View {
    let expanded: Bool
    var size: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MonitorIcon("chevron-right", size: size).foregroundStyle(Palette.quiet)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: expanded)
    }
}

struct RowButtonStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = 9

    func makeBody(configuration: Configuration) -> some View {
        HoverRow(configuration: configuration, selected: selected, radius: radius)
    }

    private struct HoverRow: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let radius: CGFloat
        @State private var hovering = false
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius)
            configuration.label
                .contentShape(Rectangle())
                .background(configuration.isPressed ? Palette.control : selected || hovering ? Palette.subtle : .clear,
                            in: shape)
                .contentShape(.focusEffect, shape)
                .onHover { hovering = $0 }
        }
    }
}

extension View {
    func detailRule() -> some View {
        padding(.vertical, 1).padding(.leading, 13)
            .overlay(alignment: .leading) { Palette.line.frame(width: 2) }
            .padding(.leading, 3).padding(.top, 3).padding(.bottom, 9)
    }
}
