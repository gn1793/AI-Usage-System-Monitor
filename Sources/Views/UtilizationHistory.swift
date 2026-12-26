import SwiftUI

/// Both dashboards can receive the same publication. Keep a single buffer for the live
/// host object, without retaining a removed host or subscribing when a row is absent.
@MainActor
private final class HostTraces {
    private static let buffers = NSMapTable<HostMonitor, HostTraces>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    var history = UtilizationHistory()

    static func buffer(for host: HostMonitor) -> HostTraces {
        if let existing = buffers.object(forKey: host) { return existing }
        let buffer = HostTraces()
        buffers.setObject(buffer, forKey: host)
        return buffer
    }
}

/// A rolling window of published readings, keyed by physical device, instance and metric.
struct UtilizationHistory {
    @MainActor
    static func current(for host: HostMonitor, reading: ServerViewState, interval: Int) -> Self {
        let buffer = HostTraces.buffer(for: host)
        buffer.history.observe(reading, interval: interval)
        return buffer.history
    }

    private enum Stream: Hashable {
        case device(String, sm: Bool)
        case instance(parent: String, uuid: String, profile: String?, source: String?)

        static func mig(_ instance: MIGInstance, on gpu: GPUInfo) -> Self {
            .instance(parent: gpu.id, uuid: instance.id, profile: instance.profile, source: instance.utilizationSource)
        }
    }

    private var series: [Stream: [Double]] = [:]
    private var last: (host: String, boot: String?, sequence: Int, received: Date)?

    mutating func observe(_ state: ServerViewState, interval: Int) {
        guard !state.isStale, state.error == nil, state.gpuError == nil,
              let snapshot = state.snapshot, snapshot.sequence > 0, snapshot.gpuError == nil,
              let received = state.receivedAt else {
            self = Self()
            return
        }
        if let last {
            let continuous = last.host == state.id && last.boot == snapshot.bootID
            if continuous && last.sequence == snapshot.sequence { return }
            let gap = received.timeIntervalSince(last.received)
            if !continuous || snapshot.sequence - 1 != last.sequence || gap < 0 || gap > Double(interval) * 3 {
                series.removeAll()
            }
        }
        last = (state.id, snapshot.bootID, snapshot.sequence, received)
        // Rebuild the set of keys so missing devices or readings interrupt a trace.
        var next: [Stream: [Double]] = [:]
        func append(_ value: Double?, to key: Stream) {
            guard let value, (0...100).contains(value) else { return }
            next[key] = (series[key] ?? []).suffix(18) + [value]
        }
        // The collector can fall back to the slot number. It cannot identify a replacement card.
        for gpu in snapshot.gpus where !gpu.id.isEmpty && gpu.id != "gpu-\(gpu.index)" {
            append(gpu.utilizationPercent ?? gpu.smUtilizationPercent,
                   to: .device(gpu.id, sm: gpu.utilizationPercent == nil))
            for instance in gpu.mig ?? [] where !instance.id.isEmpty {
                append(instance.utilizationPercent, to: .mig(instance, on: gpu))
            }
        }
        series = next
    }

    func values(for gpu: GPUInfo, instance: MIGInstance? = nil) -> [Double] {
        let key: Stream = instance.map { .mig($0, on: gpu) }
            ?? .device(gpu.id, sm: gpu.utilizationPercent == nil)
        return series[key] ?? []
    }
}

struct UtilizationTrace: View {
    let samples: [Double]
    @Environment(\.monitorLayout) private var layout
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let high = Palette.utilization(samples.last) == Palette.red
        let color = high ? Palette.sparkHigh : layout.colorNormal ? Palette.green : Palette.quiet
        Canvas { context, size in
            guard samples.count > 1 else { return }
            let step = (size.width - 2) / CGFloat(samples.count - 1)
            var line = Path()
            for (i, value) in samples.enumerated() {
                let point = CGPoint(x: 1 + CGFloat(i) * step, y: size.height - 2 - (size.height - 4) * value / 100)
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            if !opaque {
                var fill = line
                fill.addLine(to: CGPoint(x: size.width - 1, y: size.height))
                fill.addLine(to: CGPoint(x: 1, y: size.height))
                fill.closeSubpath()
                context.fill(fill, with: .linearGradient(
                    Gradient(colors: [color.opacity(0.18), color.opacity(0.01)]),
                    startPoint: CGPoint(x: 0, y: line.boundingRect.minY), endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        }
        .frame(width: layout.compact ? 42 : 52, height: 22)
        .accessibilityLabel("최근 사용률 추이").accessibilityValue("표본 \(samples.count)개")
    }
}
