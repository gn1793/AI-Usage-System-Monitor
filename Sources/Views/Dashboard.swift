import SwiftUI

// Each window keeps its disclosure choices while sharing live data and watches.
struct DashboardPresentation {
    var selected: HostKind?
    var settings = false
    var quotaRow: AIUsageCard.Row?
    var expansions: [HostKind: [String: HostExpansion]] = [:]
}

struct Dashboard: View {
    @State private var presentation: DashboardPresentation
    private let fitHeight: (CGFloat) -> Void
    private let surface: String

    init(presentation: DashboardPresentation = .init(), surface: String = "popup",
         fitHeight: @escaping (CGFloat) -> Void = { _ in }) {
        _presentation = State(initialValue: presentation)
        self.surface = surface
        self.fitHeight = fitHeight
    }

    @EnvironmentObject private var monitor: MonitorCoordinator
    @EnvironmentObject private var prefs: Preferences
    @EnvironmentObject private var quotas: AIQuotaService
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @State private var topHeight: CGFloat = 202
    @State private var listHeight: CGFloat = 0
    @ObservedObject private var options = DisplayOptions.shared

    private var mode: HostKind { presentation.selected ?? prefs.initialMode }
    private var settings: Bool { presentation.settings }
    private var hosts: [HostMonitor] { monitor.hosts.filter { $0.kind == mode } }
    private let footerHeight: CGFloat = 47

    var body: some View {
        GeometryReader { bounds in
            let layout = MonitorLayout(width: bounds.size.width, colorNormal: options.colorNormal,
                                       showHistory: options.showHistory, differentiate: differentiate)
            let remaining = bounds.size.height - topHeight - footerHeight
            let scrollAll = remaining < 90 || settings
            VStack(spacing: 0) {
                // Normally only the device list scrolls. A short window or long
                // billing details need a single scrollable surface instead.
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        top(layout)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topHeight = $0 }
                        if !settings {
                            ScrollView(.vertical, showsIndicators: false) {
                                devices.padding(.horizontal, layout.gutter)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                            }
                            .id(mode)
                            .scrollDisabled(scrollAll)
                            .scrollClipDisabled()
                            .frame(height: scrollAll ? max(1, listHeight) : remaining)
                            .padding(3).clipped().padding(-3)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollClipDisabled()
                .padding(3).clipped().padding(-3)
                footer.frame(height: footerHeight)
                    .overlay(alignment: .top) { Palette.line.frame(height: 1) }
                    .padding(.horizontal, layout.gutter)
            }
            .environment(\.monitorLayout, layout)
        }
        .background(Palette.window)
        .foregroundStyle(Palette.text)
        .font(.system(size: 13))
        .monospacedDigit()
        .buttonStyle(.plain)
        .preferredColorScheme(prefs.theme.colorScheme)
        .onChange(of: prefs.initialMode) { _, kind in presentation.selected = kind }
        .onChange(of: prefs.showAPI) { _, visible in
            if !visible && presentation.quotaRow == .api { presentation.quotaRow = nil }
        }
        .onChange(of: prefs.showAntigravity) { _, visible in
            if !visible && presentation.quotaRow == .antigravity { presentation.quotaRow = nil }
        }
        .onChange(of: topHeight + (settings ? 0 : listHeight) + footerHeight) { _, height in
            fitHeight(ceil(height))
        }
    }

    private func top(_ layout: MonitorLayout) -> some View {
        VStack(spacing: 0) {
            if prefs.showAPI && !settings {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let credit = OpenAICreditCard(
                        configuration: prefs.openAICredits, state: quotas.openAICredits,
                        isRefreshing: quotas.isRefreshingCredits, now: context.date,
                        expanded: presentation.quotaRow == .api,
                        toggle: { presentation.quotaRow = presentation.quotaRow == .api ? nil : .api },
                        configure: openSettings)
                    VStack(spacing: 0) {
                        header(layout) {
                            credit.balanceButton(narrow: layout.narrow)
                            Palette.line.frame(width: 1, height: 14).padding(.horizontal, layout.narrow ? 1 : 5)
                        }
                        if credit.expanded {
                            credit.padding(.horizontal, layout.segmentInset).padding(.top, 12)
                        }
                    }
                }
            } else {
                header(layout) { EmptyView() }
            }

            if settings {
                displaySettings.padding(.horizontal, layout.gutter)
                    .onExitCommand { presentation.settings = false }
            } else {
                AIUsageCard(service: quotas, preferences: prefs, expanded: $presentation.quotaRow)
                modeControl.padding(.horizontal, layout.segmentInset).padding(.bottom, 5)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func header<Balance: View>(_ layout: MonitorLayout, @ViewBuilder balance: () -> Balance) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: layout.narrow ? 5 : 8) {
                MonitorIcon("MenuCat", size: 23)
                Text("Monitor").font(.system(size: layout.narrow ? 15.5 : 17, weight: .bold))
                    .tracking(-0.3).lineLimit(1).minimumScaleFactor(0.85).offset(y: -1)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("AI Usage & System Monitor")
            .accessibilityAddTraits([.isHeader, .isStaticText])
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                balance()
                if !settings { refreshButton }
                Button { presentation.settings.toggle() } label: {
                    MonitorGlyph.sliders.icon(size: 17).frame(width: 34, height: 34)
                }
                .buttonStyle(RowButtonStyle()).help("표시 설정")
                .accessibilityLabel("표시 설정").accessibilityHint(settings ? "닫기" : "열기")
            }.foregroundStyle(Palette.muted)
        }
        .padding(.leading, layout.narrow ? 11 : 20).padding(.trailing, layout.narrow ? 6 : 12)
        .padding(.top, 14)
    }

    private var refreshButton: some View {
        Button {
            monitor.refresh()
            Task { await quotas.refresh() }
        } label: {
            MonitorIcon("refresh-cw", size: 17).frame(width: 34, height: 34)
        }
        .buttonStyle(RowButtonStyle()).help("새로고침")
        .accessibilityLabel("새로고침").accessibilityValue(quotas.isRefreshing ? "갱신 중" : "")
    }

    private var modeControl: some View {
        Segments(values: HostKind.allCases, selection: Binding(
            get: { mode }, set: { presentation.selected = $0 }
        )) { kind in
            HStack(spacing: 7) {
                MonitorIcon(kind == .desktop ? "monitor" : "server", size: 16)
                Text(kind.title).offset(y: -2)
            }
        }.accessibilityLabel("장비 종류")
    }

    private var devices: some View {
        VStack(spacing: 0) {
            if hosts.isEmpty {
                VStack(spacing: 10) {
                    Text("등록된 장비 없음").foregroundStyle(Palette.muted)
                    Button("설정 열기", action: openSettings).foregroundStyle(Palette.green).fontWeight(.semibold)
                }.frame(maxWidth: .infinity).padding(.vertical, 22)
            } else {
                ForEach(hosts) { host in
                    if host.id != hosts.first?.id { Palette.line.frame(height: 1) }
                    ServerCard(record: host, watches: monitor.watches, expansion: expansion(for: host),
                               surfaceVisible: monitor.visibleSurfaces.contains(surface))
                }
                if mode == .desktop { WatchError(watches: monitor.watches) }
            }
        }.frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
    }

    private func expansion(for host: HostMonitor) -> Binding<HostExpansion> {
        let first = host.id == hosts.first?.id
        return Binding(get: { presentation.expansions[host.kind]?[host.id] ?? HostExpansion(first: first) },
                       set: { presentation.expansions[host.kind, default: [:]][host.id] = $0 })
    }

    private var displaySettings: some View {
        VStack(spacing: 0) {
            HStack {
                Text("표시 설정").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { presentation.settings = false } label: {
                    Text("완료").padding(.horizontal, 9).frame(minWidth: 42, minHeight: 28)
                        .background(Palette.control, in: RoundedRectangle(cornerRadius: 9))
                }
                .keyboardShortcut(.cancelAction)
            }.padding(.top, 6).padding(.bottom, 12)

            setting("화면 모드") {
                Segments(values: [AppTheme.system, .light, .dark], selection: $prefs.theme, mini: true) { theme in
                    Text(theme == .system ? "자동" : theme == .light ? "라이트" : "다크")
                }.accessibilityLabel("화면 모드")
            }
            setting("SSH 갱신 간격") {
                Segments(values: [false, true], selection: $prefs.realtime, mini: true) { realtime in
                    Text(realtime ? "1초" : "10초")
                }
                .accessibilityLabel("SSH 갱신 간격")
                .help("실시간 모드를 켜면 CPU·RAM·GPU 정보를 1초마다 갱신합니다.")
            }
            DisplayOption(title: "정상 수치에도 색상 표시", value: $options.colorNormal)
            DisplayOption(title: "GPU 사용률 추이", value: $options.showHistory)
            DisplayOption(title: "API 잔액 표시", value: $prefs.showAPI)
            if quotas.antigravityClient != nil {
                DisplayOption(title: "Antigravity 한도 자동 갱신", value: $prefs.showAntigravity)
                    .help("대화 활동이 감지되거나 화면이 열려 있을 때 agy usage로 한도를 확인합니다.")
            }
            DisplayOption(title: "주간 한도 표시", value: $prefs.showWeekly)
            setting("처음 열 화면") {
                Menu {
                    Picker("처음 열 화면", selection: $prefs.initialMode) {
                        ForEach(HostKind.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden()
                } label: {
                    HStack {
                        Text(prefs.initialMode.title)
                        Spacer(minLength: 5)
                        DisclosureArrow(expanded: true)
                    }
                    .padding(.horizontal, 9).frame(minWidth: 108, minHeight: 32)
                    .background(Palette.control, in: RoundedRectangle(cornerRadius: 9))
                }
                .fixedSize().menuStyle(.button).menuIndicator(.hidden)
                .accessibilityLabel("처음 열 화면").accessibilityValue(prefs.initialMode.title)
            }
            setting("연결된 장비") {
                let online = monitor.hosts.filter { $0.state.connection == .connected }
                Text("Desktop \(online.filter { $0.kind == .desktop }.count) · Workstation \(online.filter { $0.kind == .workstation }.count)")
            }
            .font(.system(size: 11.5)).foregroundStyle(Palette.quiet)
            .accessibilityElement(children: .combine)
        }.padding(.top, 14)
    }

    private func setting<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(title).offset(y: -1.5)
            Spacer(minLength: 0)
            control()
        }.frame(minHeight: 52).overlay(alignment: .top) { Palette.line.frame(height: 1) }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if settings {
                Button("상세 설정 열기", action: openSettings).foregroundStyle(Palette.green).fontWeight(.medium)
                Spacer(minLength: 0)
                Text("Codex 5분 · SSH \(monitor.effectiveInterval)초")
                refreshButton.padding(.trailing, -7)
            } else {
                connection
                Spacer(minLength: 0)
                if mode == .desktop { WatchSummary(watches: monitor.watches) }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    Button { prefs.realtime.toggle() } label: {
                        MonitorGlyph.activity.icon(size: 14).padding(.leading, 7).padding(.trailing, 3).frame(height: 30)
                    }
                    .buttonStyle(RowButtonStyle())
                    .accessibilityLabel("SSH 1초 갱신").accessibilityValue(prefs.realtime ? "켜짐" : "꺼짐")
                    .help("실시간 모드 \(prefs.realtime ? "끄기" : "켜기") · CPU·RAM·GPU를 1초 또는 10초마다 갱신합니다.")
                    Button { presentation.settings = true } label: {
                        Text("\(monitor.effectiveInterval)초마다 갱신")
                            .padding(.leading, 3).padding(.trailing, 7).frame(height: 30)
                    }
                    .buttonStyle(RowButtonStyle()).padding(.trailing, -7)
                    .accessibilityLabel("SSH 갱신 설정 열기")
                    .accessibilityValue("Codex 5분 · SSH \(monitor.effectiveInterval)초")
                    .help("갱신 설정 열기 · Codex 5분 · SSH \(monitor.effectiveInterval)초")
                }.fixedSize()
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(Palette.quiet)
        .lineLimit(1).minimumScaleFactor(0.9)
    }

    @ViewBuilder private var connection: some View {
        // Antigravity has its own progress indicator and refreshes frequently.
        if quotas.isRefreshingProviders || quotas.isRefreshingCredits {
            Text("갱신 중…")
        } else if !monitor.hosts.isEmpty {
            let allOnline = monitor.onlineCount == monitor.hosts.count
            HStack(spacing: 7) {
                Circle().fill(allOnline ? Palette.bar : Palette.orange).frame(width: 6, height: 6)
                Text(allOnline ? "\(monitor.onlineCount)대 연결됨" : "연결 \(monitor.onlineCount)/\(monitor.hosts.count)")
            }.fixedSize().accessibilityElement(children: .combine)
        } else if let date = quotas.lastQuotaUpdate {
            Text("갱신 " + date.formatted(date: .omitted, time: .shortened))
        }
    }

    private func openSettings() {
        SettingsWindowManager.shared.show(prefs: prefs, monitor: monitor, quotas: quotas)
    }
}

// Shared only for the life of the app. These switches do not change sampling or preferences.
@MainActor private final class DisplayOptions: ObservableObject {
    static let shared = DisplayOptions()
    @Published var colorNormal = true
    @Published var showHistory = true
}

private struct Segments<Value: Hashable, Label: View>: View {
    let values: [Value]
    @Binding var selection: Value
    var mini = false
    @ViewBuilder let label: (Value) -> Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 1) {
            ForEach(values, id: \.self) { value in
                let active = selection == value
                Button { selection = value } label: {
                    label(value)
                        .font(.system(size: mini ? 12 : 13, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Palette.text : Palette.muted)
                        .padding(.horizontal, mini ? 10 : 0)
                        .frame(minWidth: mini ? 44 : 0, maxWidth: mini ? nil : .infinity, minHeight: mini ? 26 : 31)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: mini ? 7 : 8)
                                    .fill(Palette.active).stroke(Palette.thin, lineWidth: 0.5)
                                    .shadow(color: Palette.shadow, radius: 2, y: 1)
                            }
                        }
                }
                .buttonStyle(RowButtonStyle(radius: mini ? 7 : 8))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityValue(active ? "선택됨" : "")
            }
        }
        .padding(3).background(Palette.control, in: RoundedRectangle(cornerRadius: mini ? 9 : 11))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selection)
        .accessibilityElement(children: .contain)
    }
}

private struct DisplayOption: View {
    let title: String
    @Binding var value: Bool
    var body: some View {
        Toggle(isOn: $value) {
            Text(title).offset(y: -1.5).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(DisplaySwitch())
        .accessibilityRepresentation {
            Toggle(title, isOn: $value).toggleStyle(.switch).labelsHidden().accessibilityLabel(title)
        }
        .frame(minHeight: 52)
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
    }
}

private struct DisplaySwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Capsule().fill(configuration.isOn ? Palette.bar : Palette.thin)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).padding(2)
                            .shadow(color: Palette.shadow, radius: 1, y: 1)
                    }
                    .overlay { Capsule().stroke(Palette.muted, lineWidth: contrast == .increased ? 1 : 0) }
                    .frame(width: 33, height: 20)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isOn)
            }
            .frame(minHeight: 51).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct WatchError: View {
    @ObservedObject var watches: ProcessWatchService
    var body: some View {
        if let error = watches.errorMessage {
            Text(error).foregroundStyle(Palette.red).font(.system(size: 12)).padding(.vertical, 8)
        }
    }
}

private struct WatchSummary: View {
    @ObservedObject var watches: ProcessWatchService
    var body: some View {
        if watches.activeCount > 0 {
            let title = "종료 알림 \(watches.activeCount)개 켜짐"
            ViewThatFits(in: .horizontal) {
                Text(title).fixedSize()
                HStack(spacing: 3) {
                    MonitorIcon("bell-ring", size: 13)
                    Text("\(watches.activeCount)")
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(title).help(title)
            .accessibilityAddTraits(.isStaticText)
        }
    }
}
