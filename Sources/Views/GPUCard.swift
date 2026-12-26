import SwiftUI

private protocol GPUReadings: Sendable {
    var utilizationPercent: Double? { get }
    var memoryUsedBytes: Int64? { get }
    var memoryTotalBytes: Int64? { get }
    var memoryFreeBytes: Int64? { get }
    var temperatureC: Double? { get }
}
extension GPUInfo: GPUReadings {}
extension MIGInstance: GPUReadings {}

struct GPUColumns: View {
    private let title: String
    private let tooltip: String
    private var readings: (any GPUReadings)?
    private var smPercent: Double?
    private var parentTemperature: Double?
    private var stale = false
    private var expanded: Bool?
    private let reserveArrow: Bool

    init(model: String, reserveArrow: Bool = true) {
        let prefix = ["NVIDIA GeForce ", "NVIDIA "].first(where: { model.hasPrefix($0) })
        title = String(model.dropFirst(prefix?.count ?? 0))
        tooltip = model
        self.reserveArrow = reserveArrow
    }

    init(gpu: GPUInfo, stale: Bool, expanded: Bool? = nil) {
        title = "GPU \(gpu.index)"
        tooltip = gpu.name
        readings = gpu
        if gpu.utilizationPercent == nil { smPercent = gpu.smUtilizationPercent }
        self.stale = stale
        self.expanded = expanded
        reserveArrow = expanded != nil
    }

    init(instance: MIGInstance, index: Int, parent: GPUInfo, stale: Bool) {
        title = "MIG \(instance.index ?? index)"
        tooltip = "GPU \(parent.index) · \(instance.uuid)"
        readings = instance
        if instance.temperatureC == nil { parentTemperature = parent.temperatureC }
        self.stale = stale
        reserveArrow = false
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 370
            let gap: CGFloat = compact ? 4 : 10
            let padding: CGFloat = compact ? 10 : 14
            let accessory = reserveArrow ? gap + 14 : 0
            let unit = max(0, geometry.size.width - 2 * padding - 3 * gap - accessory) / 4.05
            // Allow the shared temperature label ("GPU 86°C") even at 340pt.
            let temperatureWidth = reserveArrow ? 0.75 * unit : max(64, 0.75 * unit)
            HStack(spacing: gap) {
                Text(title)
                    .truncationMode(reserveArrow ? .middle : .tail)
                    .frame(width: max(0, 1.85 * unit - temperatureWidth), alignment: .leading)
                    .help(tooltip)
                Group {
                    if let readings {
                        let percent = readings.utilizationPercent ?? smPercent
                        Text((smPercent == nil ? "" : "SM ") + Metric.percent(percent)).fontWeight(.semibold)
                            .foregroundStyle(Palette.utilization(percent, stale: stale))
                            .help(smPercent == nil ? "GPU 사용률" : "물리 GPU의 연산 코어(SM) 사용률")
                    } else { Text("사용률") }
                }.frame(width: 0.75 * unit, alignment: .trailing)
                Group {
                    if let readings { memory(readings) } else { Text("VRAM 사용") }
                }.frame(width: 1.45 * unit, alignment: .trailing)
                Group {
                    if let readings {
                        let temperature = readings.temperatureC ?? parentTemperature
                        let color = Palette.temperature(temperature, stale: stale)
                        Text((parentTemperature == nil ? "" : "GPU ") + Metric.temperature(temperature))
                            .foregroundStyle(color)
                            .fontWeight(color == Palette.red ? .semibold : .regular)
                            .help(parentTemperature == nil ? "온도" : "이 MIG의 물리 GPU에서 측정한 온도")
                    } else { Text("온도") }
                }.frame(width: temperatureWidth, alignment: .trailing)
                if reserveArrow {
                    DisclosureArrow(expanded: expanded == true).opacity(expanded == nil ? 0 : 1)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .font(.system(size: readings == nil ? 11.5 : 13, weight: readings == nil || expanded == true ? .medium : .regular))
            .foregroundStyle(readings == nil || stale ? Palette.muted : Palette.text)
            .padding(.leading, padding + 1).padding(.trailing, padding - 1)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: readings == nil ? 15.5 : 34)
        .padding(.top, readings == nil ? 11 : 0).padding(.bottom, readings == nil ? 4 : 0)
    }

    @ViewBuilder private func memory(_ gpu: any GPUReadings) -> some View {
        if let percent = Metric.ratio(gpu.memoryUsedBytes, gpu.memoryTotalBytes) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(Metric.gib(gpu.memoryUsedBytes)).fontWeight(.semibold)
                    .foregroundStyle(Palette.utilization(percent, stale: stale))
                Text("/ \(Metric.gib(gpu.memoryTotalBytes, trim: true)) GiB")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            }.help("VRAM \(Metric.percent(percent)) 사용 · 여유 \(Metric.gib(gpu.memoryFreeBytes)) GiB")
        } else { Text("—").foregroundStyle(Palette.muted) }
    }
}

struct GPUCard: View {
    let gpu: GPUInfo
    let alias: String
    let bootID: String?
    let stale: Bool
    let expanded: Bool
    @ObservedObject var watches: ProcessWatchService
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            GPUColumns(gpu: gpu, stale: stale, expanded: expanded)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(description)
        .accessibilityHint(expanded ? "프로세스 접기" : "프로세스 펼치기")
        if expanded {
            if let processes = gpu.processes {
                if processes.isEmpty && gpu.processesPartial != true { message("실행 중인 연산 프로세스 없음") }
                ForEach(processes) { process in
                    processRow(process)
                }
                if gpu.processesPartial == true { message("일부 표시 · 일부 프로세스 확인 불가") }
            } else {
                message("프로세스 확인 불가")
            }
        }
    }

    private var description: String {
        let percent = Metric.ratio(gpu.memoryUsedBytes, gpu.memoryTotalBytes)
        return "\(stale ? "이전 값, " : "")\(gpu.name) GPU \(gpu.index), 사용률 \(Metric.percent(gpu.utilizationPercent)), "
            + "VRAM 사용 \(Metric.percent(percent)), 온도 \(Metric.temperature(gpu.temperatureC))"
    }

    private func message(_ text: String) -> some View {
        Text(text).foregroundStyle(Palette.muted).frame(maxWidth: .infinity).processBackground()
    }

    private func processRow(_ process: GPUProcess) -> some View {
        let key = ProcessKey(alias: alias, bootID: bootID ?? "", pid: process.pid, starttime: process.starttime)
        let status = watches.status(for: key)
        return HStack(spacing: 8) {
            MonitorIcon("corner-down-right", size: 14).foregroundStyle(Palette.quiet)
            HStack(spacing: 0) {
                if let parent = process.parentName {
                    Text(parent + " → ").foregroundStyle(Palette.muted).truncationMode(.middle)
                }
                Text(process.name).foregroundStyle(stale ? Palette.muted : Palette.text)
                    .truncationMode(.middle).layoutPriority(1)
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced)).tracking(-0.25)
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            .help((process.parentName.map { $0 + " → " } ?? "") + "\(process.name) · PID \(process.pid)")
            Text(Metric.elapsed(process.elapsedSeconds)).foregroundStyle(Palette.muted)
                .padding(.trailing, 4).fixedSize()
            WatchButton(status: status, name: process.name) {
                Task { await watches.toggle(key, gpuIndex: gpu.index, name: process.name) }
            }
            .disabled(status == nil && (stale || UUID(uuidString: key.bootID) == nil))
        }.processBackground()
    }
}

extension View {
    func processBackground() -> some View {
        font(.system(size: 12)).padding(.leading, 10).padding(.trailing, 6)
            .frame(minHeight: 40)
            .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 4)
    }
}

struct WatchButton: View {
    let status: WatchStatus?
    let name: String
    let action: () -> Void
    @State private var hovering = false

    private var title: String {
        switch status {
        case .watching: "알림 켜짐"
        case .pending: "확인 대기"
        case .requesting: "권한 요청 중"
        case nil: "종료 알림"
        }
    }

    var body: some View {
        let on = status == .watching
        Button(action: action) {
            HStack(spacing: 5) {
                MonitorIcon(on ? "bell-ring" : "bell", size: 14)
                Text(title).font(.system(size: 12, weight: .medium))
            }.foregroundStyle(on || hovering ? Palette.green : status == nil ? Palette.text : Palette.muted)
                .padding(.horizontal, 9).frame(height: 28)
                .background(on ? Palette.highlight : Palette.card, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(on ? Palette.bar : Palette.thin, lineWidth: 1))
        }.fixedSize().onHover { hovering = $0 }
            .accessibilityLabel("\(name) \(title)").accessibilityHint(status == nil ? "감시 시작" : "감시 해제")
    }
}
