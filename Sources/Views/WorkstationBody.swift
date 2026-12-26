import SwiftUI

struct WorkstationSummary: View {
    let snapshot: ServerSnapshot

    var body: some View {
        let count = snapshot.gpus.reduce(0) { $0 + ($1.mig?.count ?? 0) }
        HStack(spacing: 12) {
            if let info = snapshot.slurm, ["ok", "stale"].contains(info.status),
               let running = info.running, let pending = info.pending {
                let previous = info.status == "stale"
                if previous { Text("이전 값") }
                Text("실행 \(Text(String(running)).foregroundStyle(previous ? Palette.muted : Palette.text))")
                Text("대기 \(Text(String(pending)).foregroundStyle(previous ? Palette.muted : Palette.text))")
            } else if count > 0 {
                Text("MIG \(Text("\(count)개").foregroundStyle(Palette.text))")
            } else if snapshot.slurm?.status == "unavailable" {
                Text("작업 확인 불가")
            } else if snapshot.slurm?.status == "unsupported" {
                Text("Slurm 미지원")
            } else {
                Text("실행 —   대기 —")
            }
        }.foregroundStyle(Palette.muted).fixedSize()
    }
}

struct WorkstationBody: View {
    let snapshot: ServerSnapshot
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            slurm
            if snapshot.gpus.isEmpty {
                message("GPU · MIG 확인 불가")
            }
            ForEach(snapshot.gpus) { gpu in
                Palette.line.frame(height: 1).padding(.horizontal, 14).padding(.top, 6)
                GPUColumns(model: gpu.name, reserveArrow: false)
                GPUColumns(gpu: gpu, stale: stale)
                let instances = gpu.mig ?? []
                ForEach(Array(instances.enumerated()), id: \.element.uuid) { index, instance in
                    migRow(instance, index: index, parent: gpu)
                }
                if gpu.migStatus == "unsupported" { message("MIG 미지원") }
                else if gpu.migStatus == "partial" { message("MIG 일부 표시") }
                else if gpu.migStatus == "unavailable" || gpu.mig == nil { message("MIG 확인 불가") }
                else if instances.isEmpty { message("MIG 인스턴스 없음") }
            }
            if !snapshot.gpus.contains(where: { $0.mig?.isEmpty == false }),
               ["unsupported", "unavailable"].contains(snapshot.slurm?.status) {
                SystemDetails(snapshot: snapshot, stale: stale)
            }
        }.foregroundStyle(stale ? Palette.muted : Palette.text)
    }

    private func migRow(_ instance: MIGInstance, index: Int, parent: GPUInfo) -> some View {
        let free = instance.memoryFreeBytes.flatMap { $0 >= 0 ? Metric.gib($0) + " GiB" : nil }
        let assignment = instance.assignment == "mine" ? "내 작업" :
            instance.assignment == "allocated" ? "할당됨" : "할당 확인 불가"
        return VStack(spacing: 0) {
            GPUColumns(instance: instance, index: index, parent: parent, stale: stale)
            HStack(spacing: 6) {
                Text(instance.profile ?? "—").help(instance.uuid)
                Spacer(minLength: 0)
                Text("여유 \(free ?? "—")").foregroundStyle(stale ? Palette.muted : Palette.text)
                Spacer(minLength: 0)
                Text(assignment)
            }
            .font(.system(size: 11.5)).foregroundStyle(Palette.muted)
            .lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal, 15).padding(.bottom, 8)
        }
        .background(RoundedRectangle(cornerRadius: 9).fill(Palette.subtle).padding(.horizontal, 6))
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint(instance.uuid)
    }

    @ViewBuilder private var slurm: some View {
        let info = snapshot.slurm
        let previous = stale || info?.status != "ok"
        HStack {
            Text("전체 Slurm 작업").fontWeight(.semibold)
            Spacer()
            if let time = info?.updatedAt, time.isFinite {
                let date = Date(timeIntervalSince1970: time)
                Text("갱신 " + date.formatted(date: .omitted, time: .standard))
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(Palette.muted)
        .padding(.horizontal, 15).padding(.top, 11).padding(.bottom, 4)
        if info?.status == "unsupported" { message("Slurm 미지원") }
        else if info?.status == "unavailable" { message("Slurm 확인 불가") }
        else if info == nil || info?.status == "loading" { message("Slurm 조회 중…") }
        if let jobs = info?.jobs {
            if jobs.isEmpty && info?.partial != true && (info?.status == "ok" || info?.status == "stale") {
                message(previous ? "마지막 조회 시 작업 없음" : "Slurm 작업 없음")
            }
            if !jobs.isEmpty {
                SlurmRow("작업명", "경과 / 대기 사유", "상태", user: "사용자", header: true)
            }
            ForEach(jobs) { job in
                let user = job.user ?? "—"
                let running = job.state == "RUNNING"
                let pending = job.state == "PENDING"
                let detail = pending ? job.reason ?? "—" : job.elapsed
                let label = running ? "실행 중" : pending ? "대기 중" : job.state
                SlurmRow(job.name, detail, label, user: user, color: previous ? Palette.muted :
                         running ? Palette.green : pending ? Palette.orange : Palette.text)
                    .foregroundStyle(previous ? Palette.muted : Palette.text)
                    .help("\(user) · \(job.name) · \(detail) · \(label)")
            }
        }
        if info?.partial == true { message("Slurm 일부 표시") }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Palette.muted)
            .padding(.horizontal, 15).padding(.vertical, 4)
    }
}

private struct SlurmRow: View {
    let name: String
    let detail: String
    let status: String
    let user: String
    let header: Bool
    let color: Color?

    init(_ name: String, _ detail: String, _ status: String, user: String,
         header: Bool = false, color: Color? = nil) {
        self.name = name
        self.detail = detail
        self.status = status
        self.user = user
        self.header = header
        self.color = color
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 30 - 3 * 8)
            HStack(spacing: 8) {
                Text(user).truncationMode(.middle).frame(width: width * 0.21, alignment: .leading)
                Text(name).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Text(detail).frame(width: width * 0.30, alignment: .trailing)
                Text(status).foregroundStyle(color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.foreground))
                    .fontWeight(color == nil ? nil : .medium).frame(width: width * 0.17, alignment: .trailing)
            }
            .font(.system(size: header ? 11.5 : 13, weight: header ? .medium : .regular))
            .foregroundStyle(header ? AnyShapeStyle(Palette.muted) : AnyShapeStyle(.foreground))
            .lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 15)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }.frame(height: header ? 15.5 : 31.5)
            .padding(.vertical, header ? 4 : 0)
            .accessibilityElement(children: .combine)
    }
}
