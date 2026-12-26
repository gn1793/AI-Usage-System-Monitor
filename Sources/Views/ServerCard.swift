import SwiftUI

struct HostExpansion {
    var expanded: Bool
    var details = false
    var workstation: Set<WorkstationDetail> = []
    // nil means that this host has not received its first active GPU yet.
    var gpuIDs: Set<String>?

    init(first: Bool) {
        expanded = first
        gpuIDs = first ? nil : []
    }

    mutating func toggleGPU(_ id: String) {
        var ids = gpuIDs ?? []
        if !ids.insert(id).inserted { ids.remove(id) }
        gpuIDs = ids
    }
}

struct ServerCard: View {
    @EnvironmentObject private var monitor: MonitorCoordinator
    @Environment(\.monitorLayout) private var layout
    @State private var history = UtilizationHistory()
    @ObservedObject var record: HostMonitor
    @ObservedObject var watches: ProcessWatchService
    @Binding var expansion: HostExpansion
    let surfaceVisible: Bool
    private var state: ServerViewState { record.state }
    private var desktop: Bool { record.kind == .desktop }
    private var initialGPU: String? {
        guard desktop, expansion.gpuIDs == nil, let gpus = state.snapshot?.gpus else { return nil }
        let computing = gpus.first { $0.processes?.isEmpty == false }
        return (computing ?? gpus.first { ($0.utilizationPercent ?? -1) > 0 })?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let error = state.error { message(error, failure: state.connection == .failed) }
            if let error = state.gpuError {
                switch error {
                case "MissingPynvml": message("GPU를 보려면 SSH 서버에 nvidia-ml-py를 설치하세요.")
                case "NVMLError_LibraryNotFound", "NVMLError_DriverNotLoaded":
                    message("SSH 서버의 NVIDIA 드라이버와 NVML을 확인하세요.")
                default: message("GPU · " + error)
                }
            }
            if expansion.expanded {
                if let snapshot = state.snapshot {
                    if state.isStale, let date = state.receivedAt {
                        message("이전 값 · " + date.formatted(date: .abbreviated, time: .standard))
                    }
                    if expansion.details { SystemDetails(snapshot: snapshot, stale: state.isStale) }
                    if desktop {
                        desktopBody(snapshot)
                    } else {
                        WorkstationBody(snapshot: snapshot, stale: state.isStale,
                                        history: history, expanded: $expansion.workstation)
                    }
                    if snapshot.partial == true { message("일부 표시") }
                } else if state.error == nil {
                    message(state.connection == .connecting ? "첫 표본 대기 중…" : "수신한 표본 없음")
                }
                if desktop { detachedWatches }
                Color.clear.frame(height: 12)
            }
        }
        .onReceive(record.$state) { reading in
            history = .current(for: record, reading: reading, interval: monitor.effectiveInterval)
        }
        .onChange(of: initialGPU, initial: true) { _, id in
            if let id, expansion.gpuIDs == nil { expansion.gpuIDs = [id] }
        }
        .task(id: surfaceVisible && expansion.expanded && !desktop) {
            guard surfaceVisible, expansion.expanded, !desktop else { return }
            // Keep an open queue current independently of 1s hardware sampling.
            while !Task.isCancelled {
                monitor.requestSlurm(record.id)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            hostButton

            if let snapshot = state.snapshot {
                if desktop && !state.isStale {
                    stat("CPU", snapshot.cpu.usagePercent)
                    stat("RAM", Metric.ratio(snapshot.ram?.usedBytes, snapshot.ram?.totalBytes))
                        .padding(.trailing, -layout.summaryGap / 2)
                } else if !desktop && expansion.expanded && snapshot.gpus.count == 1, let gpu = snapshot.gpus.first {
                    PhysicalGPUButton(gpu: gpu, stale: state.isStale, multiple: false, expanded: $expansion.workstation)
                }
            }
        }
        .buttonStyle(RowButtonStyle(radius: 10)).font(.system(size: layout.summarySize))
        .frame(minHeight: 54)
    }

    private var hostButton: some View {
        let tooltip = record.id + " · " + connection + (state.error.map { "\n" + $0 } ?? "")
        let status = connection + (expansion.expanded ? ", 펼쳐짐" : ", 접힘")
        return Button(action: toggleHost) {
            HStack(spacing: layout.narrow ? 3 : 7) {
                Text(record.id).font(.system(size: layout.narrow ? 13.5 : 14.5, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).offset(y: -1)
                DisclosureArrow(expanded: expansion.expanded)
                Spacer(minLength: 0)
                if state.isStale {
                    Text(connection).foregroundStyle(statusColor).fixedSize()
                } else if let snapshot = state.snapshot, !expansion.expanded {
                    if desktop { temperatureWarning(snapshot) }
                    else { WorkstationSummary(snapshot: snapshot) }
                }
            }
            .padding(.horizontal, 9).frame(minHeight: 54)
        }
        .padding(.leading, -9)
        .help(tooltip)
        .accessibilityElement(children: .combine)
        .accessibilityValue(status)
        .accessibilityHint(expansion.expanded ? "장비 접기" : "장비 펼치기")
    }

    @ViewBuilder private func temperatureWarning(_ snapshot: ServerSnapshot) -> some View {
        if let hottest = snapshot.gpus.compactMap(\.temperatureC).filter({ Palette.temperature($0) == Palette.red }).max() {
            HStack(spacing: 5) {
                if !layout.compact { MonitorGlyph.thermometer.icon(size: 13) }
                Text(Metric.temperature(hottest)).font(.system(size: layout.narrow ? 11.5 : 12.5, weight: .semibold))
            }
            .foregroundStyle(Palette.red).fixedSize().offset(x: layout.compact ? 0 : 3, y: -1.5)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("최고 GPU 온도 " + Metric.temperature(hottest))
            .help("최고 GPU 온도 " + Metric.temperature(hottest))
        }
    }

    private func toggleHost() { expansion.expanded.toggle() }

    private var connection: String {
        switch state.connection {
        case .connected: "연결됨"
        case .failed: "연결 실패"
        case .stale: "오래된 값"
        case .disconnected: "연결 끊김"
        case .connecting: state.snapshot == nil ? "연결 중" : "재연결 중 · 이전 값"
        }
    }

    private var statusColor: Color {
        switch state.connection {
        case .connected: Palette.bar
        case .failed: Palette.red
        case .connecting: state.snapshot == nil ? Palette.orange : Palette.muted
        default: Palette.muted
        }
    }

    private func stat(_ label: String, _ value: Double?) -> some View {
        let color = layout.usage(value, stale: false, summary: true)
        return Button {
            if expansion.expanded { expansion.details.toggle() }
            else { expansion.expanded = true; expansion.details = true }
        } label: {
            HStack(spacing: layout.compact ? 3 : 5) {
                Text(label).foregroundStyle(Palette.quiet)
                Text(Metric.percent(value)).font(.system(size: layout.narrow ? 11.5 : 12.5, weight: .semibold))
                    .foregroundStyle(color).underline(layout.differentiate && color == Palette.red)
            }.offset(y: -1).padding(.horizontal, layout.summaryGap / 2).frame(minHeight: 36).fixedSize()
        }
        .help("CPU 코어 · 온도 · RAM 상세")
        .accessibilityLabel(record.id + " " + label).accessibilityValue(Metric.percent(value))
        .accessibilityHint(expansion.expanded && expansion.details ? "CPU와 RAM 상세 접기" : "CPU와 RAM 상세 보기")
    }

    private func message(_ text: String, failure: Bool = false) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(failure ? Palette.red : Palette.muted)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .padding(.vertical, 6)
    }

    @ViewBuilder private func desktopBody(_ snapshot: ServerSnapshot) -> some View {
        if snapshot.gpus.isEmpty && state.gpuError == nil {
            message(state.gpuBackend == "nvml" ? "감지된 NVIDIA GPU 없음" : "GPU 확인 불가")
        }
        ForEach(Array(snapshot.gpus.enumerated()), id: \.element.id) { offset, gpu in
            if offset == 0 || snapshot.gpus[offset - 1].name != gpu.name {
                GPUColumns(row: .desktopHeader(gpu.name))
            }
            GPUCard(gpu: gpu, alias: record.id, bootID: snapshot.bootID,
                    stale: state.isStale, expanded: expansion.gpuIDs?.contains(gpu.id) ?? (gpu.id == initialGPU),
                    samples: history.values(for: gpu), watches: watches) { expansion.toggleGPU(gpu.id) }
        }
    }

    // Keep an explicit way to cancel when GPU membership ends before the OS process.
    @ViewBuilder private var detachedWatches: some View {
        let snapshot = state.snapshot
        ForEach(watches.entries(for: record.id)) { watch in
            let key = watch.id
            if snapshot?.bootID != key.bootID || snapshot?.gpus.contains(where: { gpu in
                gpu.processes?.contains { $0.pid == key.pid && $0.starttime == key.starttime } == true
            }) != true {
                HStack(spacing: 8) {
                    Text("GPU \(watch.gpuIndex)").foregroundStyle(Palette.muted)
                    Text(watch.name).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    WatchButton(status: watch.status, name: watch.name) { watches.cancel(key) }
                }.font(.system(size: 12)).help("PID \(key.pid)").frame(minHeight: 32).detailRule()
            }
        }
    }
}

struct SystemDetails: View {
    @Environment(\.monitorLayout) private var layout
    let snapshot: ServerSnapshot
    let stale: Bool
    var body: some View {
        let cpu = snapshot.cpu
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(cpu.model).lineLimit(1).truncationMode(.middle).help(cpu.model)
                Spacer()
                Text(Metric.percent(cpu.usagePercent)).foregroundStyle(layout.usage(cpu.usagePercent, stale: stale))
                Text(Metric.temperature(cpu.temperatureC))
            }
            GaugeBar(percent: cpu.usagePercent, color: layout.usage(cpu.usagePercent, stale: stale))
            if !cpu.logicalCoreUsage.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], spacing: 6) {
                    ForEach(Array(cpu.logicalCoreUsage.enumerated()), id: \.offset) { index, value in
                        HStack(spacing: 4) {
                            Text("C\(index)").foregroundStyle(Palette.muted)
                            Text(Metric.percent(value)).foregroundStyle(layout.usage(value, stale: stale))
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
            if let ram = snapshot.ram, let percent = Metric.ratio(ram.usedBytes, ram.totalBytes) {
                HStack {
                    Text("RAM \(Metric.gib(ram.usedBytes)) / \(Metric.gib(ram.totalBytes)) GiB")
                    Spacer()
                    if Metric.ratio(ram.availableBytes, ram.totalBytes) != nil {
                        Text("여유 \(Metric.gib(ram.availableBytes)) GiB")
                    }
                }
                GaugeBar(percent: percent, color: layout.usage(percent, stale: stale))
            } else { Text("RAM 확인 불가") }
        }.font(.system(size: 11.5)).foregroundStyle(stale ? Palette.muted : Palette.text)
            .padding(10).background(Palette.subtle, in: RoundedRectangle(cornerRadius: 9))
            .padding(.bottom, 8)
    }
}
