import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            DetailView()
        }
        .navigationTitle("Macro Runner")
        .alert(item: $state.alert) { info in
            Alert(title: Text(info.title), message: Text(info.message), dismissButton: .default(Text("OK")))
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        List(selection: $state.selection) {
            Section("Macros") {
                ForEach(state.macros) { macro in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(macro.name.isEmpty ? "Untitled" : macro.name)
                            .lineLimit(1)
                        Text(macro.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                    .contextMenu {
                        Button("Duplicate") { state.duplicate(macro.id) }
                        Button("Export…") { state.exportMacro(macro.id) }
                        Divider()
                        Button("Move to Trash", role: .destructive) { state.deleteMacro(macro.id) }
                    }
                }
            }
        }
        .overlay {
            if state.macros.isEmpty {
                Text("No macros yet")
                    .foregroundStyle(.secondary)
            }
        }
        .onDeleteCommand {
            if let id = state.selection { state.deleteMacro(id) }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    state.importMacro()
                } label: {
                    Label("Import…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            .padding(10)
        }
    }
}

// MARK: - Detail

struct DetailView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            if !state.canPost || !state.canListen {
                PermissionBanner()
                Divider()
            }
            ControlBar()
            Divider()
            HStack(spacing: 0) {
                SettingsForm(macro: state.selectedMacro)
                    .frame(width: 350)
                Divider()
                if let macro = state.selectedMacro {
                    EventTable(macro: macro)
                        .id(macro.id)
                } else {
                    GettingStarted()
                }
            }
            Divider()
            StatusBar(live: state.live)
        }
    }
}

struct PermissionBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Macro Runner needs two macOS permissions", systemImage: "lock.shield")
                .font(.headline)
            row(granted: state.canPost, title: "Accessibility",
                detail: "to send keys and clicks to other apps", pane: .accessibility)
            row(granted: state.canListen, title: "Input Monitoring",
                detail: "to record what you type and click", pane: .inputMonitoring)
            HStack(spacing: 8) {
                Text("macOS applies Input Monitoring only when the app next launches.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Relaunch") { Permissions.relaunch() }
                    .controlSize(.small)
            }
            Text("Already switched on in Settings? That entry is from an earlier build: select Macro Runner there, press −, then add it again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.12))
    }

    private func row(granted: Bool, title: String, detail: String, pane: Permissions.Pane) -> some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
            Text(title).fontWeight(.medium)
            Text(detail).foregroundStyle(.secondary)
            Spacer()
            if granted {
                Text("Allowed").foregroundStyle(.secondary)
            } else {
                Button("Open Settings…") { Permissions.request(pane) }
            }
        }
    }
}

struct ControlBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            Button {
                state.toggleRecording()
            } label: {
                Label(state.isRecording ? "Stop Recording" : "Record",
                      systemImage: state.isRecording ? "stop.fill" : "record.circle")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(state.isPlaying)
            .help("Record a new macro (⌃⌥R)")

            Button {
                state.togglePlayback()
            } label: {
                Label(state.isPlaying ? "Stop" : "Play",
                      systemImage: state.isPlaying ? "stop.fill" : "play.fill")
                    .frame(minWidth: 80)
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.isRecording || (!state.isPlaying && !state.canPlay))
            .help("Play the selected macro in the target app (⌃⌥P)")

            Spacer()

            Text(hint)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .controlSize(.large)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var hint: String {
        if state.isRecording {
            return "Use the target app now. Press ⌃⌥R or come back here to stop."
        }
        if state.targetApp == nil {
            return "Choose a target app to get started."
        }
        if state.selectedMacro == nil {
            return "Press Record, then use \(state.targetApp?.name ?? "the app")."
        }
        return ""
    }
}

struct SettingsForm: View {
    @EnvironmentObject var state: AppState
    let macro: Macro?

    private static let speeds: [Double] = [0.25, 0.5, 1, 1.5, 2, 4, 8]

    var body: some View {
        Form {
            Section("Target app") {
                Picker("Send input to", selection: $state.targetPID) {
                    Text("Choose an app…").tag(pid_t?.none)
                    ForEach(state.apps) { app in
                        Label {
                            Text(app.name)
                        } icon: {
                            if let icon = app.icon { Image(nsImage: icon) }
                        }
                        .tag(pid_t?.some(app.pid))
                    }
                }
            }

            if let macro {
                Section("Macro") {
                    TextField("Name", text: Binding(
                        get: { macro.name },
                        set: { state.rename(macro.id, to: $0) }
                    ))
                    LabeledContent("Length", value: "\(macro.events.count) events · \(formatDuration(macro.duration))")
                    LabeledContent("Recorded in", value: macro.targetAppName ?? "No specific app")
                }
            }

            Section {
                Picker("Mode", selection: $state.options.mode) {
                    Text("In the background").tag(PlaybackOptions.Mode.background)
                    Text("Bring app to front").tag(PlaybackOptions.Mode.foreground)
                }
                Toggle("Loop until stopped", isOn: $state.options.loopForever)
                LabeledContent("Repeat") {
                    HStack(spacing: 6) {
                        TextField("Repeat", value: $state.options.repeatCount, format: .number)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                        Stepper("Repeat", value: $state.options.repeatCount, in: 1...99_999)
                            .labelsHidden()
                        Text(state.options.repeatCount == 1 ? "time" : "times")
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(state.options.loopForever)
                Picker("Speed", selection: $state.options.speed) {
                    ForEach(Self.speeds, id: \.self) { speed in
                        Text(String(format: "%g×", speed)).tag(speed)
                    }
                }
                LabeledContent("Pause between runs") {
                    HStack(spacing: 6) {
                        Text(String(format: "%g s", state.options.loopDelay))
                            .monospacedDigit()
                        Stepper("Pause between runs", value: $state.options.loopDelay, in: 0...3_600, step: 0.5)
                            .labelsHidden()
                    }
                }
                .disabled(!state.options.loopForever && state.options.repeatCount <= 1)
                Toggle("Replay mouse movement", isOn: $state.options.includeMouseMoves)
                Toggle("Follow the window if it moved", isOn: $state.options.windowRelative)
            } header: {
                Text("Playback")
            } footer: {
                Text(modeNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }

    private var modeNote: String {
        switch state.options.mode {
        case .background:
            return "Clicks and keys go straight to the target app while it stays behind your other windows. If an app ignores them, as some games do, use “Bring app to front”."
        case .foreground:
            return "The target comes to the front and the macro uses your real keyboard and mouse, then you are returned to the app you were in. Switching apps stops playback."
        }
    }
}

struct EventTable: View {
    @EnvironmentObject var state: AppState
    let macro: Macro
    @State private var selected = Set<MacroEvent.ID>()

    var body: some View {
        Table(macro.events, selection: $selected) {
            TableColumn("Time") { (event: MacroEvent) in
                Text(String(format: "%.3f s", event.time))
                    .monospacedDigit()
            }
            .width(min: 64, ideal: 76, max: 96)
            TableColumn("Event") { (event: MacroEvent) in
                Label(event.title, systemImage: event.symbolName)
            }
            .width(min: 120, ideal: 140, max: 200)
            TableColumn("Details") { (event: MacroEvent) in
                Text(event.details)
                    .foregroundStyle(.secondary)
            }
        }
        .contextMenu(forSelectionType: MacroEvent.ID.self) { ids in
            if !ids.isEmpty {
                Button("Delete \(ids.count == 1 ? "Event" : "\(ids.count) Events")", role: .destructive) {
                    remove(ids)
                }
            }
        }
        .onDeleteCommand { remove(selected) }
    }

    private func remove(_ ids: Set<MacroEvent.ID>) {
        state.deleteEvents(ids, from: macro.id)
        selected.subtract(ids)
    }
}

struct GettingStarted: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Record a macro, then replay it into any app")
                .font(.title3.weight(.semibold))
            step(1, "Choose the app to control under **Target app**.")
            step(2, "Press **Record** (or ⌃⌥R) and use that app: type, click, drag, scroll.")
            step(3, "Press ⌃⌥R again to stop. The macro appears in the sidebar.")
            step(4, "Press **Play** (or ⌃⌥P). The app can stay behind your other windows while the macro runs.")
            Text("Recordings store every key you press as plain text on this Mac, so avoid recording passwords.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(text)
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var live: LiveStatus

    var body: some View {
        HStack(spacing: 10) {
            if state.isRecording {
                Circle()
                    .fill(Color.red)
                    .frame(width: 9, height: 9)
                Text("Recording · \(live.recordedCount) events")
            } else if state.isPlaying {
                ProgressView(value: min(max(live.playFraction, 0), 1))
                    .frame(width: 150)
                Text(runText)
                    .monospacedDigit()
                Text(state.status)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(state.status)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text("⌃⌥R record  ·  ⌃⌥P play / stop")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var runText: String {
        if state.options.loopForever { return "Run \(live.playRun)" }
        return "Run \(live.playRun) of \(max(state.options.repeatCount, 1))"
    }
}
