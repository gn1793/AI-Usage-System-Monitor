import AppKit
import SwiftUI

private extension QuotaPeriod {
    var label: String { self == .weekly ? "주간" : "5시간" }
}

private struct QuotaPeriods {
    let primary: QuotaPeriod
    let secondary: QuotaPeriod?

    init(_ kind: ProviderKind? = nil, showWeekly: Bool) {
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
    enum Row: Equatable { case provider(ProviderKind), antigravity, api }
    @Binding var expanded: Row?

    private var threeAcross: Bool { service.antigravity != nil }

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: threeAcross ? (layout.compact ? 1 : 3) : (layout.narrow ? 4 : 8)) {
                providerButton(.codex)
                divider
                if let state = service.antigravity {
                    let group = state.groups.first { $0.name == "Gemini" } ?? state.groups.first
                    ProviderRow(brand: .antigravity,
                                provider: group ?? ProviderState(name: "Antigravity", detail: state.detail, status: state.status),
                                periods: QuotaPeriods(showWeekly: preferences.showWeekly),
                                threeAcross: true, expanded: expanded == .antigravity) {
                        toggle(.antigravity)
                    }
                    divider
                }
                providerButton(.claude)
            }
            .padding(.horizontal, threeAcross ? (layout.compact ? 4 : 8) : (layout.narrow ? 7 : 12))

            if case .provider(let kind) = expanded,
               let provider = service.providers.first(where: { $0.name == kind.rawValue }) {
                ProviderDetails(kind: kind, provider: provider,
                                periods: QuotaPeriods(kind, showWeekly: preferences.showWeekly))
                    .padding(.horizontal, layout.gutter)
            } else if expanded == .antigravity, let state = service.antigravity {
                AntigravityDetails(state: state, showWeekly: preferences.showWeekly,
                                   refreshing: service.isRefreshingAntigravity)
                    .padding(.horizontal, layout.gutter)
            }
        }
        .padding(.top, 13).padding(.bottom, 16)
    }

    private var divider: some View {
        Palette.line.frame(width: 1).padding(.vertical, 14).allowsHitTesting(false)
    }

    @ViewBuilder private func providerButton(_ kind: ProviderKind) -> some View {
        if let provider = service.providers.first(where: { $0.name == kind.rawValue }) {
            ProviderRow(brand: kind == .codex ? .codex : .claude, provider: provider,
                        periods: QuotaPeriods(kind, showWeekly: preferences.showWeekly),
                        threeAcross: threeAcross, expanded: expanded == .provider(kind)) {
                toggle(.provider(kind))
            }
        }
    }

    private func toggle(_ row: Row) {
        expanded = expanded == row ? nil : row
    }
}

private struct ProviderRow: View {
    enum Brand: String { case codex = "Codex", antigravity = "Antigravity", claude = "Claude" }
    @Environment(\.monitorLayout) private var layout
    let brand: Brand
    let provider: ProviderState
    let periods: QuotaPeriods
    let threeAcross: Bool
    let expanded: Bool
    let toggle: () -> Void

    private var diameter: CGFloat {
        threeAcross ? min(56, max(35, (layout.width - 120) / 6.7)) : layout.ring
    }
    private var gap: CGFloat {
        if threeAcross { return layout.compact ? 4 : 7 }
        return layout.narrow ? 8 : layout.compact ? 10 : 14
    }
    private var inset: CGFloat {
        if threeAcross { return layout.compact ? 2 : 4 }
        return layout.narrow ? 5 : layout.compact ? 8 : brand == .codex ? 10 : 16
    }
    private var label: String {
        brand == .antigravity && !provider.windows.isEmpty ? "Antigravity · " + provider.name
            : brand == .claude ? "Claude Code" : brand.rawValue
    }
    private var primarySize: CGFloat {
        threeAcross ? (layout.compact ? 15 : 17) : (layout.narrow ? 18 : 21)
    }
    private var valueGap: CGFloat { threeAcross ? 3 : layout.narrow ? 4 : 6 }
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
            VStack(alignment: .leading, spacing: 2) {
                summary
                if let status {
                    Text(status).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(provider.status == .waiting ? Palette.muted : Palette.orange)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.leading, inset)
            .padding(.vertical, 9)
            .frame(minHeight: periods.secondary != nil ? (layout.narrow ? 79 : 83) : nil)
        }
        .buttonStyle(RowButtonStyle(selected: expanded, radius: 14))
        .help(label + "\n" + ringGuide + "\n" + (provider.status == .connected ? "초기화 시간" : provider.detail))
        .accessibilityLabel(label)
        .accessibilityValue(accessibleValue)
        .accessibilityHint(ringGuide + " " + (expanded ? "상세 정보 접기" : "상세 정보 펼치기"))
    }

    private var summary: some View {
        HStack(spacing: gap) {
            ring
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(brand.rawValue).font(.system(size: threeAcross ? 13 : 14, weight: .semibold))
                    if !threeAcross {
                        Text("남은 한도").font(.system(size: 11)).foregroundStyle(Palette.quiet)
                    }
                }.frame(height: 19)
                HStack(alignment: .firstTextBaseline, spacing: valueGap) {
                    balance(used: primaryUsage, size: primarySize)
                    Text(periods.primary.label).foregroundStyle(Palette.quiet).layoutPriority(1)
                }.frame(height: layout.narrow ? 22 : 25)
                if let secondary = periods.secondary {
                    HStack(alignment: .firstTextBaseline, spacing: valueGap) {
                        Text(secondary.label).foregroundStyle(Palette.quiet)
                        balance(used: provider.window(secondary)?.usedPercent, size: 12)
                    }.frame(height: 16).offset(y: 1)
                }
            }
            .font(.system(size: threeAcross ? 10.5 : 11.5))
            .lineLimit(1).minimumScaleFactor(threeAcross ? 0.65 : 0.75)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(y: -2)
        }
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
        let scale = diameter / 56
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
            switch brand {
            case .codex:
                MonitorIcon("square-terminal", size: diameter * 0.4)
            case .antigravity:
                Path { path in
                    path.move(to: CGPoint(x: 0.1, y: 0.78))
                    path.addCurve(to: CGPoint(x: 0.5, y: 0.2), control1: CGPoint(x: 0.33, y: 0.75),
                                  control2: CGPoint(x: 0.33, y: 0.2))
                    path.addCurve(to: CGPoint(x: 0.9, y: 0.78), control1: CGPoint(x: 0.67, y: 0.2),
                                  control2: CGPoint(x: 0.67, y: 0.75))
                }
                .applying(.init(scaleX: diameter * 0.45, y: diameter * 0.45))
                .stroke(LinearGradient(colors: [.blue, .indigo, .pink], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: diameter * 0.074, lineCap: .round))
                .frame(width: diameter * 0.45, height: diameter * 0.45)
            case .claude:
                let size = diameter * 0.54
                ZStack {
                    MonitorIcon("asterisk", size: size).rotationEffect(.degrees(12))
                    MonitorIcon("asterisk", size: size * 0.94).rotationEffect(.degrees(42))
                }.foregroundStyle(Palette.claude)
            }
        }
        .frame(width: diameter, height: diameter)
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

private struct AntigravityDetails: View {
    let state: AntigravityState
    let showWeekly: Bool
    let refreshing: Bool

    private var periods: [QuotaPeriod] { showWeekly ? [.fiveHours, .weekly] : [.fiveHours] }

    private func quota(_ group: ProviderState, period: QuotaPeriod, now: Date) -> some View {
        let window = group.window(period)
        let balance = Metric.remainingQuota(used: window?.usedPercent)
        let reset = QuotaResetFormatter.compact(window?.resetAt, now: now)
        return VStack(alignment: .trailing, spacing: 3) {
            Text(balance).fontWeight(.semibold).foregroundStyle(state.isStale ? Palette.muted : Palette.text)
            Text(reset)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.name) \(period.label) 잔여 \(balance), 초기화까지 \(reset)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.groups.isEmpty {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 7) {
                        GridRow {
                            Text("Antigravity").frame(maxWidth: .infinity, alignment: .leading)
                            ForEach(periods, id: \.self) { Text($0.label + " 잔여") }
                        }
                        ForEach(state.groups) { group in
                            GridRow {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(group.name).foregroundStyle(Palette.text)
                                    Text("초기화까지")
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                ForEach(periods, id: \.self) { period in
                                    quota(group, period: period, now: context.date)
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                if let updated = state.updatedAt {
                    Text("마지막 갱신 " + updated.formatted(date: .abbreviated, time: .standard))
                }
                if refreshing { ProgressView().controlSize(.mini) }
            }
            if state.status != .connected {
                Text(state.detail).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .font(.system(size: 12)).foregroundStyle(Palette.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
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
