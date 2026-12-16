import XCTest
import FreefallClient
import FreefallCore
@testable import FreefallUI

@MainActor
final class RegentBridgeTests: XCTestCase {
    func testSnapshotProjectsRealStateWithoutConnecting() throws {
        let suite = "RegentBridgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = MemoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let state = AppState(store: defaults, memory: memory)
        state.status = .connected
        state.label = .working
        state.mode = .dryRun
        state.captureMode = .app
        state.privateApp = "FixtureApp"
        state.live = true
        state.tasks = [TaskRecord(id: "task", run: "session/1", title: "Dry run", state: "active", started: Date(), mode: "dry-run")]

        let store = RegentFreefallStore(state: state)

        XCTAssertEqual(store.snapshot.connection, "connected")
        XCTAssertEqual(store.snapshot.label, "working")
        XCTAssertEqual(store.snapshot.mode, "dry-run")
        XCTAssertTrue(store.snapshot.privateMode)
        XCTAssertTrue(store.snapshot.live)
        XCTAssertEqual(store.snapshot.tasks.map(\.id), ["session/1"])
        XCTAssertNil(state.session)
    }

    func testStopDoesNotCreateSessionOrCapture() {
        let suite = "RegentBridgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(store: defaults, memory: MemoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        let store = RegentFreefallStore(state: state)

        store.stop()

        XCTAssertNil(state.session)
        XCTAssertEqual(store.snapshot.connection, "off")
    }

    func testMCPRejectsShortTokensAndNeverExposesToken() {
        let suite = "RegentBridgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(store: defaults, memory: MemoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        let store = RegentFreefallStore(state: state)

        XCTAssertFalse(store.startMCP(port: 8766, token: "short"))
        XCTAssertEqual(store.mcpSnapshot.state, "failed")
        XCTAssertTrue(store.mcpSnapshot.detail.contains("32"))

        let token = String(repeating: "s", count: 64)
        defer { store.stopMCP() }
        _ = store.startMCP(port: 18766, token: token)
        XCTAssertFalse(String(describing: store.mcpSnapshot).contains(token))
        XCTAssertEqual(store.mcpSnapshot.port, 18766)
    }

    func testUpdateControllerIsWiredWithoutStartingNetwork() {
        let suite = "RegentBridgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(store: defaults, memory: MemoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        let store = RegentFreefallStore(state: state)

        store.configureUpdates()

        XCTAssertNotNil(state.openUpdate)
        XCTAssertNotNil(store.updates)
    }
}
