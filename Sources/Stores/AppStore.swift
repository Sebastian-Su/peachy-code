import AppKit
import Foundation

@Observable
final class AppStore {
    struct AssistantEventIngestionStatus {
        let isActive: Bool
        let text: String
    }

    let eventBus = PeachyEventBus()
    let claudeCodeAdapter = ClaudeCodeAdapter()
    let copilotAdapter = CopilotAdapter()
    let codexAdapter = CodexAdapter()
    let serviceStore = ServiceStore()
    let eventStore = EventStore()
    let sessionStore = SessionStore()
    let notificationStore = NotificationStore()
    let notificationService = NotificationService.shared
    let pendingPermissionStore = PendingPermissionStore()
    let mascotStore = MascotStore()
    /// OpenPets and Petdex lists for "Browse more".
    let spriteCatalog = SpriteCatalog()
    /// Petdex sheets fetched only to preview a pet.
    let spritePreviews = SpritePreviewCache()
    let mascotProjectStore = MascotProjectStore()
    let mediaProviderSettings = MediaProviderSettingsStore()
    let hotkeyManager = GlobalHotkeyManager()
    let sessionSwitcherStore = SessionSwitcherStore()
    let sessionFinishedStore = SessionFinishedStore()
    let sessionResultPlugin = SessionResultPlugin()
    let sessionResults = SessionResultStore()
    var sessionResultHUDAvailable = false
    let paseoRemoteBridge = PaseoRemoteBridge()

    /// Shows turn completions from hosts connected to the local Paseo daemon. Off by default.
    var isPaseoRemoteEnabled: Bool = UserDefaults.standard.bool(forKey: "paseoRemoteEventsEnabled") {
        didSet {
            UserDefaults.standard.set(isPaseoRemoteEnabled, forKey: "paseoRemoteEventsEnabled")
            guard isRunning else { return }
            if isPaseoRemoteEnabled {
                paseoRemoteBridge.start()
            } else {
                paseoRemoteBridge.stop()
            }
        }
    }
    let approvalHistoryStore = ApprovalHistoryStore()

    private(set) var eventProcessor: EventProcessor!
    private(set) var isReady = false
    private(set) var isRunning = false
    private var lastReconcileDate: Date = .distantPast
    @ObservationIgnored
    private var sessionMetadataMonitor: SessionMetadataMonitor!

    /// Cached IDE detection results — survives across SettingsView recreations.
    /// Updated by SettingsView.task and install/uninstall actions.
    var cachedIDEStatuses: [ExtensionInstaller.IDEStatus] = []

    /// Convenience access to the Claude Code local server for UI status indicators
    var localServer: LocalServer { claudeCodeAdapter.localServer }

    /// Called when an agent event is received - wire to OverlayManager.handleEvent
    var onEventForOverlay: ((AgentEvent) -> Void)?

    /// Whether global system-level shortcuts (Cmd+M / Cmd+1-9 / etc.) are enabled.
    /// This controls whether the CGEvent tap is active.
    var areHotkeysEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "areHotkeysEnabled") != nil {
            return UserDefaults.standard.bool(forKey: "areHotkeysEnabled")
        }
        // Default to true for existing users.
        return true
    }() {
        didSet {
            UserDefaults.standard.set(areHotkeysEnabled, forKey: "areHotkeysEnabled")
            if areHotkeysEnabled {
                if hasCompletedOnboarding {
                    hotkeyManager.start()
                }
            } else {
                hotkeyManager.stop()
            }
        }
    }
    /// Called when a custom input is received via POST /input
    var onInputForOverlay: ((String, ConditionValue) -> Void)?
    /// Called when session phases change outside of events (e.g. interrupt detection via transcript)
    var onRefreshOverlay: (() -> Void)?
    /// Called when the session-finished toast appears/dismisses — trigger panel reposition
    var onToastChanged: (() -> Void)?

    /// Expanded permission panel callback — wire to OverlayManager
    var onExpandPermission: (() -> Void)?

    /// Session switcher overlay callbacks — wire to OverlayManager
    var onSessionSwitcherShow: (() -> Void)?
    var onSessionSwitcherUpdate: (() -> Void)?
    var onSessionSwitcherDismiss: (() -> Void)?

    /// Set by URL handler to navigate to a mascot after install
    var navigateToMascotId: UUID?

    /// A dashboard page to show the next time the dashboard appears (consumed by ContentView)
    var requestedDashboardSection: ContentView.SidebarSection?

    static func assistantEventIngestionStatus(
        localServerRunning: Bool,
        localServerPort: UInt16,
        codexMonitorRunning: Bool
    ) -> AssistantEventIngestionStatus {
        let text: String
        switch (localServerRunning, codexMonitorRunning) {
        case (true, true):
            text = "Listening on \(localServerPort) + Codex logs"
        case (true, false):
            text = "Listening on \(localServerPort)"
        case (false, true):
            text = "Listening to Codex logs"
        case (false, false):
            text = "Offline"
        }
        return AssistantEventIngestionStatus(
            isActive: localServerRunning || codexMonitorRunning,
            text: text
        )
    }

    var hasUnreadNotifications: Bool { notificationStore.unreadCount > 0 }
    var assistantEventIngestionStatus: AssistantEventIngestionStatus {
        Self.assistantEventIngestionStatus(
            localServerRunning: localServer.isRunning,
            localServerPort: localServer.port,
            codexMonitorRunning: codexAdapter.isRunning
        )
    }
    var isAssistantEventIngestionActive: Bool { assistantEventIngestionStatus.isActive }
    var assistantEventIngestionStatusText: String { assistantEventIngestionStatus.text }

    var hasCompletedOnboarding: Bool = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: "hasCompletedOnboarding") }
    }

    init() {
        self.eventProcessor = EventProcessor(
            eventStore: eventStore,
            sessionStore: sessionStore,
            notificationStore: notificationStore,
            notificationService: notificationService
        )
        // Transcript scans run on their own queue; only the resulting update touches the UI.
        self.sessionMetadataMonitor = SessionMetadataMonitor(
            queue: DispatchQueue(label: "PeachyPet.SessionMetadataMonitor", qos: .utility)
        ) { [weak self] update in
            DispatchQueue.main.async { self?.sessionStore.updateMetadata(update) }
        }

        localServer.onSessionResult = { [weak self] event in
            self?.sessionResultPlugin.receive(event)
        }

        sessionResultPlugin.onResult = { [weak self] report, destination in
            guard let self else { return }
            var report = report
            if let session = self.sessionStore.sessions.first(where: {
                $0.id == report.source.sessionID && $0.agentSource == report.source.agent
            }) {
                report.source.sessionTitle = session.displaySessionTitle
                if case .paseo(_, .some) = session.host {
                    report.source.project = session.displayProjectName
                }
            }
            await self.sessionResults.add(report, showPreview: destination == .panel)
        }

        // Register adapters with the event bus
        eventBus.register(claudeCodeAdapter)
        eventBus.register(copilotAdapter)
        eventBus.register(codexAdapter)

        // Wire event bus -> event processor + overlay state machine
        eventBus.onEvent = { [weak self] event in
            guard let self else { return }
            Task { @MainActor in await self.handleAgentEvent(event) }
        }

        paseoRemoteBridge.onRemoteTurn = { [weak self] turn in
            guard let self else { return }
            Task { @MainActor in await self.handleRemoteTurn(turn) }
        }
        paseoRemoteBridge.onRemoteInputNeeded = { [weak self] turn in
            guard let self else { return }
            Task { @MainActor in await self.handleRemoteInputNeeded(turn) }
        }
        paseoRemoteBridge.onRemoteAgents = { [weak self] agents in
            guard let self else { return }
            Task { @MainActor in
                self.sessionStore.reconcileRemoteAgents(serverId: agents.serverId, agentIds: agents.agentIds,
                                                        workingAgentIds: agents.workingAgentIds)
            }
        }

        // Wire event bus -> custom input endpoint
        eventBus.onInput = { [weak self] name, value in
            guard let self else { return }
            Task { @MainActor in
                self.onInputForOverlay?(name, value)
            }
        }

        // Wire Claude Code adapter -> direct mascot install from web app
        claudeCodeAdapter.onInstall = { [weak self] config in
            guard let self else { return }
            self.mascotStore.addOrUpdateFromPush(config: config)
            if let mascot = self.mascotStore.mascots.first(where: { $0.name == config.name }) {
                self.navigateToMascotId = mascot.id
            }
            AppDelegate.showDashboard()
        }

        // Wire event bus -> permission requests (with transport for responding)
        eventBus.onPermissionRequest = { [weak self] event, transport in
            guard let self else { return }
            Task { @MainActor in
                self.pendingPermissionStore.add(event: event, transport: transport)
            }
        }

        // Wire interrupt detection → overlay refresh + session count sync + switcher refresh
        sessionStore.onPhasesChanged = { [weak self] in
            guard let self else { return }
            self.onRefreshOverlay?()
            let activeSessions = self.sessionStore.activeSessions
            self.updateMetadataMonitor(activeSessions)
            let activeCount = activeSessions.count
            self.hotkeyManager.activeSessionCount = activeCount

            // Auto-dismiss or refresh session switcher when sessions change
            if self.sessionSwitcherStore.isActive {
                if activeCount < 2 {
                    self.sessionSwitcherStore.close()
                    self.syncActiveCard()
                    self.onSessionSwitcherDismiss?()
                } else {
                    self.sessionSwitcherStore.refresh(sessions: self.sessionStore.activeSessions)
                    self.onSessionSwitcherUpdate?()
                }
            }
        }

        // Wire pending permission count → sync active card
        pendingPermissionStore.onPendingCountChange = { [weak self] in
            self?.syncActiveCard()
        }

        // Wire session finished toast dismiss → sync active card + panel reposition
        sessionFinishedStore.onDismiss = { [weak self] in
            self?.syncActiveCard()
            self?.onToastChanged?()
        }

        // Set initial count
        hotkeyManager.activeSessionCount = sessionStore.activeSessions.count

        // Wire session switcher tap-to-confirm (clicked a row)
        sessionSwitcherStore.onTapConfirm = { [weak self] session in
            guard let self else { return }
            self.sessionSwitcherStore.close()
            self.syncActiveCard()
            IDETerminalFocus.focusSession(session)
            self.onSessionSwitcherDismiss?()
        }

        // Auto-dismiss session switcher after inactivity to prevent stuck keyboard capture
        sessionSwitcherStore.onAutoDismiss = { [weak self] in
            guard let self else { return }
            self.syncActiveCard()
            self.onSessionSwitcherDismiss?()
        }

        // Wire hotkey manager — session switcher open (double-tap Cmd)
        hotkeyManager.onSessionSwitcherOpen = { [weak self] in
            guard let self else { return }
            // Don't open session switcher if expanded permission panel has focus
            if self.hotkeyManager.isExpandedPermissionActive { return }
            let active = self.sessionStore.activeSessions
            self.sessionSwitcherStore.open(sessions: active)
            self.sessionSwitcherStore.setAutoDismissPaused(self.hotkeyManager.isCmdHeld)
            self.syncActiveCard()
            self.onSessionSwitcherShow?()
        }

        hotkeyManager.onResultHistoryOpen = { [weak self] in
            self?.sessionResults.openHistory()
        }

        hotkeyManager.onCmdHeldChanged = { [weak self] held in
            self?.sessionSwitcherStore.setAutoDismissPaused(held)
        }

        hotkeyManager.onSessionSwitcherNext = { [weak self] in
            self?.sessionSwitcherStore.selectNext()
            self?.onSessionSwitcherUpdate?()
        }

        hotkeyManager.onSessionSwitcherPrev = { [weak self] in
            self?.sessionSwitcherStore.selectPrevious()
            self?.onSessionSwitcherUpdate?()
        }

        // Wire hotkey manager — ⌘N selects Nth item within topmost card
        hotkeyManager.onSelect = { [weak self] index in
            guard let self else { return }
            switch self.hotkeyManager.activeCard {
            case .sessionSwitcher:
                self.sessionSwitcherStore.selectIndex(index)
                // Immediately confirm — Cmd+N is a direct jump
                if let session = self.sessionSwitcherStore.confirm() {
                    IDETerminalFocus.focusSession(session)
                }
                self.syncActiveCard()
                self.onSessionSwitcherDismiss?()
            case .permission:
                guard !self.pendingPermissionStore.pending.isEmpty else { return }
                if self.hotkeyManager.selectedButtonIndex == index {
                    self.hotkeyManager.selectedButtonIndex = nil
                } else {
                    self.hotkeyManager.selectedButtonIndex = index
                }
            case .expandedPermission:
                // Route through same mechanism - PermissionContentView observes selectedButtonIndex
                if self.hotkeyManager.selectedButtonIndex == index {
                    self.hotkeyManager.selectedButtonIndex = nil
                } else {
                    self.hotkeyManager.selectedButtonIndex = index
                }
            case .result:
                if let shortcut = SessionResultStore.Shortcut(rawValue: index + 1) {
                    self.sessionResults.perform(shortcut)
                }
            case .toast, .none:
                break
            }
        }

        // Wire hotkey manager — ⌘Enter confirms the topmost card
        hotkeyManager.onConfirm = { [weak self] in
            guard let self else { return }
            switch self.hotkeyManager.activeCard {
            case .sessionSwitcher:
                if let session = self.sessionSwitcherStore.confirm() {
                    IDETerminalFocus.focusSession(session)
                }
                self.syncActiveCard()
                self.onSessionSwitcherDismiss?()
            case .permission:
                self.hotkeyManager.confirmTrigger += 1
            case .expandedPermission:
                self.hotkeyManager.confirmTrigger += 1
            case .result:
                self.sessionResults.perform(.readReport)
            case .toast:
                self.sessionFinishedStore.dismiss()
            case .none:
                break
            }
        }

        // Wire hotkey manager — Esc/⌘Esc dismisses the topmost card
        hotkeyManager.onDismiss = { [weak self] in
            guard let self else { return }
            switch self.hotkeyManager.activeCard {
            case .sessionSwitcher:
                self.sessionSwitcherStore.close()
                self.syncActiveCard()
                self.onSessionSwitcherDismiss?()
            case .expandedPermission:
                self.onExpandPermission?() // Toggle close
            case .permission:
                guard let topPerm = self.pendingPermissionStore.topVisiblePermission else { return }
                self.pendingPermissionStore.dismissFallbackOrDeny(id: topPerm.id)
            case .result:
                self.sessionResults.dismissPreview()
            case .toast:
                self.sessionFinishedStore.dismiss()
            case .none:
                break
            }
        }

        hotkeyManager.onDismissTerminalFallback = { [weak self] revision in
            self?.pendingPermissionStore.dismissTopTerminalFallback(expectedRevision: revision)
        }

        // Wire hotkey manager — ⌘L toggles collapse: collapse topmost, or expand if all collapsed
        // If expanded panel is open, close it and collapse the permission
        hotkeyManager.onCollapsePermission = { [weak self] in
            guard let self else { return }
            if self.hotkeyManager.isExpandedPermissionActive {
                self.onExpandPermission?() // Close expanded panel
            }
            if let topNonCollapsed = self.pendingPermissionStore.topVisiblePermission {
                self.pendingPermissionStore.collapse(id: topNonCollapsed.id)
            } else if let topCollapsed = self.pendingPermissionStore.pending.last {
                self.pendingPermissionStore.expand(id: topCollapsed.id)
            }
        }

        // Wire hotkey manager — ⌘P / ⌘S in the session switcher open the dashboard
        hotkeyManager.onOpenDashboard = { [weak self] page in
            guard let self else { return }
            self.sessionSwitcherStore.close()
            self.syncActiveCard()
            self.onSessionSwitcherDismiss?()
            if page == .services { self.requestedDashboardSection = .services }
            AppDelegate.showDashboard()
        }

        // Wire hotkey manager — ⌘P expands topmost permission to fullscreen
        hotkeyManager.onExpandPermission = { [weak self] in
            self?.onExpandPermission?()
        }

        // Wire hotkey manager — toggle focus via configurable shortcut (⌘M)
        // Focuses the terminal of the topmost card's session, or toggles dashboard.
        hotkeyManager.onToggleFocus = { [weak self] in
            guard let self else { return }
            let reversed = Array(self.pendingPermissionStore.pending.reversed())
            if let topPerm = reversed.first {
                let session = self.sessionStore.sessions.first(where: { $0.id == topPerm.event.sessionId })
                if let session, session.host.isApp {
                    IDETerminalFocus.focusSession(session)
                    return
                }
                // For Codex events without terminal PID, use the interactive bridge
                if topPerm.event.terminalPid == nil,
                   CodexInteractiveBridge.focus(event: topPerm.event) {
                    return
                }
                // Prefer focusSession: it carries the session's iTerm2 UUID and persisted
                // bundle id, which exact tab switching needs. The event may lack those.
                if let session {
                    IDETerminalFocus.focusSession(session)
                    return
                }
                IDETerminalFocus.focus(
                    terminalPid: topPerm.event.terminalPid,
                    shellPid: topPerm.event.shellPid,
                    itermSessionId: topPerm.event.itermSessionId,
                    projectDir: topPerm.event.cwd
                )
            } else if self.hotkeyManager.activeCard == .result {
                if let session = self.sessionResults.preview?.report.source.focusTarget(in: self.sessionStore.sessions) {
                    IDETerminalFocus.focusSession(session)
                }
            } else if let toast = self.sessionFinishedStore.current,
                      let session = self.sessionStore.sessions.first(where: { $0.id == toast.sessionId }) {
                IDETerminalFocus.focusSession(session)
                self.sessionFinishedStore.dismiss()
            } else if let session = self.sessionStore.activeSessions
                .filter({ $0.terminalPid != nil || $0.itermSessionId != nil })
                .max(by: { ($0.lastEventAt ?? $0.startedAt) < ($1.lastEventAt ?? $1.startedAt) }) {
                // `sessions` is newest-first (insert at 0) and keeps ended sessions, so `.last`
                // picked the oldest ended one — jumping to a long-dead terminal. Take the most
                // recently active session that still carries a terminal handle instead.
                IDETerminalFocus.focusSession(session)
            } else {
                self.hotkeyManager.toggleFocus()
            }
        }

        // Write resolved permission to approval history
        pendingPermissionStore.onResolved = { [weak self] event, outcome in
            guard let self else { return }
            let record = ApprovalRecord(
                id: UUID(),
                toolName: event.toolName ?? "Unknown",
                toolInputSummary: event.toolInput?["command"]?.value as? String ?? event.toolInput?["file_path"]?.value as? String,
                projectName: event.projectName,
                assistantName: event.assistantDisplayName,
                outcome: outcome,
                createdAt: event.receivedAt,
                resolvedAt: Date(),
                sessionId: event.sessionId
            )
            self.approvalHistoryStore.append(record)
        }
    }

    @MainActor private func handleAgentEvent(_ event: AgentEvent, onRecorded: (() -> Void)? = nil) async {
        guard await eventProcessor.process(event, onRecorded: onRecorded) else { return }
        self.updateMetadataMonitor(self.sessionStore.activeSessions)

        // If a subsequent event arrives for a session with pending permissions,
        // the user may have resolved a permission from the terminal - dismiss it.
        // For postToolUse/postToolUseFailure: only dismiss the SPECIFIC tool use
        // that completed (by toolUseId), not all permissions for the agent.
        // For stop/userPromptSubmit: session is ending, dismiss all for that agent.
        if let eventType = event.eventType,
           let sid = event.sessionId {
            // Cache PreToolUse toolUseId - fires immediately before PermissionRequest
            // for the same tool call, and carries the tool_use_id that PermissionRequest lacks.
            if eventType == .preToolUse,
               let toolUseId = event.toolUseId,
               let toolName = event.toolName {
                self.pendingPermissionStore.cachePreToolUse(
                    sessionId: sid, agentId: event.agentId,
                    toolName: toolName, toolUseId: toolUseId
                )
            }

            // Codex approvals answered in the terminal can emit follow-up events
            // (for example a second PreToolUse/exec begin) before the tool completes.
            // If we see any later non-permission event for the same toolUseId, the
            // approval card is stale and should close immediately.
            if eventType != .permissionRequest,
               let toolUseId = event.toolUseId {
                self.pendingPermissionStore.dismissByToolUseId(sessionId: sid, toolUseId: toolUseId)
            }

            if [.stop, .userPromptSubmit].contains(eventType),
               self.pendingPermissionStore.pending.contains(where: {
                   $0.event.sessionId == sid && $0.event.agentId == event.agentId
               }) {
                self.pendingPermissionStore.dismissForAgent(sessionId: sid, agentId: event.agentId)
            } else if [.postToolUse, .postToolUseFailure].contains(eventType),
                      let toolUseId = event.toolUseId {
                self.pendingPermissionStore.dismissByToolUseId(sessionId: sid, toolUseId: toolUseId)
            }
        }

        self.updateSessionToast(for: event)

        self.onEventForOverlay?(event)
    }

    /// A turn that ended on another host. It is shown like a local Stop, and its final reply
    /// goes through that agent's result hook; a remote session has no hook to continue.
    @MainActor private func handleRemoteTurn(_ turn: PaseoRemoteBridge.RemoteTurn) async {
        let event = PaseoRemoteBridge.event(for: turn)
        guard let sessionId = event.sessionId else { return }
        await handleAgentEvent(event) {
            self.sessionStore.assignHost(PaseoRemoteBridge.host(for: turn), toSession: sessionId)
            self.sessionStore.updateMetadata(PaseoRemoteBridge.metadata(for: turn, sessionId: sessionId))
        }
        _ = sessionResultPlugin.receive(event, allowsContinuation: false)
    }

    /// A remote agent waiting on a question or permission: show the session as waiting for input.
    @MainActor private func handleRemoteInputNeeded(_ turn: PaseoRemoteBridge.RemoteTurn) async {
        let event = PaseoRemoteBridge.inputNeededEvent(for: turn)
        guard let sessionId = event.sessionId else { return }
        await handleAgentEvent(event) {
            self.sessionStore.assignHost(PaseoRemoteBridge.host(for: turn), toSession: sessionId)
            self.sessionStore.updateMetadata(PaseoRemoteBridge.metadata(for: turn, sessionId: sessionId))
        }
    }

    /// The monitor scans on its own queue; hand it a copy of the list.
    private func updateMetadataMonitor(_ activeSessions: [AgentSession]) {
        let monitor = sessionMetadataMonitor!
        monitor.queue.async { monitor.update(activeSessions: activeSessions) }
    }

    func updateSessionToast(for event: AgentEvent) {
        if event.eventType == .stop,
           event.reason != "interrupted",
           !pendingPermissionStore.pending.contains(where: { $0.event.sessionId == event.sessionId }) {
            let session = event.sessionId.flatMap { sid in sessionStore.activeSessions.first(where: { $0.id == sid }) }
            presentToast(
                kind: .completed,
                sessionId: event.sessionId ?? "",
                projectName: session?.toastLabel ?? event.projectName ?? "Project",
                isRemote: session?.isRemote ?? false
            )
            return
        }

        if event.eventType == .notification,
           event.notificationType == "idle_prompt",
           let sessionId = event.sessionId,
           let session = sessionStore.activeSessions.first(where: { $0.id == sessionId }),
           session.phase == .waitingInput,
           !pendingPermissionStore.pending.contains(where: { $0.event.sessionId == sessionId }) {
            presentToast(
                kind: .waitingInput,
                sessionId: sessionId,
                projectName: session.toastLabel,
                isRemote: session.isRemote
            )
            return
        }

        if event.eventType == .userPromptSubmit {
            // A turn starting on another host says nothing about the card in front of the user.
            let isRemote = event.client?.hasSuffix(PaseoRemoteBridge.clientSuffix) == true
            if sessionFinishedStore.current?.kind == .completed, !isRemote {
                sessionFinishedStore.dismiss()
            } else if let sessionId = event.sessionId {
                sessionFinishedStore.dismiss(sessionId: sessionId)
            }
        }

        // Dismiss a waiting-input card once its session leaves .waitingInput for any
        // reason (tool activity, compaction, session end), not just UserPromptSubmit.
        if let toast = sessionFinishedStore.current,
           toast.kind == .waitingInput,
           sessionStore.activeSessions.first(where: { $0.id == toast.sessionId })?.phase != .waitingInput {
            sessionFinishedStore.dismiss(sessionId: toast.sessionId)
        }
    }

    private func presentToast(
        kind: SessionFinishedStore.Kind,
        sessionId: String,
        projectName: String,
        isRemote: Bool
    ) {
        sessionFinishedStore.show(
            kind: kind,
            sessionId: sessionId,
            projectName: projectName,
            isRemote: isRemote
        )
        syncActiveCard()
        onToastChanged?()
    }

    func syncActiveCard() {
        let topPermission = pendingPermissionStore.topVisiblePermission
        hotkeyManager.permissionIsTerminalFallback = topPermission?.isTerminalFallback ?? false
        hotkeyManager.permissionVisibilityRevision = pendingPermissionStore.visibilityRevision

        // Don't overwrite expanded permission state - only dismiss controls it
        if hotkeyManager.activeCard == .expandedPermission { return }
        hotkeyManager.activeCard = .preferred(
            switcher: sessionSwitcherStore.isActive,
            permission: !pendingPermissionStore.pending.isEmpty,
            result: sessionResultHUDAvailable && sessionResults.preview != nil,
            toast: sessionFinishedStore.current != nil
        )
    }

    /// Call once from .task {} on the menu bar view
    func start() async {
        guard !isRunning else { return }
        isRunning = true
        eventBus.installAll()

        // Evict cached videos older than 30 days
        VideoCache.shared.evictStaleFiles()

        // Only request permissions if onboarding is done.
        // During onboarding, each permission is requested by its dedicated step.
        if hasCompletedOnboarding {
            if areHotkeysEnabled {
                await MainActor.run { hotkeyManager.start() }
            }
            await notificationService.requestPermission()

            // Auto-upgrade IDE extension if a newer version is bundled
            if UserDefaults.standard.bool(forKey: "ideExtensionEnabled") {
                ExtensionInstaller.upgradeIfNeeded()
            }
        }

        eventBus.startAll()
        let metadataMonitor = sessionMetadataMonitor!
        let initialSessions = sessionStore.activeSessions
        metadataMonitor.queue.async { metadataMonitor.start(activeSessions: initialSessions) }
        if isPaseoRemoteEnabled {
            paseoRemoteBridge.start()
        }

        // Reconcile sessions when app comes to foreground (crash recovery).
        // Throttled to at most once per 30 seconds — this notification fires on every
        // app switch (Cmd+Tab), not just when Masko activates.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let now = Date()
                if now.timeIntervalSince(self.lastReconcileDate) >= 30 {
                    self.lastReconcileDate = now
                    self.sessionStore.reconcileIfNeeded()
                }
                // Retry hotkey manager if not yet active (user may have just granted Accessibility),
                // but only when global shortcuts are enabled.
                if self.areHotkeysEnabled && !self.hotkeyManager.isActive {
                    self.hotkeyManager.start()
                }
            }
        }

        // Clean up on app termination to avoid zombie NWListener processes
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Run synchronously: the process exits right after this notification,
            // so a deferred Task could skip flushing pending session state.
            MainActor.assumeIsolated {
                self?.stop()
            }
        }

        isReady = true
    }

    /// Tear down adapters and timers to prevent zombie processes
    func stop() {
        eventBus.stopAll()
        paseoRemoteBridge.stop()
        let metadataMonitor = sessionMetadataMonitor!
        metadataMonitor.queue.sync { metadataMonitor.stop() }
        sessionStore.stopTimers()
        // Stores save on a background queue; finish their writes before the process exits.
        LocalStorage.flush()
        pendingPermissionStore.stopTimers()
        hotkeyManager.stop()
    }
}
