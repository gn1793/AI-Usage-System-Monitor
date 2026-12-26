import SwiftUI

struct OpenAICreditCard: View {
    @EnvironmentObject private var prefs: Preferences
    let state: OpenAICreditState
    let isRefreshing: Bool
    let expanded: Bool
    let toggle: () -> Void
    let configure: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(spacing: 0) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        MonitorIcon("credit-card", size: 17)
                        Text("OpenAI API")
                        Spacer(minLength: 4)
                        Text(balanceLabel(now: context.date)).font(.system(size: 12)).foregroundStyle(Palette.muted)
                        Text(state.snapshot.map { money($0.remaining(at: context.date)) } ?? "—")
                            .fontWeight(.semibold)
                            .foregroundStyle(lastKnown(now: context.date) || state.snapshot == nil ? Palette.muted : Palette.text)
                        DisclosureArrow(expanded: expanded).frame(width: 12).padding(.leading, 8)
                    }
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 14).frame(height: 35).contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle()).help(state.detail)
                .accessibilityHint(expanded ? "결제 상세 접기" : "결제 상세 펼치기")
                if expanded { details(now: context.date) }
            }
        }
    }

    private var source: OpenAICreditSource? { state.snapshot?.configuration.source ?? prefs.openAICredits?.source }

    private func balanceLabel(now: Date) -> String {
        if state.snapshot?.isExpired(at: now) == true { return "만료" }
        let label = source == .costsAPI ? "추정 잔액" : source == .manual ? "수동 잔액" : "잔액"
        if lastKnown(now: now) { return "이전 " + label }
        if state.status == .authenticationRequired { return "연결 필요" }
        if state.status == .rateLimited || state.status == .unavailable { return "조회 실패" }
        return label
    }

    private var sourceLabel: String {
        switch source {
        case .webSession: "Credit Grants 직접 조회"
        case .brave: "Credit Grants 직접 조회 · Brave 수동 갱신"
        case .costsAPI: "Costs API 추정"
        case .manual: "수동 입력"
        case nil: "결제 계정 연결 필요"
        }
    }

    private func details(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(sourceLabel)
                    Spacer(minLength: 6)
                    expiry(now: now)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(sourceLabel)
                    expiry(now: now)
                }
            }
            if let snapshot = state.snapshot {
                HStack {
                    Text("총액 " + money(snapshot.configuration.total))
                    Spacer()
                    Text(String(format: "%.1f%% 사용", snapshot.consumedPercent))
                }
                if snapshot.grants.count > 1 { grants(snapshot.grants) }
            }
            HStack {
                if let updated = state.updatedAt {
                    Text("마지막 갱신 " + updated.formatted(date: .abbreviated, time: .shortened))
                } else { Text("갱신 기록 없음") }
                if isRefreshing { ProgressView().controlSize(.mini) }
            }
            if state.snapshot == nil || state.isStale {
                Text(state.detail).fixedSize(horizontal: false, vertical: true)
            }
            if prefs.openAICredits == nil || prefs.openAICredits?.source == .brave {
                BillingConnectionButton(title: "백그라운드 갱신 연결")
            } else if prefs.openAICredits?.source == .webSession && state.status == .authenticationRequired {
                BillingConnectionButton(title: "결제 계정 다시 연결")
            }
            HStack(spacing: 14) {
                Link("Credit Grants 열기", destination: URL(string: "https://platform.openai.com/settings/organization/billing/credit-grants")!)
                Button("상세 결제 설정", action: configure)
            }.buttonStyle(.link).foregroundStyle(Palette.green)
        }
        .font(.system(size: 12)).foregroundStyle(Palette.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 9)
    }

    private func grants(_ grants: [OpenAICreditGrant]) -> some View {
        DisclosureGroup("크레딧 \(grants.count)건") {
            ForEach(Array(grants.enumerated()), id: \.offset) { _, grant in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(grant.state)
                        Text(grant.expiresAt.map { $0.formatted(date: .abbreviated, time: .omitted) + " 만료" } ?? "만료일 없음")
                    }
                    Spacer()
                    Text(money(grant.remaining) + " / " + money(grant.total))
                }.padding(.top, 6)
            }
        }
    }

    @ViewBuilder private func expiry(now: Date) -> some View {
        if let snapshot = state.snapshot, let date = snapshot.displayExpiry {
            let calendar = Calendar.current
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
            HStack(spacing: 6) {
                Text(date.formatted(.dateTime.locale(Locale(identifier: "ko_KR")).month(.abbreviated).day()) + " 만료")
                Text(snapshot.isExpired(at: now) ? "만료됨" : days < 0 ? "D+\(-days)" : days == 0 ? "D-Day" : "D-\(days)")
                    .fontWeight(.medium)
                    .foregroundStyle(days <= 7 && !lastKnown(now: now) ? Palette.orange : Palette.muted)
            }.fixedSize().help(date.formatted(date: .complete, time: snapshot.configuration.source.readsGrants ? .omitted : .shortened))
        } else if state.snapshot != nil {
            Text("만료일 없음")
        }
    }

    private func lastKnown(now: Date) -> Bool {
        state.isStale || state.updatedAt.map { now.timeIntervalSince($0) >= 300 } == true
    }

    private func money(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
}
