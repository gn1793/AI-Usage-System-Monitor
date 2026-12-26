import SwiftUI

func gpuModel(_ name: String) -> String {
    let prefix = ["NVIDIA GeForce ", "NVIDIA "].first(where: { name.hasPrefix($0) })
    return String(name.dropFirst(prefix?.count ?? 0))
}

struct MemoryReading: View {
    let used: Int64?
    let total: Int64?
    let free: Int64?
    let stale: Bool
    var detail = false
    @Environment(\.monitorLayout) private var layout

    var body: some View {
        if let percent = Metric.ratio(used, total) {
            let color = layout.usage(percent, stale: stale)
            let amount = Text(Metric.gib(used)).fontWeight(detail ? .medium : .semibold)
                .foregroundStyle(color).underline(layout.differentiate && color == Palette.red)
            let unit = Text(" / \(Metric.gib(total, trim: true)) GiB")
                .font(.system(size: layout.captionSize)).foregroundStyle(Palette.quiet)
            Text("\(amount)\(unit)").tracking(-0.14)
                .help("VRAM \(Metric.percent(percent)) 사용 · 여유 \(Metric.gib(free)) GiB")
        } else { Text("—").foregroundStyle(Palette.muted) }
    }
}

/// A single grid definition keeps the header and the two device types aligned.
struct GPUColumns: View {
    enum Row {
        case desktopHeader(String)
        case gpu(GPUInfo)
        case workstationHeader
        case instance(MIGInstance, index: Int, parent: GPUInfo)
    }
    let row: Row
    var stale = false
    var expanded: Bool?
    var samples: [Double] = []
    @Environment(\.monitorLayout) private var layout

    private var workstation: Bool {
        switch row {
        case .workstationHeader, .instance: true
        default: false
        }
    }

    private var widths: (usage: CGFloat, memory: CGFloat, last: CGFloat) {
        if layout.narrow { return workstation ? (40, 75, 59) : (40, 100, 39) }
        if layout.compact { return workstation ? (43, 84, 65) : (43, 105, 48) }
        return workstation ? (50, 95, 72) : (50, 114, 52)
    }

    var body: some View {
        let header = expanded == nil
        HStack(spacing: layout.gap) {
            Group {
                name.frame(maxWidth: .infinity, alignment: .leading)
                usage.frame(width: widths.usage, alignment: .trailing)
                memory.frame(width: widths.memory, alignment: .trailing)
                last.frame(width: widths.last, alignment: .trailing)
            }
            .offset(y: layout.narrow ? -1 : header ? -1.5 : -2)
            DisclosureArrow(expanded: expanded == true)
                .frame(width: 13).opacity(header ? 0 : 1)
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .font(.system(size: header ? layout.captionSize : layout.readingSize, weight: .regular))
        .foregroundStyle(header ? Palette.quiet : stale ? Palette.muted : Palette.text)
        .frame(minHeight: header ? 25 : 38)
    }

    @ViewBuilder private var name: some View {
        switch row {
        case .desktopHeader(let model):
            Text(gpuModel(model)).truncationMode(.middle).help(model)
        case .workstationHeader:
            Text("인스턴스")
        case .gpu(let gpu):
            label("GPU \(gpu.index)").help(gpu.name)
        case .instance(let instance, let index, let parent):
            label("MIG \(instance.index ?? index)").help("GPU \(parent.index) · \(instance.uuid)")
        }
    }

    private func label(_ text: String) -> some View {
        ViewThatFits(in: .horizontal) {
            if layout.showHistory && !layout.narrow && !stale && samples.count >= 2 {
                HStack(spacing: 0) {
                    Text(text).fixedSize()
                    Spacer(minLength: layout.compact ? 4 : 7)
                    UtilizationTrace(samples: samples).offset(y: 2)
                }
            }
            Text(text)
        }
    }

    @ViewBuilder private var usage: some View {
        switch row {
        case .gpu(let gpu):
            let sm = gpu.utilizationPercent == nil && gpu.smUtilizationPercent != nil
            percent(gpu.utilizationPercent ?? gpu.smUtilizationPercent, sm: sm)
                .help(sm ? "물리 GPU의 연산 코어(SM) 사용률" : "GPU 사용률")
        case .instance(let instance, _, _): percent(instance.utilizationPercent)
        default: Text("사용률")
        }
    }

    private func percent(_ value: Double?, sm: Bool = false) -> some View {
        let color = layout.usage(value, stale: stale)
        return VStack(alignment: .trailing, spacing: 0) {
            if sm { Text("SM").font(.system(size: 10)).foregroundStyle(Palette.quiet) }
            Text(Metric.percent(value)).fontWeight(.semibold).foregroundStyle(color)
                .underline(layout.differentiate && color == Palette.red)
        }
    }

    @ViewBuilder private var memory: some View {
        switch row {
        case .gpu(let gpu):
            MemoryReading(used: gpu.memoryUsedBytes, total: gpu.memoryTotalBytes, free: gpu.memoryFreeBytes, stale: stale)
        case .instance(let instance, _, _):
            if let bytes = instance.memoryFreeBytes, bytes >= 0 {
                let unit = Text(" GiB").font(.system(size: layout.captionSize)).foregroundStyle(Palette.quiet)
                Text("\(Metric.gib(bytes))\(unit)")
            } else { Text("—").foregroundStyle(Palette.muted) }
        default: Text(workstation ? "VRAM 여유" : "VRAM 사용")
        }
    }

    @ViewBuilder private var last: some View {
        switch row {
        case .gpu(let gpu):
            let color = Palette.temperature(gpu.temperatureC, stale: stale)
            Text(Metric.temperature(gpu.temperatureC)).foregroundStyle(color)
                .fontWeight(color == Palette.red ? .semibold : .regular)
                .underline(layout.differentiate && color == Palette.red).help("온도")
        case .instance(let instance, _, _):
            if instance.assignment == "mine" { Text("내 작업") }
            else if instance.assignment == "allocated" { Text("할당됨") }
            else { Text("확인 불가").font(.system(size: layout.captionSize)).foregroundStyle(Palette.quiet) }
        default: Text(workstation ? "할당" : "온도")
        }
    }
}

struct GPUCard: View {
    let gpu: GPUInfo
    let alias: String
    let bootID: String?
    let stale: Bool
    let expanded: Bool
    let samples: [Double]
    @ObservedObject var watches: ProcessWatchService
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            GPUColumns(row: .gpu(gpu), stale: stale, expanded: expanded, samples: samples)
                .padding(.horizontal, 9)
        }
        .buttonStyle(RowButtonStyle(radius: 10)).padding(.horizontal, -9)
        .accessibilityLabel(description)
        .accessibilityHint(expanded ? "프로세스 접기" : "프로세스 펼치기")
        if expanded {
            VStack(alignment: .leading, spacing: 0) {
                if let processes = gpu.processes {
                    if processes.isEmpty && gpu.processesPartial != true { message("실행 중인 연산 프로세스 없음") }
                    ForEach(processes) { process in
                        processRow(process)
                    }
                    if gpu.processesPartial == true { message("일부 표시 · 일부 프로세스 확인 불가") }
                } else {
                    message("프로세스 확인 불가")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).detailRule()
        }
    }

    private var description: String {
        let percent = Metric.ratio(gpu.memoryUsedBytes, gpu.memoryTotalBytes)
        let metric = gpu.utilizationPercent == nil && gpu.smUtilizationPercent != nil ? "SM 사용률" : "사용률"
        let reading = Metric.percent(gpu.utilizationPercent ?? gpu.smUtilizationPercent)
        return "\(stale ? "이전 값, " : "")\(gpu.name) GPU \(gpu.index), \(metric) \(reading), "
            + "VRAM 사용 \(Metric.percent(percent)), 온도 \(Metric.temperature(gpu.temperatureC))"
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Palette.quiet).frame(minHeight: 32)
    }

    private func processRow(_ process: GPUProcess) -> some View {
        let key = ProcessKey(alias: alias, bootID: bootID ?? "", pid: process.pid, starttime: process.starttime)
        let status = watches.status(for: key)
        return HStack(spacing: 9) {
            HStack(spacing: 0) {
                if let parent = process.parentName {
                    Text(parent).foregroundStyle(Palette.muted).truncationMode(.middle)
                    Text(" → ").foregroundStyle(Palette.muted).fixedSize()
                }
                Text(process.name).foregroundStyle(stale ? Palette.muted : Palette.text)
                    .font(.system(size: 12, design: .monospaced))
                    .truncationMode(.middle)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            .help((process.parentName.map { $0 + " → " } ?? "") + "\(process.name) · PID \(process.pid)")
            Text(Metric.elapsed(process.elapsedSeconds)).foregroundStyle(Palette.muted).fixedSize()
            WatchButton(status: status, name: process.name) {
                Task { await watches.toggle(key, gpuIndex: gpu.index, name: process.name) }
            }
            .disabled(status == nil && (stale || UUID(uuidString: key.bootID) == nil))
        }.font(.system(size: 12)).frame(minHeight: 32)
    }
}

struct WatchButton: View {
    let status: WatchStatus?
    let name: String
    let action: () -> Void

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
            HStack(spacing: 4) {
                MonitorIcon(on ? "bell-ring" : "bell", size: 16)
                if status == .pending || status == .requesting {
                    Text(title).font(.system(size: 11))
                }
            }
            .foregroundStyle(on ? Palette.ink : Palette.muted)
            .padding(.horizontal, 7).frame(minWidth: 30, minHeight: 30)
            .background(on ? Palette.highlight : .clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .fixedSize().buttonStyle(RowButtonStyle())
        .help(name + " · " + title + (status == nil ? " 켜기" : " · 해제"))
        .accessibilityLabel("\(name) \(title)").accessibilityHint(status == nil ? "감시 시작" : "감시 해제")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
