import AppKit
import SwiftUI

struct AIUsageCard: View {
    @ObservedObject var service: AIQuotaService
    @ObservedObject var preferences: Preferences
    let openSettings: () -> Void

    enum Row: Equatable { case provider(ProviderKind), api }
    @Binding var expanded: Row?

    var body: some View {
        VStack(spacing: 0) {
            QuotaColumns(showWeekly: preferences.showWeekly) {
                Text("사용량")
            } meter: { period in
                Text(period == .fiveHours ? "5시간" : "주간")
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.muted)
            .padding(.top, 12).padding(.bottom, 4)

            ForEach(ProviderKind.allCases, id: \.self) { kind in
                if let provider = service.providers.first(where: { $0.name == kind.rawValue }) {
                    ProviderRow(kind: kind, provider: provider, showWeekly: preferences.showWeekly,
                                expanded: expanded == .provider(kind)) {
                        toggle(.provider(kind))
                    }
                }
            }
            if preferences.showAPI {
                Palette.line.frame(height: 1).padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 3)
                OpenAICreditCard(state: service.openAICredits, isRefreshing: service.isRefreshingCredits,
                                 expanded: expanded == .api, toggle: { toggle(.api) }, configure: openSettings)
                    .environmentObject(preferences)
                    .environmentObject(service)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Palette.text)
        .monospacedDigit()
        .padding(.top, 1).padding(.bottom, 3)
    }

    private func toggle(_ row: Row) {
        expanded = expanded == row ? nil : row
    }
}

/// Keep both headers aligned with the right edge of each meter even for missing windows.
private struct QuotaColumns<Label: View, Meter: View>: View {
    let showWeekly: Bool
    var expanded: Bool?
    @ViewBuilder let label: () -> Label
    @ViewBuilder let meter: (QuotaPeriod) -> Meter

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 350
            let padding: CGFloat = compact ? 9 : 14
            let gap: CGFloat = compact ? 7 : 16
            let available = geometry.size.width - 2 * padding - 12 - (showWeekly ? 3 : 2) * gap
            let nameWidth = compact ? 94 : available * 1.1 / 3.1
            HStack(spacing: gap) {
                label().frame(width: nameWidth, alignment: .leading)
                meter(.fiveHours).frame(maxWidth: .infinity, alignment: .trailing)
                if showWeekly { meter(.weekly).frame(maxWidth: .infinity, alignment: .trailing) }
                DisclosureArrow(expanded: expanded ?? false).frame(width: 12).opacity(expanded == nil ? 0 : 1)
            }
            .padding(.horizontal, padding)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
        }.frame(height: expanded == nil ? 15.5 : 35)
    }
}

private struct ProviderRow: View {
    @Environment(\.colorScheme) private var scheme
    let kind: ProviderKind
    let provider: ProviderState
    let showWeekly: Bool
    let expanded: Bool
    let toggle: () -> Void

    private var title: String { kind == .codex ? "Codex" : "Claude" }
    private var status: String? {
        if provider.status == .authenticationRequired { return "로그인" }
        if provider.isStale { return "이전 값" }
        switch provider.status {
        case .waiting where kind == .claude: return "대기"
        case .rateLimited: return "제한"
        case .unavailable: return "오류"
        default: return nil
        }
    }

    var body: some View {
        Button(action: toggle) {
            QuotaColumns(showWeekly: showWeekly, expanded: expanded) {
                HStack(spacing: 8) {
                    if kind == .codex {
                        MonitorIcon("square-terminal", size: 17)
                    } else {
                        MonitorIcon("asterisk", size: 17)
                            .foregroundStyle(scheme == .dark ? Color(red: 0.957, green: 0.592, blue: 0.439)
                                                           : Color(red: 0.765, green: 0.388, blue: 0.239))
                            .rotationEffect(.degrees(12)).scaleEffect(1.28)
                    }
                    Text(title)
                    if let status {
                        Text(status).font(.system(size: 11))
                            .foregroundStyle(provider.isStale ? Palette.muted : Palette.orange)
                    }
                }.lineLimit(1).minimumScaleFactor(0.8)
            } meter: { period in
                let value = provider.window(period)?.usedPercent
                HStack(spacing: 6) {
                    GaugeBar(percent: value, color: Palette.quota(value, stale: provider.isStale))
                    Text(Metric.percent(value)).lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(provider.isStale || value == nil ? Palette.muted : Palette.text)
                        .frame(width: 30, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(period == .fiveHours ? "5시간" : "주간")
                .accessibilityValue(value == nil ? "확인 불가" : Metric.percent(value))
            }
        }
        .buttonStyle(RowButtonStyle())
        .help(provider.status == .connected ? "초기화 시간" : provider.detail)
        .accessibilityHint(expanded ? "상세 정보 접기" : "상세 정보 펼치기")

        if expanded {
            VStack(alignment: .leading, spacing: 5) {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            reset(.fiveHours, now: context.date)
                            Spacer(minLength: 0)
                            if showWeekly { reset(.weekly, now: context.date) }
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            reset(.fiveHours, now: context.date)
                            if showWeekly { reset(.weekly, now: context.date) }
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 9)
        }
    }

    private func reset(_ period: QuotaPeriod, now: Date) -> some View {
        let date = provider.window(period)?.resetAt
        return HStack(spacing: 5) {
            Text(period == .fiveHours ? "5시간 초기화까지" : "주간 초기화까지")
            Text(QuotaResetFormatter.compact(date, now: now)).fontWeight(.medium)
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
