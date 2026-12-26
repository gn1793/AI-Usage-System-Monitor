import SwiftUI

struct HostExpansion {
    var expanded: Bool
    var details = false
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
            if expansion.expanded {
                Palette.line.frame(height: 1).padding(.horizontal, 14)
                if let error = state.error { message(error, failure: state.connection == .failed) }
                if let error = state.gpuError {
                    switch error {
                    case "MissingPynvml": message("GPU를 보려면 SSH 서버에 nvidia-ml-py를 설치하세요.")
                    case "NVMLError_LibraryNotFound", "NVMLError_DriverNotLoaded":
                        message("SSH 서버의 NVIDIA 드라이버와 NVML을 확인하세요.")
                    default: message("GPU · " + error)
                    }
                }
                if let snapshot = state.snapshot {
                    if state.isStale, let date = state.receivedAt {
                        message("이전 값 · " + date.formatted(date: .abbreviated, time: .standard))
                    }
                    if expansion.details { SystemDetails(snapshot: snapshot, stale: state.isStale) }
                    if desktop {
                        desktopBody(snapshot)
                    } else {
                        WorkstationBody(snapshot: snapshot, stale: state.isStale)
                    }
                    if snapshot.partial == true { message("일부 표시") }
                } else if state.error == nil {
                    message(state.connection == .connecting ? "첫 표본 대기 중…" : "수신한 표본 없음")
                }
                if desktop { detachedWatches }
                Color.clear.frame(height: 6)
            }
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
            Button(action: toggleHost) {
                HStack(spacing: 9) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(record.id).font(.system(size: 14, weight: .semibold)).tracking(-0.3)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 5)
                }
                .padding(.leading, 15).frame(height: 46)
            }.help(record.id + " · " + connection)
                .accessibilityLabel("\(record.id), \(connection)")
                .accessibilityHint(expansion.expanded ? "접기" : "펼치기")
            if desktop, let snapshot = state.snapshot, !state.isStale {
                Button {
                    if expansion.expanded { expansion.details.toggle() }
                    else { expansion.expanded = true; expansion.details = true }
                } label: {
                    HStack(spacing: 12) {
                        stat("CPU", snapshot.cpu.usagePercent)
                        stat("RAM", Metric.ratio(snapshot.ram?.usedBytes, snapshot.ram?.totalBytes))
                    }.frame(height: 46)
                }.help("CPU 코어 · 온도 · RAM 상세").accessibilityHint("CPU와 RAM 상세 보기")
            }
            Button(action: toggleHost) {
                HStack(spacing: 0) {
                    if state.isStale {
                        Text(connection).foregroundStyle(statusColor)
                    } else if !desktop, let snapshot = state.snapshot {
                        WorkstationSummary(snapshot: snapshot)
                    }
                    DisclosureArrow(expanded: expansion.expanded)
                        .padding(.leading, 14).padding(.trailing, 13)
                }.frame(height: 46)
            }.accessibilityHint(expansion.expanded ? "장비 접기" : "장비 펼치기")
        }.buttonStyle(RowButtonStyle()).font(.system(size: 12))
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
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Palette.muted)
            Text(Metric.percent(value)).fontWeight(.semibold).foregroundStyle(Palette.utilization(value))
        }.fixedSize().accessibilityElement(children: .combine)
    }

    private func message(_ text: String, failure: Bool = false) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(failure ? Palette.red : Palette.muted)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .padding(.horizontal, 15).padding(.vertical, 6)
    }

    @ViewBuilder private func desktopBody(_ snapshot: ServerSnapshot) -> some View {
        if snapshot.gpus.isEmpty && state.gpuError == nil {
            message(state.gpuBackend == "nvml" ? "감지된 NVIDIA GPU 없음" : "GPU 확인 불가")
        }
        ForEach(Array(snapshot.gpus.enumerated()), id: \.element.id) { offset, gpu in
            if offset == 0 || snapshot.gpus[offset - 1].name != gpu.name {
                GPUColumns(model: gpu.name)
            }
            GPUCard(gpu: gpu, alias: record.id, bootID: snapshot.bootID,
                    stale: state.isStale, expanded: expansion.gpuIDs?.contains(gpu.id) ?? (gpu.id == initialGPU),
                    watches: watches) { expansion.toggleGPU(gpu.id) }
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
                }.font(.system(size: 12)).help("PID \(key.pid)").processBackground()
            }
        }
    }
}

struct SystemDetails: View {
    let snapshot: ServerSnapshot
    let stale: Bool
    var body: some View {
        let cpu = snapshot.cpu
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(cpu.model).lineLimit(1).truncationMode(.middle).help(cpu.model)
                Spacer()
                Text(Metric.percent(cpu.usagePercent)).foregroundStyle(Palette.utilization(cpu.usagePercent, stale: stale))
                Text(Metric.temperature(cpu.temperatureC))
            }
            GaugeBar(percent: cpu.usagePercent, color: Palette.utilization(cpu.usagePercent, stale: stale))
            if !cpu.logicalCoreUsage.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], spacing: 6) {
                    ForEach(Array(cpu.logicalCoreUsage.enumerated()), id: \.offset) { index, value in
                        HStack(spacing: 4) {
                            Text("C\(index)").foregroundStyle(Palette.muted)
                            Text(Metric.percent(value)).foregroundStyle(Palette.utilization(value, stale: stale))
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
                GaugeBar(percent: percent, color: Palette.utilization(percent, stale: stale))
            } else { Text("RAM 확인 불가") }
        }.font(.system(size: 11.5)).foregroundStyle(stale ? Palette.muted : Palette.text)
            .padding(10).background(Palette.subtle, in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 12).padding(.top, 8)
    }
}
