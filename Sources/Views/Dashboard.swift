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
    @State private var topHeight: CGFloat = 266
    @State private var listHeight: CGFloat = 0

    private var mode: HostKind { presentation.selected ?? prefs.initialMode }
    private var settings: Bool { presentation.settings }
    private var hosts: [HostMonitor] { monitor.hosts.filter { $0.kind == mode } }
    private let footerHeight: CGFloat = 45

    var body: some View {
        GeometryReader { bounds in
            let remaining = bounds.size.height - topHeight - footerHeight
            let scrollAll = remaining < 90 || settings
            VStack(spacing: 0) {
                // Normally only the device list scrolls. A short window or long
                // billing details need a single scrollable surface instead.
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        top
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topHeight = $0 }
                        if !settings {
                            ScrollView(.vertical, showsIndicators: false) {
                                devices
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
            }
            .padding(.horizontal, bounds.size.width < 400 ? 12 : 15)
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
        .onChange(of: topHeight + (settings ? 0 : listHeight) + footerHeight) { _, height in
            fitHeight(ceil(height))
        }
    }

    private var top: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                MonitorIcon("MenuCat", size: 23).padding(.trailing, 5)
                Text("AI Usage & System Monitor")
                    .font(.system(size: 15, weight: .semibold)).tracking(-0.42)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                ToolButton(icon: "refresh-cw", title: "새로고침") {
                    monitor.refresh()
                    Task { await quotas.refresh() }
                }
                ToolButton(icon: "settings", title: "표시 설정", selected: settings) { presentation.settings.toggle() }
            }.padding(.leading, 4).padding(.bottom, 11)

            if settings {
                displaySettings.onExitCommand { presentation.settings = false }
            } else {
                AIUsageCard(service: quotas, preferences: prefs, openSettings: openSettings,
                            expanded: $presentation.quotaRow)
                    .monitorCard()
                modeControl.padding(.top, 15).padding(.bottom, 11)
            }
        }.padding(.top, 15).fixedSize(horizontal: false, vertical: true)
    }

    private var modeControl: some View {
        HStack(spacing: 3) {
            ForEach(HostKind.allCases) { kind in
                let active = mode == kind
                Button { presentation.selected = kind } label: {
                    HStack(spacing: 7) {
                        MonitorIcon(kind == .desktop ? "monitor" : "server", size: 15)
                        Text(kind.title).fontWeight(active ? .semibold : .medium)
                    }
                    .foregroundStyle(active ? Palette.text : Palette.muted)
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 8).fill(Palette.active)
                                .stroke(Palette.thin, lineWidth: 0.5).shadow(color: Palette.thin, radius: 2, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(3).background(Palette.control, in: RoundedRectangle(cornerRadius: 11))
    }

    private var devices: some View {
        VStack(spacing: 10) {
            if hosts.isEmpty {
                VStack(spacing: 10) {
                    Text("등록된 장비 없음").foregroundStyle(Palette.muted)
                    Button("설정 열기", action: openSettings).foregroundStyle(Palette.green).fontWeight(.semibold)
                }.frame(maxWidth: .infinity).padding(.vertical, 22).monitorCard()
            } else {
                ForEach(hosts) { host in
                    ServerCard(record: host, watches: monitor.watches, expansion: expansion(for: host),
                               surfaceVisible: monitor.visibleSurfaces.contains(surface))
                        .monitorCard()
                }
                if mode == .desktop { WatchSummary(watches: monitor.watches) }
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
                Button("완료") { presentation.settings = false }.fontWeight(.semibold).foregroundStyle(Palette.green)
            }.padding(.horizontal, 4).frame(height: 26).padding(.bottom, 11)
            VStack(spacing: 0) {
                DisplayOption(title: "주간 한도 표시", value: $prefs.showWeekly)
                Palette.line.frame(height: 1)
                DisplayOption(title: "API 잔액 표시", value: $prefs.showAPI)
                Palette.line.frame(height: 1)
                HStack {
                    Text("처음 열 화면")
                    Spacer()
                    Menu {
                        Picker("처음 열 화면", selection: $prefs.initialMode) {
                            ForEach(HostKind.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden()
                    } label: {
                        HStack {
                            Text(prefs.initialMode.title)
                            Spacer(minLength: 5)
                            MonitorIcon("chevron-right", size: 16).rotationEffect(.degrees(90))
                        }
                        .padding(.horizontal, 8).frame(minWidth: 104, minHeight: 30)
                        .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line, lineWidth: 1))
                    }
                    .fixedSize().menuStyle(.button).menuIndicator(.hidden)
                    .accessibilityLabel("처음 열 화면").accessibilityValue(prefs.initialMode.title)
                }.frame(height: 46)
            }.padding(.horizontal, 14).monitorCard()
        }
    }

    private var footer: some View {
        HStack {
            if settings {
                Button("상세 설정 열기", action: openSettings).foregroundStyle(Palette.green).fontWeight(.medium)
            } else if quotas.isRefreshing {
                Text("갱신 중…")
            } else if !monitor.hosts.isEmpty {
                Text("연결 \(monitor.onlineCount)/\(monitor.hosts.count)")
            } else if let date = quotas.providers.compactMap(\.updatedAt).max() {
                Text("갱신 " + date.formatted(date: .omitted, time: .shortened))
            }
            Spacer(minLength: 4)
            Text("Codex 5분 · SSH \(monitor.effectiveInterval)초")
            if !settings {
                Toggle("1초 갱신", isOn: $prefs.realtime)
                    .toggleStyle(.switch).controlSize(.small).tint(Palette.bar)
                    .foregroundStyle(prefs.realtime ? Palette.green : Palette.text)
                    .fixedSize().padding(.leading, 4)
                    .accessibilityLabel("SSH 1초 갱신")
                    .help("CPU·RAM·GPU 정보를 1초마다 갱신합니다. 끄면 10초마다 갱신합니다.")
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(Palette.muted)
        .lineLimit(1).minimumScaleFactor(0.9).padding(.horizontal, 5)
    }

    private func openSettings() {
        SettingsWindowManager.shared.show(prefs: prefs, monitor: monitor, quotas: quotas)
    }
}

private struct ToolButton: View {
    let icon: String
    let title: String
    var selected = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            MonitorIcon(icon, size: 16).frame(width: 29, height: 29)
                .foregroundStyle(selected || hovering ? Palette.text : Palette.muted)
                .background(selected || hovering ? Palette.control : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.onHover { hovering = $0 }.help(title).accessibilityLabel(title)
    }
}

private struct DisplayOption: View {
    let title: String
    @Binding var value: Bool
    var body: some View {
        Toggle(title, isOn: $value).toggleStyle(CheckStyle())
    }
    private struct CheckStyle: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            Button { configuration.isOn.toggle() } label: {
                HStack {
                    configuration.label
                    Spacer()
                    Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                        .font(.system(size: 18)).foregroundStyle(configuration.isOn ? Palette.green : Palette.quiet)
                }.frame(height: 46).contentShape(Rectangle())
            }.accessibilityValue(configuration.isOn ? "켜짐" : "꺼짐")
        }
    }
}

private struct WatchSummary: View {
    @ObservedObject var watches: ProcessWatchService
    var body: some View {
        if watches.activeCount > 0 || watches.errorMessage != nil {
            VStack(alignment: .leading, spacing: 3) {
                if watches.activeCount > 0 { Text("종료 알림 \(watches.activeCount)개 켜짐") }
                if let error = watches.errorMessage { Text(error).foregroundStyle(Palette.red) }
            }
            .font(.system(size: 12)).foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 5).padding(.top, 8)
        }
    }
}
