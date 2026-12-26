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
    private static func pair(_ light: Int, _ dark: Int, _ alpha: (Double, Double) = (1, 1)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let value = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: isDark ? alpha.1 : alpha.0)
        })
    }

    static let window = pair(0xF3F4F6, 0x242529)
    static let card = pair(0xFFFFFF, 0x323338)
    static let text = pair(0x1C2025, 0xF4F4F7)
    static let muted = pair(0x626870, 0xB5B7C0)
    static let quiet = pair(0x7B818A, 0xA1A4AE)
    static let line = pair(0xE7E9EC, 0x46474C)
    static let subtle = pair(0xF3F6F7, 0x3B3E42)
    static let pressed = pair(0xEDF1F3, 0x42464C)
    static let control = pair(0xE1E3E7, 0x17191C)
    static let active = pair(0xFFFFFF, 0x4E5057)
    static let green = pair(0x087955, 0x80E2B7)
    static let red = pair(0xC12C36, 0xFF8C91)
    static let orange = pair(0xA25A0A, 0xEFBA7E)
    static let highlight = pair(0xDDF5EA, 0x164B3B)
    static let bar = pair(0x30A47D, 0x57CAA3)
    static let track = pair(0xE9EBEE, 0x4C5054)
    static let thin = pair(0x172B39, 0x050609, (0.10, 0.39))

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

struct DisclosureArrow: View {
    let expanded: Bool
    var body: some View {
        MonitorIcon("chevron-right", size: 14).foregroundStyle(Palette.quiet)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .animation(.easeOut(duration: 0.16), value: expanded)
    }
}

struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverRow(configuration: configuration)
    }

    private struct HoverRow: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label.contentShape(Rectangle())
                .background(configuration.isPressed ? Palette.pressed : hovering ? Palette.subtle : .clear)
                .onHover { hovering = $0 }
        }
    }
}

extension View {
    func monitorCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .circular)
        return background(Palette.card).clipShape(shape)
            .overlay(shape.stroke(Palette.thin, lineWidth: 0.5))
            .shadow(color: Palette.thin, radius: 1, y: 1)
    }
}
