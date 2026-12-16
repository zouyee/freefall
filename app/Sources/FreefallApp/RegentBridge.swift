import AppKit
import Combine
import FreefallClient
import FreefallCore
import SwiftUI

public struct RegentFreefallTask: Equatable, Sendable {
    public let id: String
    public let title: String
    public let state: String
    public let started: Date
    public let ended: Date?
    public let mode: String
    public let notes: [String]

    public init(id: String, title: String, state: String, started: Date, ended: Date?, mode: String, notes: [String]) {
        self.id = id
        self.title = title
        self.state = state
        self.started = started
        self.ended = ended
        self.mode = mode
        self.notes = notes
    }
}

public struct RegentFreefallSnapshot: Equatable, Sendable {
    public var connection: String
    public var label: String
    public var mode: String
    public var privateMode: Bool
    public var listening: Bool
    public var live: Bool
    public var liveDetail: String?
    public var tasks: [RegentFreefallTask]
    public var error: String?
    public var sendingText: String
    public var onboarded: Bool

    public init(connection: String, label: String, mode: String, privateMode: Bool, listening: Bool, live: Bool, liveDetail: String?, tasks: [RegentFreefallTask], error: String?, sendingText: String, onboarded: Bool) {
        self.connection = connection
        self.label = label
        self.mode = mode
        self.privateMode = privateMode
        self.listening = listening
        self.live = live
        self.liveDetail = liveDetail
        self.tasks = tasks
        self.error = error
        self.sendingText = sendingText
        self.onboarded = onboarded
    }
}

public struct RegentMCPSnapshot: Equatable, Sendable {
    public var state: String
    public var port: Int
    public var detail: String
    public var stdioCommand: String

    public init(state: String = "off", port: Int = 8766, detail: String = "Not running", stdioCommand: String = "freefall mcp") {
        self.state = state
        self.port = port
        self.detail = detail
        self.stdioCommand = stdioCommand
    }
}

@MainActor
public final class RegentFreefallStore: ObservableObject {
    public static let shared = RegentFreefallStore(state: .shared)

    @Published public private(set) var snapshot: RegentFreefallSnapshot
    @Published public private(set) var mcpSnapshot = RegentMCPSnapshot()
    public var openCommand: () -> Void = {}

    let state: AppState
    private var observer: AnyCancellable?
    private(set) var updates: UpdateController?
    private var mcpProcess: Process?
    private var windows: [String: NSWindow] = [:]
    private var hotkey: Hotkey?
    private var stopHotkey: Hotkey?
    private var openHotkey: Hotkey?
    private var started = false

    init(state: AppState) {
        self.state = state
        snapshot = Self.snapshot(state)
        observer = state.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    private static func snapshot(_ state: AppState) -> RegentFreefallSnapshot {
        let connection = switch state.status {
        case .off: "off"
        case .connecting: "connecting"
        case .connected: "connected"
        case .unreachable: "unreachable"
        }
        return RegentFreefallSnapshot(
            connection: connection,
            label: state.menuBarActivity.displayLabel.rawValue,
            mode: state.mode.rawValue,
            privateMode: state.captureMode == .app,
            listening: state.listening,
            live: state.live,
            liveDetail: state.liveDetail,
            tasks: state.tasks.map {
                RegentFreefallTask(id: $0.run ?? $0.id, title: $0.title, state: $0.state, started: $0.started, ended: $0.ended, mode: $0.mode, notes: $0.notes)
            },
            error: state.brainNote,
            sendingText: state.sendingText,
            onboarded: state.onboarded
        )
    }

    private func refresh() {
        snapshot = Self.snapshot(state)
    }

    public func start() {
        guard !started else { return }
        started = true
        state.overlay.model.visible = state.showBuddy
        state.overlay.model.followPointer = state.followCursor
        state.overlay.show()
        state.showDisclosure = { [weak self] in self?.openWindow("disclosure") }
        state.runOnboarding = { [weak self] in self?.openOnboarding() }
        state.shortcutsChanged = { [weak self] in self?.registerShortcuts() }
        configureUpdates()
        updates?.start()
        registerShortcuts()
        if state.onboarded { state.connect() } else { openOnboarding() }
    }

    public func connect() { state.connect() }
    public func stop() { state.stop() }

    func configureUpdates() {
        guard updates == nil else { return }
        let controller = UpdateController(state: state)
        state.openUpdate = { [weak controller] in controller?.menuAction() }
        updates = controller
    }

    public func startListening() { state.startListening() }
    public func stopListening() { state.stopListening() }
    public func openSettings() { openWindow("settings") }
    public func openHistory() { openWindow("history") }
    public func openOnboarding() { openWindow("onboarding") }

    @discardableResult
    public func startMCP() -> Bool {
        let token: String
        if let saved = KeychainStore.read(account: "FREEFALL_MCP_TOKEN") {
            token = saved
        } else {
            token = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            guard KeychainStore.save(token, account: "FREEFALL_MCP_TOKEN") else {
                mcpSnapshot = RegentMCPSnapshot(state: "failed", detail: "Could not save the MCP token in Keychain")
                return false
            }
        }
        return startMCP(port: mcpSnapshot.port, token: token)
    }

    @discardableResult
    public func startMCP(port: Int, token: String) -> Bool {
        guard (1024...65535).contains(port), token.count >= 32, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            mcpSnapshot = RegentMCPSnapshot(state: "failed", port: port, detail: "Use a loopback port and a 32+ character printable token")
            return false
        }
        if let mcpProcess, mcpProcess.isRunning { return true }
        do {
            let command = try BrainProcess.tool(["mcp", "--http", "127.0.0.1:\(port)"])
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command.executable)
            process.arguments = command.arguments
            var environment = ProcessInfo.processInfo.environment
            environment["FREEFALL_MCP_TOKEN"] = token
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            let log = BrainProcess.defaultLogURL.deletingLastPathComponent().appendingPathComponent("mcp.log")
            FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let handle = try FileHandle(forWritingTo: log)
            process.standardOutput = handle
            process.standardError = handle
            process.terminationHandler = { [weak self, weak process] _ in
                Task { @MainActor in
                    guard let self, let process, self.mcpProcess === process else { return }
                    self.mcpProcess = nil
                    self.mcpSnapshot = RegentMCPSnapshot(state: "failed", port: port, detail: "MCP stopped with exit code \(process.terminationStatus). See \(log.path)")
                }
            }
            try process.run()
            mcpProcess = process
            mcpSnapshot = RegentMCPSnapshot(state: "running", port: port, detail: "http://127.0.0.1:\(port)/mcp · token saved in Keychain")
            return true
        } catch {
            mcpSnapshot = RegentMCPSnapshot(state: "failed", port: port, detail: "Could not start MCP: \(error.localizedDescription)")
            return false
        }
    }

    public func stopMCP() {
        guard let process = mcpProcess else {
            mcpSnapshot = RegentMCPSnapshot(port: mcpSnapshot.port)
            return
        }
        process.terminationHandler = nil
        if process.isRunning { process.terminate() }
        mcpProcess = nil
        mcpSnapshot = RegentMCPSnapshot(port: mcpSnapshot.port)
    }

    private func openWindow(_ name: String) {
        if let window = windows[name] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = AppWindows.make(name, state: state) { [weak self] in
            self?.windows[name]?.close()
            if name != "disclosure" { self?.state.connect() }
        }
        window.isReleasedWhenClosed = false
        window.center()
        windows[name] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func registerShortcuts() {
        hotkey = nil
        stopHotkey = nil
        openHotkey = nil
        var taken: [String] = []
        let talk = state.companion.talk
        let h = Hotkey(id: 11, keyCode: UInt32(talk.keyCode), modifiers: talk.carbonModifiers,
                       down: { [weak self] in self?.state.startListening() },
                       up: { [weak self] in self?.state.stopListening() })
        if h.registered { hotkey = h } else { taken.append(talk.display) }
        if let stop = state.companion.stop {
            let s = Hotkey(id: 12, keyCode: UInt32(stop.keyCode), modifiers: stop.carbonModifiers,
                           down: { [weak self] in self?.state.stop() }, up: {})
            if s.registered { stopHotkey = s } else { taken.append(stop.display) }
        }
        if let open = state.companion.open {
            let o = Hotkey(id: 13, keyCode: UInt32(open.keyCode), modifiers: open.carbonModifiers,
                           down: { [weak self] in self?.openCommand() }, up: {})
            if o.registered { openHotkey = o } else { taken.append(open.display) }
        }
        state.shortcutNote = taken.isEmpty ? nil : "\(taken.joined(separator: " and ")) is already used by another app. Pick another shortcut."
    }

    public func shutdown() {
        stopMCP()
        hotkey = nil
        stopHotkey = nil
        openHotkey = nil
        state.session?.close()
        state.brain.stop()
        state.overlay.hide()
        for window in windows.values { window.close() }
        windows.removeAll()
        started = false
    }
}

@MainActor
public struct FreefallCommandView: View {
    @ObservedObject public var store: RegentFreefallStore
    @MainActor public init(store: RegentFreefallStore) { self.store = store }
    public var body: some View {
        PopoverView(state: store.state, openSettings: store.openSettings, openHistory: store.openHistory)
    }
}

@MainActor
public struct FreefallSettingsView: View {
    @ObservedObject public var store: RegentFreefallStore
    @MainActor public init(store: RegentFreefallStore) { self.store = store }
    public var body: some View { SettingsView(state: store.state) }
}

@MainActor
public struct FreefallHistoryView: View {
    @ObservedObject public var store: RegentFreefallStore
    @MainActor public init(store: RegentFreefallStore) { self.store = store }
    public var body: some View { HistoryView(state: store.state) }
}

@MainActor
public struct FreefallOnboardingView: View {
    @ObservedObject public var store: RegentFreefallStore
    @MainActor public init(store: RegentFreefallStore) { self.store = store }
    public var body: some View {
        OnboardingView(state: store.state, finish: store.openSettings)
    }
}
