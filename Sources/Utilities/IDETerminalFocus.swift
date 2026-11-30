import AppKit
import Foundation

/// Shared utility for focusing the terminal running a Claude Code session.
/// Attempts IDE extension URI first (exact tab), falls back to AppleScript app activation.
enum IDETerminalFocus {

    /// Focus the terminal for a given session.
    static func focusSession(
        _ session: AgentSession,
        paseo: PaseoRegistry = .shared,
        urlOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) },
        resolveCodexTerminal: @escaping (String?) -> CodexInteractiveBridge.TerminalContext? =
            CodexInteractiveBridge.resolveTerminalContext,
        focusTerminal: ((_ terminalPid: Int?, _ shellPid: Int?) -> Void)? = nil
    ) {
        if focusApp(host: session.host, sessionId: session.id, paseo: paseo, urlOpener: urlOpener) {
            return
        }

        let focusTerminal = focusTerminal ?? { terminalPid, shellPid in
            focus(
                terminalPid: terminalPid,
                shellPid: shellPid,
                itermSessionId: session.itermSessionId,
                projectDir: session.projectDir,
                savedBundleId: session.terminalBundleId
            )
        }

        // For Codex sessions without terminal PID, resolve from the process tree. That runs
        // ps/lsof for every Codex process, so it happens off the main thread.
        guard session.agentSource == .codex, session.terminalPid == nil else {
            focusTerminal(session.terminalPid, session.shellPid)
            return
        }
        let projectDir = session.projectDir
        let shellPid = session.shellPid
        DispatchQueue.global(qos: .userInitiated).async {
            let resolved = resolveCodexTerminal(projectDir)
            DispatchQueue.main.async {
                if let resolved {
                    focusTerminal(resolved.terminalPid, resolved.shellPid)
                } else {
                    focusTerminal(nil, shellPid)
                }
            }
        }
    }

    /// Focus a session hosted by an app. Returns false for terminal and unknown hosts, which
    /// the caller resolves through terminal lookup instead.
    @discardableResult
    static func focusApp(
        host: SessionHost,
        sessionId: String,
        paseo: PaseoRegistry = .shared,
        urlOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        switch host {
        case .paseo(let agentId, let serverId):
            // Open that agent in Paseo, not the Codex thread it drives.
            let url = serverId.map { PaseoRegistry.Agent(serverId: $0, agentId: agentId).deepLink }
                ?? paseo.deepLink(agentId: agentId)
            if let url, urlOpener(url) {
                return true
            }
            activateApp(bundleId: PaseoRegistry.bundleId)
            return true
        case .codexDesktop:
            // Codex Desktop (ChatGPT.app) is a GUI app with no terminal — activate it
            // with its registered thread deep link instead of resolving a terminal
            // (which falls through to the wrong app, e.g. Cursor on the same project).
            if let url = URL(string: "codex://threads/\(sessionId)"),
               urlOpener(url) {
                return true
            }
            activateApp(bundleId: "com.openai.codex")
            return true
        case .other:
            // A known client with no focus target: do nothing rather than open the wrong app.
            return true
        case .terminal, .unknown:
            return false
        }
    }

    /// Focus a terminal by PID.
    /// 1. If shellPid + IDE extension available → bring correct window to front, then open URI to focus exact terminal tab
    /// 2. If terminalPid available → activate the IDE/terminal app (brings to foreground)
    /// 3. Fallback → activate first running terminal-like app
    static func focus(terminalPid: Int? = nil, shellPid: Int? = nil, itermSessionId: String? = nil, projectDir: String? = nil, savedBundleId: String? = nil) {
        // Resolve bundle ID from terminalPid, fall back to persisted bundleId
        var bundleId: String?
        if let pid = terminalPid,
           let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
            bundleId = app.bundleIdentifier
        }
        if bundleId == nil {
            bundleId = savedBundleId
        }
        // An iTerm2 session id can only come from iTerm2 — it lets tab switching work
        // even when terminal_pid could not be resolved (e.g. iTermServer-owned shells).
        if bundleId == nil, itermSessionId != nil {
            bundleId = "com.googlecode.iterm2"
        }

        // Claude Desktop: activate the app window
        if bundleId == "com.anthropic.claudefordesktop" {
            activateApp(bundleId: "com.anthropic.claudefordesktop")
            return
        }

        // Try IDE extension for exact terminal tab focus.
        // Gate on extension-capable IDEs only (JetBrains or a known URI scheme):
        // plain terminals like Ghostty have no extension, and the bringWindowToFront
        // below runs `open -b <id> <dir>`, which for a terminal opens a NEW tab.
        if let shellPid,
           let bundleId,
           UserDefaults.standard.bool(forKey: "ideExtensionEnabled"),
           ExtensionInstaller.isJetBrainsIDE(bundleId: bundleId)
             || ExtensionInstaller.uriScheme(forBundleId: bundleId) != nil {
            // Bring the correct workspace window to front (handles multi-window IDEs like Cursor)
            if let projectDir {
                bringWindowToFront(bundleId: bundleId, projectDir: projectDir)
            } else if let pid = terminalPid,
               let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
                app.activate()
            }

            // JetBrains: activate via AppleScript (works across fullscreen/Spaces),
            // then HTTP request to built-in server for terminal tab focus
            if ExtensionInstaller.isJetBrainsIDE(bundleId: bundleId) {
                activateApp(bundleId: bundleId)
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.3) {
                    let url = URL(string: "http://localhost:63342/api/peachy/focus?pid=\(shellPid)")!
                    var request = URLRequest(url: url, timeoutInterval: 1)
                    request.httpMethod = "GET"
                    URLSession.shared.dataTask(with: request).resume()
                }
                return
            }

            // VS Code family: URI scheme to extension
            if let scheme = ExtensionInstaller.uriScheme(forBundleId: bundleId) {
                let urlString = "\(scheme)://peachy.peachy-terminal-focus/focus?pid=\(shellPid)"
                if let url = URL(string: urlString) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        NSWorkspace.shared.open(url)
                    }
                    return
                }
            }
        }

        // For multi-window IDEs (VS Code, Cursor, JetBrains), `open -b <id> <projectDir>`
        // raises the matching workspace window. For plain terminals (ghostty, wezterm,
        // kitty, …) this instead opens a NEW tab, so gate on IDE bundle IDs and fall
        // through to tab-switch / window-raise / activate below for terminals.
        if let projectDir, let bundleId,
           ExtensionInstaller.uriScheme(forBundleId: bundleId) != nil {
            bringWindowToFront(bundleId: bundleId, projectDir: projectDir)
            return
        }

        // Try terminal-specific tab switching (iTerm2, Terminal.app)
        if let bundleId {
            if activateTerminalTab(bundleId: bundleId, shellPid: shellPid, itermSessionId: itermSessionId) {
                return
            }
        }

        // Try to raise the specific window by title (handles multiple fullscreen windows)
        if let projectDir, let pid = terminalPid,
           let app = NSRunningApplication(processIdentifier: pid_t(pid)),
           let processName = app.localizedName {
            let folderName = (projectDir as NSString).lastPathComponent
            if raiseWindowByTitle(processName: processName, titleContains: folderName) {
                return
            }
        }

        // Raise the first window of the specific PID via Accessibility API before activating.
        // For Ghostty: AXRaise + frontmost is sufficient — calling app.activate() afterwards
        // causes Ghostty to open a new tab. Return immediately after a successful raise.
        // If AXRaise fails (e.g. AX tree unavailable), still return for Ghostty — any further
        // activation attempt (app.activate or activateApp) will open a new tab.
        if let pid = terminalPid,
           NSRunningApplication(processIdentifier: pid_t(pid)) != nil {
            raiseFirstWindow(pid: pid)
            if bundleId == "com.mitchellh.ghostty" { return }
        }

        // Activate the SPECIFIC process by PID (correct window with multiple instances)
        // Falls through to AppleScript if activate() fails (common on macOS 14+ across Spaces)
        if let pid = terminalPid,
           let app = NSRunningApplication(processIdentifier: pid_t(pid)),
           app.activate() {
            return
        }

        // Fallback: bring IDE/terminal to foreground by bundle ID (no specific PID)
        if let bundleId {
            activateApp(bundleId: bundleId)
            return
        }
        // Last resort: find any running terminal app.
        // Ghostty is excluded — any activation attempt creates a new tab.
        let bundleIDs = [
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "com.github.wez.wezterm",
            "net.kovidgoyal.kitty",
            "com.todesktop.230313mzl4w4u92",
            "com.microsoft.VSCode",
            "com.microsoft.VSCodeInsiders",
            "com.exafunction.windsurf",
            "dev.zed.Zed",
            "org.alacritty",
            "dev.warp.Warp-Stable",
            "com.google.antigravity",
            "com.jetbrains.pycharm",
            "com.jetbrains.pycharm.ce",
            "com.jetbrains.intellij",
            "com.jetbrains.intellij.ce",
            "com.jetbrains.WebStorm",
            "com.jetbrains.goland",
            "com.jetbrains.CLion",
            "com.jetbrains.PhpStorm",
            "com.jetbrains.rubymine",
            "com.jetbrains.rider",
            "com.anthropic.claudefordesktop",
        ]
        for id in bundleIDs {
            if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == id }) {
                activateApp(bundleId: id)
                return
            }
        }
    }

    /// Get the tty name for a given PID (e.g. "ttys003").
    private static func ttyForPid(_ pid: Int) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-o", "tty=", "-p", "\(pid)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { return nil }
    }

    /// Try to switch to the exact terminal tab matching shellPid's tty or iTerm2 session unique id.
    /// Selecting a tab alone does not raise its window: with several iTerm2 windows open the tab
    /// changes in the background while the previously key window stays in front, so the window has
    /// to be selected too. Order matters — `select aWindow` reorders `windows`, which invalidates
    /// the `aTab` reference bound to the old index and lands on the wrong tab, so the tab is
    /// selected first. `activate` runs only on a hit, leaving a miss to the caller's fallbacks.
    /// Returns true only when a matching tab was actually selected — an AppleScript that runs
    /// cleanly but finds no match (stale session id after an iTerm2 restart, etc.) must fall
    /// through to the caller's remaining strategies instead of short-circuiting them.
    private static func activateTerminalTab(bundleId: String, shellPid: Int?, itermSessionId: String?) -> Bool {
        let ttyDevice: String? = shellPid.flatMap { pid -> String? in
            guard let tty = ttyForPid(pid), !tty.isEmpty else { return nil }
            return "/dev/\(tty)"
        }

        let script: String?
        switch bundleId {
        case "com.googlecode.iterm2":
            // Prefer ITERM_SESSION_ID (unique id) — more reliable on newer iTerm2.
            // Fall back to tty matching when itermSessionId is unavailable.
            if let sid = itermSessionId {
                script = """
                tell application "iTerm2"
                    repeat with aWindow in windows
                        repeat with aTab in tabs of aWindow
                            repeat with aSession in sessions of aTab
                                if unique id of aSession is "\(sid)" then
                                    select aTab
                                    select aWindow
                                    activate
                                    return true
                                end if
                            end repeat
                        end repeat
                    end repeat
                    return false
                end tell
                """
            } else if let ttyDevice {
                script = """
                tell application "iTerm2"
                    repeat with aWindow in windows
                        repeat with aTab in tabs of aWindow
                            repeat with aSession in sessions of aTab
                                if tty of aSession is "\(ttyDevice)" then
                                    select aTab
                                    select aWindow
                                    activate
                                    return true
                                end if
                            end repeat
                        end repeat
                    end repeat
                    return false
                end tell
                """
            } else {
                script = nil
            }
        case "com.apple.Terminal":
            guard let ttyDevice else { return false }
            script = """
            tell application "Terminal"
                repeat with aWindow in windows
                    repeat with aTab in tabs of aWindow
                        if tty of aTab is "\(ttyDevice)" then
                            set selected tab of aWindow to aTab
                            set index of aWindow to 1
                            activate
                            return true
                        end if
                    end repeat
                end repeat
                return false
            end tell
            """
        default:
            script = nil
        }

        guard let src = script else { return false }
        // Try in-process first (works in .app bundle with NSAppleEventsUsageDescription)
        if let appleScript = NSAppleScript(source: src) {
            var error: NSDictionary?
            let result = appleScript.executeAndReturnError(&error)
            if let error {
                let code = error[NSAppleScript.errorNumber] as? Int ?? 0
                // -1743 = not authorized — try osascript subprocess as fallback
                if code == -1743 {
                    return runOsascript(src)
                }
                return false
            }
            return result.booleanValue
        }
        return false
    }

    /// Run AppleScript via osascript subprocess (inherits caller's Automation permissions).
    private static func runOsascript(_ source: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Bring the correct IDE window to front by opening its workspace path.
    /// `open -b <bundleId> <projectDir>` tells macOS to activate the window for that workspace.
    private static func bringWindowToFront(bundleId: String, projectDir: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-b", bundleId, projectDir]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    /// Raise a specific window by matching its title. Uses Accessibility API via AppleScript
    /// which works across fullscreen Spaces. Returns true if a matching window was found and raised.
    @discardableResult
    private static func raiseWindowByTitle(processName: String, titleContains: String) -> Bool {
        let escapedProcess = processName.replacingOccurrences(of: "\"", with: "\\\"")
        let escapedTitle = titleContains.replacingOccurrences(of: "\"", with: "\\\"")
        let src = """
        tell application "System Events"
            set targetProcess to first process whose name is "\(escapedProcess)"
            repeat with aWindow in windows of targetProcess
                if name of aWindow contains "\(escapedTitle)" then
                    perform action "AXRaise" of aWindow
                    set frontmost of targetProcess to true
                    return true
                end if
            end repeat
        end tell
        return false
        """
        if let script = NSAppleScript(source: src) {
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if error == nil {
                return result.booleanValue
            }
            // Try osascript fallback
            return runOsascript(src)
        }
        return false
    }

    /// AppleScript `tell application id` — most reliable cross-Space activation on macOS 14+.
    private static func activateApp(bundleId: String) {
        let src = "tell application id \"\(bundleId)\" to activate"
        if let script = NSAppleScript(source: src) {
            var error: NSDictionary?
            script.executeAndReturnError(&error)
        }
    }

    /// Raise the first window of a process by PID via Accessibility API (AXRaise).
    /// Returns true if the raise succeeded (process has windows and no error).
    /// For terminals like Ghostty, AXRaise + frontmost is sufficient to bring a window
    /// to the front without triggering new-tab creation (which app.activate() causes).
    @discardableResult
    private static func raiseFirstWindow(pid: Int) -> Bool {
        let src = """
        tell application "System Events"
            set targetProcess to first process whose unix id is \(pid)
            set wins to windows of targetProcess
            if (count of wins) > 0 then
                perform action "AXRaise" of item 1 of wins
                set frontmost of targetProcess to true
                return true
            end if
            return false
        end tell
        """
        if let script = NSAppleScript(source: src) {
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if let err = error {
                let code = err[NSAppleScript.errorNumber] as? Int ?? 0
                if code == -1743 { return runOsascript(src) }
                return false
            }
            return result.booleanValue
        }
        return false
    }
}
