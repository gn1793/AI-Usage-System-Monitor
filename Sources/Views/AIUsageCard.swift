import AppKit
import SwiftUI

private extension QuotaPeriod {
    var label: String { self == .weekly ? "주간" : "5시간" }
}

private struct QuotaPeriods {
    let primary: QuotaPeriod
    let secondary: QuotaPeriod?

    init(_ kind: ProviderKind, showWeekly: Bool) {
        if kind == .codex && showWeekly {
            primary = .weekly
            secondary = .fiveHours
        } else {
            primary = .fiveHours
            secondary = showWeekly ? .weekly : nil
        }
    }
}

struct AIUsageCard: View {
    @ObservedObject var service: AIQuotaService
    @ObservedObject var preferences: Preferences
    @Environment(\.monitorLayout) private var layout
    enum Row: Equatable { case provider(ProviderKind), api }
    @Binding var expanded: Row?

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: layout.narrow ? 8 : 16) {
                ForEach(ProviderKind.allCases, id: \.self) { kind in
                    if let provider = service.providers.first(where: { $0.name == kind.rawValue }) {
                        ProviderRow(kind: kind, provider: provider,
                                    periods: QuotaPeriods(kind, showWeekly: preferences.showWeekly),
                                    expanded: expanded == .provider(kind)) {
                            expanded = expanded == .provider(kind) ? nil : .provider(kind)
                        }
                    }
                }
            }
            .overlay { Palette.line.frame(width: 1).padding(.vertical, 14).allowsHitTesting(false) }
            .padding(.horizontal, layout.narrow ? 7 : 12)
            if case .provider(let kind) = expanded,
               let provider = service.providers.first(where: { $0.name == kind.rawValue }) {
                ProviderDetails(kind: kind, provider: provider,
                                periods: QuotaPeriods(kind, showWeekly: preferences.showWeekly))
                    .padding(.horizontal, layout.gutter)
            }
        }
        .padding(.top, 13).padding(.bottom, 16)
    }
}

private struct ProviderRow: View {
    @Environment(\.monitorLayout) private var layout
    let kind: ProviderKind
    let provider: ProviderState
    let periods: QuotaPeriods
    let expanded: Bool
    let toggle: () -> Void

    private var title: String { kind == .codex ? "Codex" : "Claude" }
    private var primaryUsage: Double? { provider.window(periods.primary)?.usedPercent }
    private var ringGuide: String {
        periods.secondary == nil ? "5시간 남은 한도" : "바깥 링은 주간, 안쪽 링은 5시간 남은 한도입니다."
    }
    private var status: String? {
        let message: String
        switch provider.status {
        case .connected: return nil
        case .authenticationRequired: message = "로그인"
        case .rateLimited: message = "제한"
        case .unavailable: message = "오류"
        case .waiting: message = "대기"
        }
        return provider.isStale ? "이전 값 · " + message : message
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: layout.narrow ? 8 : layout.compact ? 10 : 14) {
                ring
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(title).font(.system(size: 14, weight: .semibold)).fixedSize()
                        Text("남은 한도").font(.system(size: 11)).foregroundStyle(Palette.quiet)
                    }.frame(height: 19)
                    HStack(alignment: .firstTextBaseline, spacing: layout.narrow ? 4 : 6) {
                        balance(used: primaryUsage, size: layout.narrow ? 18 : 21)
                        Text(periods.primary.label).foregroundStyle(Palette.quiet).layoutPriority(1)
                    }.frame(height: layout.narrow ? 22 : 25)
                    if let secondary = periods.secondary {
                        HStack(alignment: .firstTextBaseline, spacing: layout.narrow ? 4 : 6) {
                            Text(secondary.label).foregroundStyle(Palette.quiet)
                            balance(used: provider.window(secondary)?.usedPercent, size: 12)
                        }.frame(height: 16).offset(y: 1)
                    }
                    if let status {
                        Text(status).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(provider.status == .waiting ? Palette.muted : Palette.orange)
                    }
                }
                .font(.system(size: 11.5))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(y: -2)
            }
            .padding(.leading, layout.narrow ? 5 : layout.compact ? 8 : kind == .codex ? 10 : 16)
            .padding(.vertical, 9)
            .frame(minHeight: periods.secondary != nil ? (layout.narrow ? 79 : 83) : nil)
        }
        .buttonStyle(RowButtonStyle(selected: expanded, radius: 14))
        .help(ringGuide + "\n" + (provider.status == .connected ? "초기화 시간" : provider.detail))
        .accessibilityLabel(kind.rawValue)
        .accessibilityValue(accessibleValue)
        .accessibilityHint(ringGuide + " " + (expanded ? "상세 정보 접기" : "상세 정보 펼치기"))
    }

    private func balance(used: Double?, size: CGFloat) -> some View {
        let color = Palette.quota(used, stale: provider.isStale)
        let warning = color == Palette.red || color == Palette.orange
        let normal = size == 12 || color == Palette.muted ? Palette.muted : Palette.text
        return Text(Metric.remainingQuota(used: used))
            .font(.system(size: size, weight: size == 12 ? .regular : .semibold))
            .foregroundStyle(warning ? color : normal)
            .underline(layout.differentiate && warning)
    }

    private func quotaRing(_ period: QuotaPeriod, inner: Bool = false) -> some View {
        let scale = layout.ring / 56
        let stroke = (inner ? 4 : 4.5) * scale
        let path = Circle().inset(by: (inner ? 9 : 2.5) * scale)
        return ZStack {
            path.stroke(Palette.track, lineWidth: stroke)
            if let used = provider.window(period)?.usedPercent, used < 100 {
                path.trim(from: 0, to: (100 - used) / 100)
                    .stroke(Palette.quota(used, stale: provider.isStale),
                            style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }

    private var ring: some View {
        ZStack {
            if periods.secondary != nil {
                quotaRing(.weekly)
                quotaRing(.fiveHours, inner: true)
            } else {
                quotaRing(.fiveHours)
            }
            if kind == .codex {
                MonitorIcon("square-terminal", size: layout.narrow ? 18 : 22)
            } else {
                let size: CGFloat = layout.narrow ? 24 : 30
                ZStack {
                    MonitorIcon("asterisk", size: size).rotationEffect(.degrees(12))
                    MonitorIcon("asterisk", size: size * 0.94).rotationEffect(.degrees(42))
                }.foregroundStyle(Palette.claude)
            }
        }
        .frame(width: layout.ring, height: layout.ring)
        .accessibilityHidden(true)
    }

    private var accessibleValue: String {
        func description(_ period: QuotaPeriod) -> String {
            let used = provider.window(period)?.usedPercent
            return period.label + " 남은 한도 " + (used == nil ? "확인 불가" : Metric.remainingQuota(used: used))
        }
        var labels = [description(periods.primary)]
        if let secondary = periods.secondary { labels.append(description(secondary)) }
        if let status { labels += [status, provider.detail] }
        return labels.joined(separator: ", ")
    }
}

private struct ProviderDetails: View {
    let kind: ProviderKind
    let provider: ProviderState
    let periods: QuotaPeriods

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        title
                        Spacer(minLength: 0)
                        resets(now: context.date)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        title
                        HStack { resets(now: context.date) }
                    }
                }
            }
            if kind == .claude || provider.status != .connected {
                if let updated = provider.updatedAt {
                    Text((kind == .claude ? "Claude Code · 마지막 변경 " : "마지막 갱신 ") +
                         updated.formatted(date: .abbreviated, time: .shortened))
                }
                if provider.status != .connected {
                    Text(provider.detail).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if kind == .codex && provider.status == .authenticationRequired {
                    Button("로그인 명령 복사") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("codex login", forType: .string)
                    }.buttonStyle(.link)
                }
            }
        }
        .font(.system(size: 12)).foregroundStyle(Palette.muted)
        .frame(maxWidth: .infinity, minHeight: 19, alignment: .leading)
    }

    private var title: some View {
        Text((kind == .codex ? "Codex" : "Claude") + " 초기화까지")
            .foregroundStyle(Palette.text).fixedSize()
    }

    @ViewBuilder private func resets(now: Date) -> some View {
        reset(periods.primary, now: now)
        if let secondary = periods.secondary {
            Spacer(minLength: 0)
            reset(secondary, now: now)
        }
    }

    private func reset(_ period: QuotaPeriod, now: Date) -> some View {
        let date = provider.window(period)?.resetAt
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(period.label)
            Text(QuotaResetFormatter.compact(date, now: now))
                .foregroundStyle(provider.isStale ? Palette.muted : Palette.text)
        }
        .fixedSize().accessibilityElement(children: .combine)
        .help(date.map { QuotaResetFormatter.text($0, now: now) } ?? "초기화 시각 확인 불가")
    }
}

struct GaugeBar: View {
    let percent: Double?
    let color: Color
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            if let percent, (0...100).contains(percent) {
                Capsule().fill(Palette.track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: geometry.size.width * percent / 100)
                    }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
