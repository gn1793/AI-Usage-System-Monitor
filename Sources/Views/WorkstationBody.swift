import SwiftUI

enum WorkstationDetail: Hashable {
    case physical(String)
    case instance(parent: String, uuid: String)
    case slurm
}

private extension Set where Element == WorkstationDetail {
    mutating func toggle(_ detail: WorkstationDetail) {
        if !insert(detail).inserted { remove(detail) }
    }
}

struct WorkstationSummary: View {
    let snapshot: ServerSnapshot

    var body: some View {
        let count = snapshot.gpus.reduce(0) { $0 + ($1.mig?.count ?? 0) }
        HStack(spacing: 10) {
            if let info = snapshot.slurm, ["ok", "stale"].contains(info.status),
               let running = info.running, let pending = info.pending {
                let previous = info.status == "stale"
                if previous { Text("이전 값") }
                Text("실행 \(Text(String(running)).foregroundStyle(previous ? Palette.muted : Palette.text))")
                Text("대기 \(Text(String(pending)).foregroundStyle(previous ? Palette.muted : Palette.text))")
            } else if count > 0 {
                if snapshot.gpus.count == 1, let gpu = snapshot.gpus.first {
                    Text(gpuModel(gpu.name) + " · MIG \(count)개").truncationMode(.middle).help(gpu.name)
                } else { Text("MIG \(count)개") }
            } else if snapshot.slurm?.status == "unavailable" {
                Text("작업 확인 불가")
            } else if snapshot.slurm?.status == "unsupported" {
                Text("Slurm 미지원")
            } else {
                Text("실행 —   대기 —")
            }
        }.foregroundStyle(Palette.quiet).lineLimit(1).layoutPriority(1)
    }
}

struct PhysicalGPUButton: View {
    let gpu: GPUInfo
    let stale: Bool
    let multiple: Bool
    @Binding var expanded: Set<WorkstationDetail>
    @Environment(\.monitorLayout) private var layout

    private var open: Bool { expanded.contains(.physical(gpu.id)) }
    private var sm: Bool { gpu.utilizationPercent == nil && gpu.smUtilizationPercent != nil }
    private var estimated: Bool {
        gpu.utilizationPercent == nil && !sm && gpu.migWeightedUtilizationPercent != nil
    }
    private var percent: Double? {
        gpu.utilizationPercent ?? gpu.smUtilizationPercent ?? gpu.migWeightedUtilizationPercent
    }
    private var metric: String { estimated ? "MIG 추정" : sm ? "SM" : "GPU" }
    private var metricDescription: String {
        if estimated { return "MIG 연산 슬라이스 수로 가중한 GPU 사용률 추정치" }
        return sm ? "연산 코어(SM) 사용률" : "GPU 사용률"
    }

    private var modelLabel: some View {
        let model = gpuModel(gpu.name)
        let prefix = multiple ? "GPU \(gpu.index) · " : ""
        // Keep the model number legible when the memory or board suffix won't fit.
        let base = model.prefix { $0 != "-" && $0 != " " }
        return ViewThatFits(in: .horizontal) {
            Text(prefix + model).fixedSize()
            if base.contains(where: \.isNumber) {
                Text(prefix + base).fixedSize()
            }
            Text(prefix + model).truncationMode(.tail).minimumScaleFactor(0.85)
        }
        .frame(minWidth: layout.narrow ? 31 : 33, maxWidth: multiple ? .infinity : nil,
               alignment: multiple ? .leading : .trailing)
    }

    var body: some View {
        let tempColor = Palette.temperature(gpu.temperatureC, stale: stale)
        let color = layout.usage(percent, stale: stale, summary: true)
        Button { expanded.toggle(.physical(gpu.id)) } label: {
            HStack(spacing: layout.compact ? 2 : 5) {
                HStack(spacing: layout.narrow ? 6 : layout.compact ? 8 : 12) {
                    modelLabel
                    HStack(spacing: layout.compact ? 3 : 5) {
                        Text(metric)
                        Text(Metric.percent(percent)).font(.system(size: layout.narrow ? 11.5 : 12.5, weight: .semibold))
                            .foregroundStyle(color).underline(layout.differentiate && color == Palette.red)
                    }.fixedSize()
                    Text(Metric.temperature(gpu.temperatureC))
                        .foregroundStyle(tempColor == Palette.text ? Palette.quiet : tempColor)
                        .fontWeight(tempColor == Palette.red ? .semibold : .regular)
                        .underline(layout.differentiate && tempColor == Palette.red).fixedSize()
                }
                .offset(y: -1)
                DisclosureArrow(expanded: open, size: 12)
            }
            .font(.system(size: layout.summarySize)).foregroundStyle(Palette.quiet).lineLimit(1)
            .frame(minHeight: 36).padding(.horizontal, 9)
        }
        .buttonStyle(RowButtonStyle(selected: open))
        .padding(.trailing, -9).padding(.leading, multiple ? -9 : 0)
        .help("GPU \(gpu.index) · \(gpu.name) · \(metricDescription) · 물리 GPU 온도")
        .accessibilityLabel("물리 GPU \(gpu.index), \(gpu.name)")
        .accessibilityValue("\(metricDescription) \(Metric.percent(percent)), 온도 \(Metric.temperature(gpu.temperatureC))")
        .accessibilityHint(open ? "메모리 정보 접기" : "메모리 정보 펼치기")
    }
}

struct WorkstationBody: View {
    let snapshot: ServerSnapshot
    let stale: Bool
    let history: UtilizationHistory
    @Binding var expanded: Set<WorkstationDetail>
    @Environment(\.monitorLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if snapshot.gpus.isEmpty { message("GPU · MIG 확인 불가") }
            ForEach(snapshot.gpus) { gpu in
                if snapshot.gpus.count > 1 {
                    PhysicalGPUButton(gpu: gpu, stale: stale, multiple: true, expanded: $expanded)
                        .padding(.vertical, 4)
                }
                if expanded.contains(.physical(gpu.id)) { physicalDetails(gpu) }
                let instances = gpu.mig ?? []
                if !instances.isEmpty { GPUColumns(row: .workstationHeader) }
                ForEach(Array(instances.enumerated()), id: \.element.uuid) { index, instance in
                    migRow(instance, index: index, parent: gpu)
                }
                if gpu.migStatus == "unsupported" { message("MIG 미지원") }
                else if gpu.migStatus == "partial" { message("MIG 일부 표시") }
                else if gpu.migStatus == "unavailable" || gpu.mig == nil { message("MIG 확인 불가") }
                else if instances.isEmpty { message("MIG 인스턴스 없음") }
            }
            slurm
            if !snapshot.gpus.contains(where: { $0.mig?.isEmpty == false }),
               ["unsupported", "unavailable"].contains(snapshot.slurm?.status) {
                SystemDetails(snapshot: snapshot, stale: stale)
            }
        }.foregroundStyle(stale ? Palette.muted : Palette.text)
    }

    private func physicalDetails(_ gpu: GPUInfo) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text("GPU \(gpu.index) · " + gpuModel(gpu.name)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Palette.muted).help(gpu.name)
                Spacer(minLength: 0)
                Text("VRAM")
                MemoryReading(used: gpu.memoryUsedBytes, total: gpu.memoryTotalBytes, free: gpu.memoryFreeBytes, stale: stale)
            }.frame(minHeight: 26)
            HStack {
                Text("VRAM 여유").foregroundStyle(Palette.muted)
                Spacer()
                if let free = gpu.memoryFreeBytes, free >= 0 {
                    Text(Metric.gib(free) + " GiB")
                } else { Text("—") }
            }.frame(minHeight: 26)
            if let estimate = gpu.migWeightedUtilizationPercent {
                detail("MIG 가중 사용률 추정") { Text(Metric.percent(estimate)) }
                    .help("각 인스턴스의 사용률을 연산 슬라이스 수에 따라 가중한 값입니다.")
            }
        }
        .font(.system(size: 12))
        .padding(.vertical, 7).padding(.horizontal, 10)
        .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 9))
        .padding(.bottom, 8)
    }

    @ViewBuilder private func migRow(_ instance: MIGInstance, index: Int, parent: GPUInfo) -> some View {
        let key = WorkstationDetail.instance(parent: parent.id, uuid: instance.uuid)
        let open = expanded.contains(key)
        let assignment = instance.assignment == "mine" ? "내 작업" :
            instance.assignment == "allocated" ? "할당됨" : "할당 확인 불가"
        let free = instance.memoryFreeBytes.flatMap { $0 >= 0 ? Metric.gib($0) + " GiB" : nil }
        Button { expanded.toggle(key) } label: {
            GPUColumns(row: .instance(instance, index: index, parent: parent), stale: stale,
                       expanded: open, samples: history.values(for: parent, instance: instance))
                .padding(.horizontal, 9)
        }
        .buttonStyle(RowButtonStyle(radius: 10)).padding(.horizontal, -9)
        .help("GPU \(parent.index) · \(instance.uuid)")
        .accessibilityLabel("GPU \(parent.index), MIG \(instance.index ?? index)")
        .accessibilityValue("사용률 \(Metric.percent(instance.utilizationPercent)), VRAM 여유 \(free ?? "—"), \(assignment)")
        .accessibilityHint((open ? "상세 정보 접기" : "상세 정보 펼치기") + ", " + instance.uuid)
        if open {
            VStack(spacing: 0) {
                detail("프로필") { Text(instance.profile ?? "—").help(instance.uuid) }
                detail("VRAM 사용") {
                    MemoryReading(used: instance.memoryUsedBytes, total: instance.memoryTotalBytes,
                                  free: instance.memoryFreeBytes, stale: stale, detail: true)
                }
                detail("할당 상태") { Text(assignment) }
                if instance.utilizationSource == "dcgm" {
                    detail("사용률 출처") { Text("DCGM · GR 엔진 활성률") }
                } else if instance.utilizationSource == "gpm" {
                    detail("사용률 출처") { Text("NVML GPM · 연산 활성률") }
                } else if instance.utilizationPercent == nil {
                    detail("사용률") { Text("인스턴스 측정값 없음") }
                }
                if let temperature = instance.temperatureC {
                    detail("인스턴스 온도") {
                        Text(Metric.temperature(temperature)).foregroundStyle(Palette.temperature(temperature, stale: stale))
                    }
                }
            }.detailRule()
        }
    }

    private func detail<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 10) {
            Text(label)
            Spacer(minLength: 0)
            value()
        }
        .font(.system(size: 12)).foregroundStyle(Palette.muted)
        .frame(minHeight: 27).accessibilityElement(children: .combine)
    }

    private var followsDetail: Bool {
        guard let gpu = snapshot.gpus.last, gpu.migStatus == "ok", let instance = gpu.mig?.last else { return false }
        return expanded.contains(.instance(parent: gpu.id, uuid: instance.uuid))
    }

    @ViewBuilder private var slurm: some View {
        let info = snapshot.slurm
        let previous = stale || info?.status != "ok"
        let updated = info?.updatedAt.flatMap { time in
            time.isFinite ? "갱신 " + Date(timeIntervalSince1970: time).formatted(date: .omitted, time: .standard) : nil
        }
        let canExpand = info?.jobs?.isEmpty == false || (previous && updated != nil)
            || (info?.partial != true && (info?.status == "ok" || info?.status == "stale"))
        let open = canExpand && expanded.contains(.slurm)
        let summary = HStack(spacing: layout.narrow ? 4 : 7) {
            if !layout.narrow { MonitorGlyph.layers.icon(size: 16) }
            Text("Slurm 작업").font(.system(size: layout.narrow ? 12 : 12.5, weight: .regular))
                .offset(y: -1.5)
            Spacer(minLength: 0)
            HStack(spacing: layout.summaryGap) {
                if info?.status == "unsupported" { Text("Slurm 미지원") }
                else if info?.status == "unavailable" { Text("Slurm 확인 불가") }
                else if info == nil || info?.status == "loading" { Text("Slurm 조회 중…") }
                else if let info {
                    if info.status == "stale" { Text("이전 값") }
                    else if info.status != "ok" { Text(info.status) }
                    count("실행", info.running, previous ? Palette.muted : layout.colorNormal ? Palette.summary : Palette.text)
                    count("대기", info.pending, previous ? Palette.muted : (info.pending ?? 0) > 0 ? Palette.orange : Palette.text)
                }
            }
            .font(.system(size: layout.summarySize)).foregroundStyle(Palette.quiet)
            .padding(.trailing, layout.narrow ? 0 : 8)
            if canExpand { DisclosureArrow(expanded: open).frame(width: 13) }
        }
        .frame(minHeight: 38).padding(.horizontal, 9)
        Group {
            if canExpand {
                Button { expanded.toggle(.slurm) } label: { summary }
                    .buttonStyle(RowButtonStyle(radius: 10))
                    .accessibilityValue(updated ?? "")
                    .accessibilityHint(open ? "전체 Slurm 작업 접기" : "전체 Slurm 작업 펼치기")
            } else {
                summary.accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, -9).padding(.top, followsDetail ? 0 : 5)
        .help("전체 Slurm 작업" + (updated.map { " · " + $0 } ?? ""))
        if info?.partial == true { message("Slurm 일부 표시") }
        if open {
            VStack(alignment: .leading, spacing: 0) {
                if let updated, previous { message(updated) }
                if let jobs = info?.jobs {
                    if jobs.isEmpty && info?.partial != true && (info?.status == "ok" || info?.status == "stale") {
                        message(previous ? "마지막 조회 시 작업 없음" : "Slurm 작업 없음")
                    }
                    ForEach(jobs) { job in
                        SlurmRow(job: job, previous: previous)
                    }
                } else if info?.status == "ok" || info?.status == "stale" {
                    message("Slurm 확인 불가")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).detailRule()
        }
    }

    private func count(_ label: String, _ value: Int?, _ color: Color) -> some View {
        HStack(spacing: layout.compact ? 3 : 5) {
            Text(label)
            Text(value.map(String.init) ?? "—")
                .font(.system(size: layout.narrow ? 11.5 : 12.5, weight: .semibold))
                .foregroundStyle(value == nil ? Palette.muted : color)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Palette.muted).padding(.vertical, 4)
    }
}

private struct SlurmRow: View {
    let job: SlurmJob
    let previous: Bool
    @Environment(\.monitorLayout) private var layout

    var body: some View {
        let user = job.user ?? "—"
        let running = job.state == "RUNNING"
        let pending = job.state == "PENDING"
        let detail = pending ? job.reason ?? "—" : job.elapsed
        let label = running ? "실행 중" : pending ? "대기 중" : job.state
        let description = "\(user) · \(job.name) · \(detail) · \(label)"
        let identity = HStack(spacing: 4) {
            Text(user)
            Text("·").fixedSize()
            Text(job.name)
        }
        .lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
        let status = Text(label).fontWeight(.medium)
            .foregroundStyle(previous ? Palette.muted : running ? Palette.green : pending ? Palette.orange : Palette.text)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: layout.narrow ? 5 : 9) {
                identity
                Text(detail)
                status
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    identity
                    status.layoutPriority(1)
                }
                Text(detail).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 5)
        }
        .font(.system(size: layout.narrow ? 11.5 : 12)).foregroundStyle(Palette.muted)
        .frame(minHeight: 32).help(description)
        .accessibilityElement(children: .ignore).accessibilityLabel(description).accessibilityAddTraits(.isStaticText)
    }
}
