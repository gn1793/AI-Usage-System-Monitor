import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject private var prefs: Preferences
    @State private var kind = HostKind.desktop
    @State private var alias = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Monitor Settings").font(.title2.bold()); Spacer(); Button("Done") { NSApp.keyWindow?.close() } }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    OpenAICreditSettings()
                    GroupBox("Menu-bar dashboard") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack { Text("Height"); Spacer(); Text(prefs.autoHeight ? "Auto" : "\(Int(prefs.popupHeight)) pt").monospacedDigit() }
                            Slider(value: $prefs.popupHeight, in: Preferences.heightRange, step: 1).accessibilityLabel("Dashboard height")
                            HStack { Text("Width"); Spacer(); Text("\(Int(prefs.popupWidth)) pt").monospacedDigit() }
                            Slider(value: $prefs.popupWidth, in: Preferences.widthRange, step: 1).accessibilityLabel("Dashboard width")
                            Text("You can also drag the dashboard edges. Its size is saved and limited to the current screen.").font(.caption).foregroundStyle(.secondary)
                            Button("Reset size") { prefs.resetPanelSize() }
                            Picker("Appearance", selection: $prefs.theme) { ForEach(AppTheme.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                            Toggle("Save energy when both dashboards are closed", isOn: $prefs.energySaving)
                            Text("Optional background sampling: 60 seconds. Open dashboard: normal 10 seconds or realtime 1 second.").font(.caption).foregroundStyle(.secondary)
                        }.padding(8)
                    }
                    GroupBox("SSH Computers") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Use an SSH alias or user@host. Terminal SSH login must work without prompts.").font(.caption).foregroundStyle(.secondary)
                            HStack { TextField("SSH host alias", text: $alias).textFieldStyle(.roundedBorder).onSubmit(add); kindPicker($kind); Button("Add", action: add) }
                            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                            if prefs.hosts.isEmpty { Text("No hosts configured.").foregroundStyle(.secondary).padding(.vertical, 8) }
                            ForEach($prefs.hosts) { $host in
                                let identifier = host.alias
                                HStack {
                                    Toggle(identifier, isOn: $host.enabled)
                                        .lineLimit(1).truncationMode(.middle).help(identifier)
                                    Spacer()
                                    kindPicker($host.kind)
                                    Button { prefs.hosts.removeAll { $0.alias == identifier } } label: { Image(systemName: "trash") }
                                        .buttonStyle(.plain).accessibilityLabel("Remove \(identifier)").help("Remove host from this monitor")
                                }
                                if host.kind == .workstation {
                                    SlurmUserSetting(username: $host.slurmUser)
                                }
                            }
                            Text("Collection uses SSH and remote Python 3 without installing files. Linux CPU/RAM and NVIDIA NVML are supported.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }.padding(8)
                    }
                }
            }
        }.padding(20).frame(minWidth: 460, minHeight: 500)
            .background(Color(nsColor: .windowBackgroundColor))
            .preferredColorScheme(prefs.theme.colorScheme)
    }
    private func kindPicker(_ selection: Binding<HostKind>) -> some View {
        Picker("Host type", selection: selection) {
            ForEach(HostKind.allCases) { Text($0.title).tag($0) }
        }.labelsHidden().frame(width: 138)
    }
    private func add() {
        error = prefs.add(alias, kind: kind)
        if error == nil { alias = "" }
    }
}

// Commit once per edit, so typing a username never starts intermediate SSH sessions.
private struct SlurmUserSetting: View {
    @Binding var username: String?
    @State private var draft = ""
    private var value: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { value.isEmpty || HostRecord.isValidSlurmUser(value) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("내 Slurm 계정")
                TextField("기본값은 SSH 로그인 사용자", text: $draft)
                    .textFieldStyle(.roundedBorder).onSubmit(apply)
                Button("적용", action: apply).disabled(!valid || value == (username ?? ""))
            }
            if !valid {
                Text("Slurm 사용자 이름 한 개를 입력하세요.").font(.caption).foregroundStyle(.red)
            } else {
                Text("MIG의 ‘내 작업’ 표시에만 사용합니다. 작업 목록에는 모든 사용자가 표시됩니다.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 20)
        .onChange(of: username, initial: true) { _, name in draft = name ?? "" }
    }

    private func apply() {
        guard valid, value != (username ?? "") else { return }
        username = value.isEmpty ? nil : value
    }
}
