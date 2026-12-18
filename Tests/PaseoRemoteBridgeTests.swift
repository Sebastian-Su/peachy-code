import XCTest
@testable import PeachyPet

final class PaseoRemoteBridgeTests: XCTestCase {
    private func turn(provider: String = "codex", status: String = "idle",
                      lastMessage: String? = "All checks passed.") -> PaseoRemoteBridge.RemoteTurn {
        PaseoRemoteBridge.RemoteTurn(serverId: "srv_mini", host: "MacMini", agentId: "a1", provider: provider,
                                    title: "Merge regression", cwd: "/Users/someone/project", status: status,
                                    lastMessage: lastMessage)
    }

    func testDecodesBridgeLines() throws {
        let line = #"{"type":"turn_ended","serverId":"srv_mini","host":"MacMini","agentId":"a1","provider":"codex","title":"Merge regression","cwd":"/Users/someone/project","status":"idle","lastMessage":"All checks passed."}"#
        XCTAssertEqual(PaseoRemoteBridge.decode(line: Data(line.utf8)), .turnEnded(turn()))

        let hosts = #"{"type":"hosts","hosts":[{"label":"Win 360","status":"online","watching":true}]}"#
        XCTAssertEqual(PaseoRemoteBridge.decode(line: Data(hosts.utf8)),
                       .hosts([.init(label: "Win 360", status: "online", watching: true)]))
        XCTAssertEqual(PaseoRemoteBridge.decode(line: Data(#"{"type":"connected","serverId":"srv"}"#.utf8)), .connected)
        XCTAssertNil(PaseoRemoteBridge.decode(line: Data("not json".utf8)))
    }

    func testRemoteTurnBecomesStopOfItsEngine() {
        let codex = PaseoRemoteBridge.event(for: turn())
        XCTAssertEqual(codex.eventType, .stop)
        XCTAssertEqual(codex.agentSource, .codex)
        XCTAssertEqual(codex.sessionId, "paseo-remote-a1")
        XCTAssertEqual(codex.originator, "MacMini")
        XCTAssertEqual(codex.projectName, "project")
        XCTAssertEqual(codex.lastAssistantMessage, "All checks passed.")

        XCTAssertEqual(PaseoRemoteBridge.event(for: turn(provider: "claude")).agentSource, .claudeCode)
        XCTAssertEqual(PaseoRemoteBridge.event(for: turn(provider: "claude/anthropic/opus")).agentSource, .claudeCode)
        XCTAssertEqual(PaseoRemoteBridge.event(for: turn(status: "error")).eventType, .stopFailure)
    }

    func testRemoteSessionShowsHostThenTitleAndOpensInPaseo() throws {
        let store = SessionStore()
        for provider in ["codex", "claude"] {
            let remote = turn(provider: provider)
            let event = PaseoRemoteBridge.event(for: remote)
            let sessionId = try XCTUnwrap(event.sessionId)
            store.recordEvent(event)
            store.assignHost(PaseoRemoteBridge.host(for: remote), toSession: sessionId)
            store.updateMetadata(PaseoRemoteBridge.metadata(for: remote, sessionId: sessionId))
            // A later turn of the same agent must not demote the host.
            store.recordEvent(event)

            let session = try XCTUnwrap(store.sessions.first { $0.id == sessionId })
            XCTAssertEqual(session.host, .paseo(agentId: "a1", serverId: "srv_mini"), provider)
            XCTAssertEqual(session.displayProjectName, "MacMini", provider)
            XCTAssertEqual(session.displaySessionTitle, "Merge regression", provider)
            XCTAssertEqual(session.focusAppBundleId, PaseoRegistry.bundleId, provider)
            XCTAssertTrue(session.isRemote, provider)
            XCTAssertEqual(SessionRoute(session: session).destination, .paseo, provider)

            var opened: URL?
            IDETerminalFocus.focusSession(session, urlOpener: { opened = $0; return true })
            XCTAssertEqual(opened?.absoluteString, "paseo://h/srv_mini/agent/a1", provider)
        }
    }

    @MainActor
    func testRemoteHostIsAppliedBeforeTheCompletionIsAnnounced() async throws {
        let events = EventStore(); events.clear()
        let sessions = SessionStore()
        defer { sessions.stopTimers() }
        let notifications = NotificationStore()
        let processor = EventProcessor(eventStore: events, sessionStore: sessions,
                                       notificationStore: notifications, notificationService: .shared)
        let remote = turn()
        let event = PaseoRemoteBridge.event(for: remote)
        let sessionId = try XCTUnwrap(event.sessionId)
        var announcedEarly: Bool?
        await processor.process(event) {
            announcedEarly = notifications.notifications.contains { $0.sessionId == sessionId }
            sessions.assignHost(PaseoRemoteBridge.host(for: remote), toSession: sessionId)
        }
        XCTAssertEqual(announcedEarly, false)
        XCTAssertTrue(notifications.notifications.contains { $0.sessionId == sessionId })
        XCTAssertEqual(sessions.sessions.first { $0.id == sessionId }?.host, PaseoRemoteBridge.host(for: remote))
    }

    /// A remote agent only reports turn ends, so its next turn end must bring back a session
    /// that was hidden after the previous one.
    func testNextRemoteTurnReactivatesAHiddenSession() throws {
        let store = SessionStore()
        defer { store.stopTimers() }
        let event = PaseoRemoteBridge.event(for: turn())
        let sessionId = try XCTUnwrap(event.sessionId)
        store.recordEvent(event)
        store.recordEvent(AgentEvent(hookEventName: HookEventType.sessionEnd.rawValue, sessionId: sessionId))
        XCTAssertFalse(store.activeSessions.contains { $0.id == sessionId })

        store.recordEvent(PaseoRemoteBridge.event(for: turn()))
        let session = try XCTUnwrap(store.activeSessions.first { $0.id == sessionId })
        XCTAssertEqual(session.phase, .idle)
        XCTAssertNotNil(session.idleUntil, "it hides again after the usual idle period")

        // A local Stop for an ended session stays a stale event.
        let local = "local-\(UUID().uuidString)"
        store.recordEvent(AgentEvent(hookEventName: "Stop", sessionId: local, client: "codex-cli"))
        store.recordEvent(AgentEvent(hookEventName: HookEventType.sessionEnd.rawValue, sessionId: local, client: "codex-cli"))
        store.recordEvent(AgentEvent(hookEventName: "Stop", sessionId: local, client: "codex-cli"))
        XCTAssertFalse(store.activeSessions.contains { $0.id == local })
    }

    func testInboxProjectNamesTheRemoteHost() throws {
        let store = SessionStore()
        defer { store.stopTimers() }
        let remote = turn()
        let event = PaseoRemoteBridge.event(for: remote)
        let sessionId = try XCTUnwrap(event.sessionId)
        store.recordEvent(event)
        store.assignHost(PaseoRemoteBridge.host(for: remote), toSession: sessionId)
        store.updateMetadata(PaseoRemoteBridge.metadata(for: remote, sessionId: sessionId))
        XCTAssertEqual(store.sessions.first { $0.id == sessionId }?.inboxProjectLabel, "MacMini · project")

        store.recordEvent(AgentEvent(hookEventName: "Stop", sessionId: "local", cwd: "/Users/u/masko-code", client: "codex-cli"))
        XCTAssertEqual(store.sessions.first { $0.id == "local" }?.inboxProjectLabel, "masko-code")
    }

    func testRemoteTurnStartShowsTheSessionRunning() throws {
        let line = #"{"type":"turn_started","serverId":"srv_mini","host":"MacMini","agentId":"a1","provider":"claude","title":"Merge regression","cwd":"/Users/someone/project","status":"running"}"#
        let started = PaseoRemoteBridge.RemoteTurn(serverId: "srv_mini", host: "MacMini", agentId: "a1", provider: "claude",
                                                   title: "Merge regression", cwd: "/Users/someone/project",
                                                   status: "running", lastMessage: nil)
        XCTAssertEqual(PaseoRemoteBridge.decode(line: Data(line.utf8)), .turnStarted(started))

        let event = PaseoRemoteBridge.event(for: started)
        XCTAssertEqual(event.eventType, .userPromptSubmit)
        XCTAssertFalse(SessionResultPlugin.accepts(event))

        let store = SessionStore()
        defer { store.stopTimers() }
        let sessionId = try XCTUnwrap(event.sessionId)
        store.recordEvent(PaseoRemoteBridge.event(for: turn(provider: "claude")))
        store.recordEvent(AgentEvent(hookEventName: HookEventType.sessionEnd.rawValue, sessionId: sessionId))
        store.recordEvent(event)
        let session = try XCTUnwrap(store.activeSessions.first { $0.id == sessionId })
        XCTAssertEqual(session.phase, .running)
        XCTAssertNil(session.firstUserPrompt)
    }

    /// A remote turn sends nothing between its start and end, and has no local process or
    /// transcript, so silence must not end it while it is still running.
    func testLongRemoteTurnIsNotEndedBySilence() {
        let store = SessionStore(idleRetentionDuration: 300)
        defer { store.stopTimers() }
        store.autoHideInactiveSessions = true
        let twoHoursAgo = Date(timeIntervalSinceNow: -7200)
        var session = AgentSession(id: "paseo-remote-a1", projectDir: nil, projectName: nil, agentSource: .claudeCode,
                                   status: .active, phase: .running, eventCount: 1,
                                   startedAt: twoHoursAgo, lastEventAt: twoHoursAgo)
        session.host = .paseo(agentId: "a1", serverId: "srv_mini")
        store.injectSessionForTesting(session)

        store.applyReconciliation(hasAssistantProcess: true)
        store.applyReconciliation(hasAssistantProcess: false)
        store.expireIdleSessions()
        store.runStartupMigration()

        let kept = store.sessions.first { $0.id == session.id }
        XCTAssertEqual(kept?.status, .active)
        XCTAssertEqual(kept?.phase, .running)
    }

    /// A remote agent asking a question keeps running; the bridge reports the question, and the
    /// session waits for input until the next turn start (the question was answered).
    func testRemoteQuestionPutsTheRunningSessionInWaitingInput() throws {
        let line = #"{"type":"input_needed","serverId":"srv_mini","host":"MacMini","agentId":"a1","provider":"claude","title":"Merge regression","cwd":"/Users/someone/project","status":"running","question":"Which commands?"}"#
        let waiting = PaseoRemoteBridge.RemoteTurn(serverId: "srv_mini", host: "MacMini", agentId: "a1", provider: "claude",
                                                   title: "Merge regression", cwd: "/Users/someone/project",
                                                   status: "running", lastMessage: nil, question: "Which commands?")
        XCTAssertEqual(PaseoRemoteBridge.decode(line: Data(line.utf8)), .inputNeeded(waiting))

        let event = PaseoRemoteBridge.inputNeededEvent(for: waiting)
        XCTAssertEqual(event.eventType, .notification)
        XCTAssertEqual(event.notificationType, "idle_prompt")
        XCTAssertEqual(event.message, "Which commands?")
        XCTAssertFalse(SessionResultPlugin.accepts(event))

        let store = SessionStore()
        defer { store.stopTimers() }
        let sessionId = try XCTUnwrap(event.sessionId)
        store.recordEvent(PaseoRemoteBridge.event(for: turn(provider: "claude", status: "running")))
        store.assignHost(.paseo(agentId: "a1", serverId: "srv_mini"), toSession: sessionId)
        store.recordEvent(event)
        XCTAssertEqual(store.activeSessions.first { $0.id == sessionId }?.phase, .waitingInput)

        store.recordEvent(PaseoRemoteBridge.event(for: turn(provider: "claude", status: "running")))
        XCTAssertEqual(store.activeSessions.first { $0.id == sessionId }?.phase, .running)

        // A local idle prompt during a running turn still leaves the session running.
        let local = "local-\(UUID().uuidString)"
        store.recordEvent(AgentEvent(hookEventName: "UserPromptSubmit", sessionId: local, client: "claude-code"))
        store.recordEvent(AgentEvent(hookEventName: HookEventType.notification.rawValue, sessionId: local,
                                     notificationType: "idle_prompt"))
        XCTAssertEqual(store.activeSessions.first { $0.id == local }?.phase, .running)
    }

    /// Only a remote turn still in progress is spared; a finished one ages out like a local session.
    func testFinishedRemoteSessionIsStillEndedWhenStale() {
        let store = SessionStore(idleRetentionDuration: 300)
        defer { store.stopTimers() }
        store.autoHideInactiveSessions = false
        let twoHoursAgo = Date(timeIntervalSinceNow: -7200)
        func remote(_ id: String, _ phase: AgentSession.Phase) -> AgentSession {
            var session = AgentSession(id: id, projectDir: nil, projectName: nil, agentSource: .claudeCode,
                                       status: .active, phase: phase, eventCount: 1,
                                       startedAt: twoHoursAgo, lastEventAt: twoHoursAgo)
            session.host = .paseo(agentId: id, serverId: "srv_mini")
            return session
        }
        store.injectSessionForTesting(remote("paseo-remote-idle", .idle))
        store.injectSessionForTesting(remote("paseo-remote-asking", .waitingInput))

        store.applyReconciliation(hasAssistantProcess: true)

        XCTAssertEqual(store.sessions.first { $0.id == "paseo-remote-idle" }?.status, .ended)
        XCTAssertEqual(store.sessions.first { $0.id == "paseo-remote-asking" }?.status, .active)
    }

    func testDecodesTheLiveAgentListOfAHost() {
        let line = #"{"type":"agents","serverId":"srv_mini","host":"MacMini","agentIds":["a1","a2"],"workingAgentIds":["a2"]}"#
        XCTAssertEqual(PaseoRemoteBridge.decode(line: Data(line.utf8)),
                       .agents(.init(serverId: "srv_mini", host: "MacMini", agentIds: ["a1", "a2"], workingAgentIds: ["a2"])))
    }

    /// Paseo drops an agent from the host when it is archived or deleted. A session still
    /// marked active for an agent that is gone must end instead of running forever.
    func testRemoteSessionEndsWhenItsAgentIsGone() throws {
        let store = SessionStore()
        defer { store.stopTimers() }
        let gone = AgentSession(id: "paseo-remote-gone", projectDir: nil, projectName: nil, agentSource: .codex,
                                status: .active, phase: .running, eventCount: 1,
                                startedAt: Date(timeIntervalSinceNow: -7200), lastEventAt: Date(timeIntervalSinceNow: -7200))
        var goneSession = gone
        goneSession.host = .paseo(agentId: "gone", serverId: "srv_mini")
        store.injectSessionForTesting(goneSession)

        var otherHost = AgentSession(id: "paseo-remote-gone-other", projectDir: nil, projectName: nil, agentSource: .codex,
                                     status: .active, phase: .running, eventCount: 1,
                                     startedAt: Date(timeIntervalSinceNow: -7200), lastEventAt: Date(timeIntervalSinceNow: -7200))
        otherHost.host = .paseo(agentId: "gone", serverId: "srv_other")
        store.injectSessionForTesting(otherHost)

        store.reconcileRemoteAgents(serverId: "srv_mini", agentIds: ["a1"], workingAgentIds: [])

        let ended = try XCTUnwrap(store.sessions.first { $0.id == "paseo-remote-gone" })
        XCTAssertEqual(ended.status, .ended)
        XCTAssertEqual(ended.phase, .idle)
        // The same agent id on another host is untouched.
        let other = try XCTUnwrap(store.sessions.first { $0.id == "paseo-remote-gone-other" })
        XCTAssertEqual(other.status, .active)
        XCTAssertEqual(other.phase, .running)
    }

    /// A session that still exists on the host follows the host's view: working keeps or shows
    /// it running, idle settles it, and a question left waiting is not overwritten.
    func testRemoteSessionFollowsTheLiveAgentStatus() throws {
        let store = SessionStore()
        defer { store.stopTimers() }
        func remote(_ id: String, _ phase: AgentSession.Phase) -> AgentSession {
            var session = AgentSession(id: "paseo-remote-\(id)", projectDir: nil, projectName: nil, agentSource: .claudeCode,
                                       status: .active, phase: phase, eventCount: 1,
                                       startedAt: Date(timeIntervalSinceNow: -7200), lastEventAt: Date(timeIntervalSinceNow: -7200))
            session.host = .paseo(agentId: id, serverId: "srv_mini")
            store.injectSessionForTesting(session)
            return session
        }
        _ = remote("idle-stale", .running)
        _ = remote("working-stale", .idle)
        _ = remote("asking", .waitingInput)

        store.reconcileRemoteAgents(serverId: "srv_mini", agentIds: ["idle-stale", "working-stale", "asking"],
                                    workingAgentIds: ["working-stale", "asking"])

        func phase(_ id: String) -> AgentSession.Phase? {
            store.sessions.first { $0.id == "paseo-remote-\(id)" }?.phase
        }
        XCTAssertEqual(phase("idle-stale"), .idle)
        XCTAssertEqual(phase("working-stale"), .running)
        XCTAssertEqual(phase("asking"), .waitingInput)
    }

    func testOnlyAgentsOnAnotherHostAreRemote() {
        var session = AgentSession(id: "s", projectDir: nil, projectName: nil, agentSource: .codex, status: .active,
                                   phase: .idle, eventCount: 1, startedAt: Date(), lastEventAt: Date())
        XCTAssertFalse(session.isRemote)
        session.host = .paseo(agentId: "a1")
        XCTAssertFalse(session.isRemote)
        session.host = .paseo(agentId: "a1", serverId: "srv_mini")
        XCTAssertTrue(session.isRemote)
    }

    func testLocalPaseoHostSavedBeforeRemoteHostsStillDecodes() throws {
        let saved = Data(#"{"paseo":{"agentId":"a1"}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(SessionHost.self, from: saved), .paseo(agentId: "a1"))
    }

    @MainActor
    func testRemoteResultIsAlwaysShownInThePanel() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "PeachyPetPaseoRemote-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let tool = directory.appendingPathComponent("tool")
        try "#!/bin/bash\ncat > /dev/null\nprintf '全部检查通过。'\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)

        let plugin = SessionResultPlugin(defaults: defaults)
        plugin.save(.init(backend: .executable, executablePath: tool.path, destination: .agent), for: .codex)
        let delivered = expectation(description: "result delivered")
        var received: (SessionResultReport, SessionResultPlugin.Destination)?
        plugin.onResult = { report, destination in
            received = (report, destination)
            delivered.fulfill()
        }

        let event = PaseoRemoteBridge.event(for: turn())
        XCTAssertTrue(SessionResultPlugin.accepts(event))
        // A remote session has no pending Stop hook to continue, so nothing is returned to it.
        XCTAssertNil(plugin.receive(event, allowsContinuation: false))
        await fulfillment(of: [delivered], timeout: 10)
        XCTAssertEqual(received?.1, .panel)
        XCTAssertEqual(received?.0.markdown, "全部检查通过。")
    }
}
