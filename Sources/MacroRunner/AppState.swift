import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A running app that can be chosen as the playback target.
struct TargetApp: Identifiable, Equatable {
    let pid: pid_t
    let name: String
    let bundleID: String?
    let icon: NSImage?

    var id: pid_t { pid }

    static func == (lhs: TargetApp, rhs: TargetApp) -> Bool {
        lhs.pid == rhs.pid && lhs.name == rhs.name
    }
}

struct AlertInfo: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Fast-changing counters, kept apart from `AppState` so that a progress tick
/// redraws only the status bar and not the whole window.
final class LiveStatus: ObservableObject {
    @Published var recordedCount = 0
    @Published var playRun = 0
    @Published var playFraction = 0.0
}

/// App-wide state and actions. Everything here runs on the main thread.
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var macros: [Macro] = []
    @Published var selection: UUID? {
        didSet { if selection != oldValue { syncTargetToSelection() } }
    }
    @Published var apps: [TargetApp] = []
    @Published var targetPID: pid_t?
    @Published var options: PlaybackOptions {
        didSet { if options != oldValue { saveOptions() } }
    }
    @Published private(set) var isRecording = false {
        didSet { updateActivity() }
    }
    @Published private(set) var isPlaying = false {
        didSet { updateActivity() }
    }
    @Published private(set) var status = "Ready"
    @Published private(set) var canPost = false
    @Published private(set) var canListen = false
    @Published var alert: AlertInfo?

    let live = LiveStatus()

    private let store = MacroStore()
    private let recorder = Recorder()
    private let player = Player()
    private var recordingTarget: TargetApp?
    private var observers: [NSObjectProtocol] = []
    private var permissionTimer: Timer?
    private var activity: NSObjectProtocol?

    private static let optionsKey = "playbackOptions"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.optionsKey),
           let saved = try? JSONDecoder().decode(PlaybackOptions.self, from: data) {
            options = saved
        } else {
            options = PlaybackOptions()
        }
        macros = store.loadAll()
        selection = macros.first?.id
        refreshApps()
        refreshPermissions()

        recorder.onCountChanged = { [weak self] count in
            self?.live.recordedCount = count
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshApps()
            })
        }
        observers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            self?.appActivated(note)
        })
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshPermissions()
        }
    }

    // MARK: - Derived state

    var selectedMacro: Macro? {
        guard let selection else { return nil }
        return macros.first { $0.id == selection }
    }

    var targetApp: TargetApp? {
        guard let targetPID else { return nil }
        return apps.first { $0.pid == targetPID }
    }

    var canPlay: Bool {
        guard let macro = selectedMacro else { return false }
        return !macro.events.isEmpty && targetApp != nil
    }

    // MARK: - Setup

    func registerHotKeys() {
        let center = HotKeyCenter.shared
        let record = center.register(
            id: 1, keyCode: AppHotKey.recordKeyCode, modifiers: AppHotKey.carbonModifiers
        ) { [weak self] in self?.toggleRecording() }
        let play = center.register(
            id: 2, keyCode: AppHotKey.playKeyCode, modifiers: AppHotKey.carbonModifiers
        ) { [weak self] in self?.togglePlayback() }
        if !record || !play {
            status = "Another app already uses ⌃⌥R or ⌃⌥P, so that shortcut is unavailable."
        }
    }

    /// Called as the app quits: keep an in-progress recording and make sure
    /// playback lets go of any held keys before the process exits.
    func shutdown() {
        if isRecording { stopRecording() }
        guard player.isPlaying else { return }
        player.stop()
        let deadline = Date().addingTimeInterval(0.6)
        while player.isPlaying, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    /// Macro Runner usually sits behind other windows while it works. Without
    /// this, macOS would put it into App Nap and stretch its timing.
    private func updateActivity() {
        let busy = isRecording || isPlaying
        if busy, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Recording or playing a macro"
            )
        } else if !busy, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }

    func refreshApps() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated }
            .map { app -> TargetApp in
                let icon = app.icon?.copy() as? NSImage
                icon?.size = NSSize(width: 16, height: 16)
                return TargetApp(
                    pid: app.processIdentifier,
                    name: app.localizedName ?? app.bundleIdentifier ?? "Process \(app.processIdentifier)",
                    bundleID: app.bundleIdentifier,
                    icon: icon
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if running != apps { apps = running }
        if let pid = targetPID, !running.contains(where: { $0.pid == pid }) {
            targetPID = nil
        }
        if targetPID == nil { syncTargetToSelection() }
    }

    /// For `--snapshot` only: shows the window as it looks with permissions missing.
    func showPermissionsMissingForSnapshot() {
        permissionTimer?.invalidate()
        canPost = false
        canListen = false
    }

    func refreshPermissions() {
        let post = Permissions.canPost
        let listen = Permissions.canListen
        if post != canPost { canPost = post }
        if listen != canListen { canListen = listen }
    }

    /// Points the target picker at the app the selected macro was recorded in, if it is running.
    private func syncTargetToSelection() {
        guard let bundleID = selectedMacro?.targetBundleID else { return }
        if targetApp?.bundleID == bundleID { return }
        if let match = apps.first(where: { $0.bundleID == bundleID }) {
            targetPID = match.pid
        }
    }

    // MARK: - Recording

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    func startRecording() {
        guard !isRecording, !isPlaying else { return }
        let target = targetApp
        refreshPermissions()
        guard canListen || canPost, recorder.start(targetPID: target?.pid) else {
            _ = CGRequestListenEventAccess()
            refreshPermissions()
            alert = AlertInfo(
                title: "macOS blocked recording",
                message: "Turn on Macro Runner under System Settings → Privacy & Security → Input Monitoring, then quit and reopen the app. If it is already on there, the entry is from an earlier build: remove it with − and add it again. Recording your keyboard and mouse isn't possible without it."
            )
            return
        }
        recordingTarget = target
        live.recordedCount = 0
        isRecording = true
        status = "Recording"
        if let target, let app = NSRunningApplication(processIdentifier: target.pid) {
            app.activate(options: [.activateAllWindows])
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        let events = recorder.stop()
        isRecording = false
        guard !events.isEmpty else {
            status = "Nothing was recorded."
            return
        }
        let macro = Macro(
            name: nextMacroName(),
            targetBundleID: recordingTarget?.bundleID,
            targetAppName: recordingTarget?.name,
            events: events
        )
        macros.insert(macro, at: 0)
        store.save(macro)
        selection = macro.id
        status = "Recorded \(events.count) events (\(formatDuration(macro.duration)))."
        NSApp.activate(ignoringOtherApps: true)
    }

    private func nextMacroName() -> String {
        var number = macros.count + 1
        while macros.contains(where: { $0.name == "Macro \(number)" }) { number += 1 }
        return "Macro \(number)"
    }

    // MARK: - Playback

    func togglePlayback() {
        if isPlaying { stopPlayback() } else { startPlayback() }
    }

    func startPlayback() {
        guard !isPlaying, !isRecording else { return }
        guard let macro = selectedMacro, !macro.events.isEmpty else {
            status = "Select a macro to play."
            return
        }
        guard let target = targetApp, let app = NSRunningApplication(processIdentifier: target.pid) else {
            status = "Choose a target app first."
            return
        }
        refreshPermissions()
        guard canPost else {
            _ = CGRequestPostEventAccess()
            alert = AlertInfo(
                title: "macOS blocked playback",
                message: "Turn on Macro Runner under System Settings → Privacy & Security → Accessibility. If it is already on there, the entry is from an earlier build: remove it with − and add it again. Sending keys and clicks to another app isn't possible without it."
            )
            return
        }

        isPlaying = true
        live.playRun = 1
        live.playFraction = 0
        status = "Playing “\(macro.name)” in \(target.name)"
        let macroName = macro.name
        let targetName = target.name

        player.play(
            macro: macro, app: app, options: options,
            progress: { [weak self] run, fraction in
                DispatchQueue.main.async {
                    self?.live.playRun = run
                    self?.live.playFraction = fraction
                }
            },
            completion: { [weak self] outcome in
                DispatchQueue.main.async {
                    self?.playbackEnded(outcome, macroName: macroName, targetName: targetName)
                }
            }
        )
    }

    func stopPlayback() {
        player.stop()
    }

    private func playbackEnded(_ outcome: Player.Outcome, macroName: String, targetName: String) {
        isPlaying = false
        live.playFraction = 0
        switch outcome {
        case .finished(let runs):
            status = "Finished “\(macroName)” in \(targetName): \(runs) run\(runs == 1 ? "" : "s")."
        case .stopped(let runs, let reason):
            status = "\(reason ?? "Stopped") after \(runs) complete run\(runs == 1 ? "" : "s")."
        case .failed(let message):
            status = message
            alert = AlertInfo(title: "Playback stopped", message: message)
        }
    }

    /// The player needs to know who is frontmost: in "bring to front" mode it
    /// stops the moment its input would go to some other app.
    private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        player.applicationActivated(pid: app.processIdentifier)
    }

    // MARK: - Editing macros

    private func update(_ id: UUID, _ change: (inout Macro) -> Void) {
        guard let index = macros.firstIndex(where: { $0.id == id }) else { return }
        change(&macros[index])
        store.save(macros[index])
    }

    func rename(_ id: UUID, to name: String) {
        update(id) { $0.name = name }
    }

    func deleteEvents(_ ids: Set<UUID>, from macroID: UUID) {
        guard !ids.isEmpty else { return }
        update(macroID) { macro in
            macro.events.removeAll { ids.contains($0.id) }
        }
    }

    func duplicate(_ id: UUID) {
        guard let original = macros.first(where: { $0.id == id }),
              let index = macros.firstIndex(where: { $0.id == id })
        else { return }
        var copy = original
        copy.id = UUID()
        copy.name = original.name + " copy"
        copy.createdAt = Date()
        macros.insert(copy, at: index + 1)
        store.save(copy)
        selection = copy.id
    }

    func deleteMacro(_ id: UUID) {
        guard let index = macros.firstIndex(where: { $0.id == id }) else { return }
        let name = macros[index].name
        macros.remove(at: index)
        store.delete(id)
        if selection == id {
            selection = macros.indices.contains(index) ? macros[index].id : macros.last?.id
        }
        status = "Moved “\(name)” to the Trash."
    }

    func exportMacro(_ id: UUID) {
        guard let macro = macros.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(macro.name).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MacroStore.encode(macro).write(to: url, options: .atomic)
            status = "Exported “\(macro.name)”."
        } catch {
            alert = AlertInfo(title: "Couldn't export", message: error.localizedDescription)
        }
    }

    func importMacro() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var macro = try MacroStore.decode(Data(contentsOf: url))
            macro.id = UUID()
            macro.events = Recorder.sanitize(macro.events)
            macros.insert(macro, at: 0)
            store.save(macro)
            selection = macro.id
            status = "Imported “\(macro.name)”."
        } catch {
            alert = AlertInfo(
                title: "Couldn't import",
                message: "That file isn't a Macro Runner macro."
            )
        }
    }

    private func saveOptions() {
        if let data = try? JSONEncoder().encode(options) {
            UserDefaults.standard.set(data, forKey: Self.optionsKey)
        }
    }
}
