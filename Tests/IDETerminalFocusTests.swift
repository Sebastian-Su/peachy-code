import Foundation
import XCTest
@testable import PeachyPet

final class IDETerminalFocusTests: XCTestCase {
    func testCodexDesktopSessionOpensExactThreadDeepLink() {
        let threadId = "019f8008-7c42-71f3-b479-13be677e97e4"
        var session = AgentSession(
            id: threadId,
            projectDir: "/Users/test/project",
            projectName: "project",
            agentSource: .codex,
            status: .active,
            eventCount: 1,
            startedAt: Date(),
            lastEventAt: Date()
        )
        session.host = .codexDesktop

        var openedURL: URL?
        IDETerminalFocus.focusSession(session) { url in
            openedURL = url
            return true
        }

        XCTAssertEqual(openedURL?.absoluteString, "codex://threads/\(threadId)")
    }
    func testPaseoSessionOpensPaseoAgentInsteadOfCodexThread() throws {
        let threadId = "01a144a2-7eee-7de0-a2c1-0cdfcae827ab"
        let root = try makePaseoRoot(serverId: "srv_test", agents: [
            "13f0af73-3bfc-4245-84c4-636f7eaa07d3": threadId,
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = PaseoRegistry(root: root)

        var session = AgentSession(
            id: threadId, projectDir: "/Users/test/AIIG", projectName: "AIIG", agentSource: .codex,
            status: .active, eventCount: 1, startedAt: Date(), lastEventAt: Date()
        )
        session.host = .paseo(agentId: "13f0af73-3bfc-4245-84c4-636f7eaa07d3")

        var openedURL: URL?
        IDETerminalFocus.focusSession(session, paseo: registry) { url in
            openedURL = url
            return true
        }

        XCTAssertEqual(openedURL?.absoluteString, "paseo://h/srv_test/agent/13f0af73-3bfc-4245-84c4-636f7eaa07d3")
    }

    /// Finding a Codex session's terminal runs ps/lsof per Codex process; it must not block the
    /// main thread, and the jump still uses what it finds.
    func testCodexTerminalLookupRunsOffTheMainThread() {
        let session = AgentSession(
            id: "01a22b85-0893-7ee0-ae90-1ea555dce512", projectDir: "/tmp", projectName: "tmp",
            agentSource: .codex, status: .active, eventCount: 1, startedAt: Date(), lastEventAt: Date()
        )
        let release = DispatchSemaphore(value: 0)
        let looked = expectation(description: "terminal lookup ran")
        let focused = expectation(description: "focus used the lookup result")
        var lookupOnMain: Bool?
        var target: (Int?, Int?)?

        IDETerminalFocus.focusSession(session, urlOpener: { _ in false }, resolveCodexTerminal: { dir in
            lookupOnMain = Thread.isMainThread
            XCTAssertEqual(dir, "/tmp")
            looked.fulfill()
            release.wait()
            return CodexInteractiveBridge.TerminalContext(terminalPid: 42, shellPid: 43)
        }, focusTerminal: { terminalPid, shellPid in
            XCTAssertTrue(Thread.isMainThread)
            target = (terminalPid, shellPid)
            focused.fulfill()
        })
        // Returned while the lookup is still blocked.
        wait(for: [looked], timeout: 2)
        XCTAssertNil(target)
        release.signal()
        wait(for: [focused], timeout: 2)

        XCTAssertEqual(lookupOnMain, false)
        XCTAssertEqual(target?.0, 42)
        XCTAssertEqual(target?.1, 43)
    }

    /// A known client with no focus target does nothing rather than open the wrong app.
    func testOtherHostOpensNothing() {
        var session = AgentSession(
            id: "019fbaoc-0000-7000-8000-000000000001", projectDir: "/Users/test/p", projectName: "p",
            agentSource: .codex, status: .active, eventCount: 1, startedAt: Date(), lastEventAt: Date()
        )
        session.host = .other(originator: "baocut")

        var opened = false
        IDETerminalFocus.focusSession(session) { _ in
            opened = true
            return true
        }

        XCTAssertFalse(opened)
        XCTAssertNil(session.focusAppBundleId)
    }

    /// The store gives a session found in Paseo's registry a Paseo host at creation.
    func testStoreAssignsPaseoHostFromRegistry() throws {
        let threadId = "01a144a2-7eee-7de0-a2c1-0cdfcae827ab"
        let root = try makePaseoRoot(serverId: "srv_test", agents: ["agent-1": threadId])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(hostResolver: SessionHostResolver(paseo: PaseoRegistry(root: root)))
        defer { store.stopTimers() }

        store.recordEvent(AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue, sessionId: threadId, cwd: "/Users/test/AIIG",
            source: "vscode", client: AgentEvent.codexJSONLClient, originator: "codex_cli_rs"
        ))

        XCTAssertEqual(store.sessions.first(where: { $0.id == threadId })?.host, .paseo(agentId: "agent-1"))
    }

    func testRegistryMissesUnknownSessionAndMissingDirectory() throws {
        let root = try makePaseoRoot(serverId: "srv_test", agents: ["a1": "known-session"])
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertNotNil(PaseoRegistry(root: root).agent(forSession: "known-session"))
        XCTAssertNil(PaseoRegistry(root: root).agent(forSession: "terminal-session"))
        XCTAssertNil(PaseoRegistry(root: root.appendingPathComponent("absent")).agent(forSession: "known-session"))
    }

    /// Writes a minimal ~/.paseo layout: server-id plus one record per agent id -> session id.
    private func makePaseoRoot(serverId: String, agents: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("paseo-\(UUID().uuidString)")
        let project = root.appendingPathComponent("agents/Users-test-AIIG")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try serverId.write(to: root.appendingPathComponent("server-id"), atomically: true, encoding: .utf8)
        for (agentId, sessionId) in agents {
            let record: [String: Any] = [
                "id": agentId, "provider": "codex",
                "runtimeInfo": ["provider": "codex", "sessionId": sessionId],
            ]
            try JSONSerialization.data(withJSONObject: record)
                .write(to: project.appendingPathComponent("\(agentId).json"))
        }
        return root
    }
}

