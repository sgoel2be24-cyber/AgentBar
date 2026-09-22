import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?
    private let viewModel = UsageViewModel()
    private let notifyMonitor = AgentNotifyMonitor()
    private let agentCoordinator = AgentBarStateCoordinator()
    private lazy var desktopActivityObserver = DesktopAgentActivityObserver(
        coordinator: agentCoordinator
    )
    private lazy var codexObserver = CodexAppServerObserver(coordinator: agentCoordinator)
    private lazy var cursorObserver = CursorDesktopActivityObserver(
        coordinator: agentCoordinator
    )
    private lazy var hermesObserver = HermesActivityObserver(coordinator: agentCoordinator)
    private lazy var buzzObserver = BuzzAgentObserver(coordinator: agentCoordinator)
    private lazy var antigravityObserver = AntigravityActivityObserver(
        coordinator: agentCoordinator
    )
    private lazy var codexHookController = CodexHookBridgeController(coordinator: agentCoordinator)
    private lazy var codexHookServer: CodexHookBridgeServer = {
        let controller = codexHookController
        return CodexHookBridgeServer { input in
            await controller.handle(input)
        }
    }()
    private lazy var claudeHookController = ClaudeHookBridgeController(coordinator: agentCoordinator)
    private lazy var claudeHookServer: ClaudeHookBridgeServer = {
        let controller = claudeHookController
        return ClaudeHookBridgeServer { input in
            await controller.handle(input)
        }
    }()
    private let refreshCoordinator = ManualRefreshCoordinator()
    /// Opt-in Codex Desktop approval bridge. Constructing it performs no
    /// Accessibility work and never prompts; nothing is read until the user
    /// enables the feature in Settings.
    private lazy var approvalCoordinator = CodexDesktopApprovalCoordinator(
        driver: AXCodexDesktopApprovalDriver()
    )
    private var integrationSettingsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.arguments.contains("--install-codex-bridge") {
            Foundation.exit(runCodexBridgeInstallationCommand())
        }
        if ProcessInfo.processInfo.arguments.contains("--install-claude-bridge") {
            Foundation.exit(runClaudeBridgeInstallationCommand())
        }
        guard !terminateIfAlreadyRunning() else { return }
        statusBarController = StatusBarController(
            viewModel: viewModel,
            agentCoordinator: agentCoordinator,
            refreshCoordinator: refreshCoordinator,
            approvalCoordinator: approvalCoordinator
        )
        statusBarController?.setup()
        viewModel.startMonitoring()
        AgentNotifySettingsMigrator.migrateIfNeeded()
        notifyMonitor.start()
        if !isRunningUnitTests {
            codexHookServer.start()
            claudeHookServer.start()
            desktopActivityObserver.start()
            // Closes out permission cards whose agent was stopped mid-prompt,
            // which no hook handler is left alive to notice.
            agentCoordinator.startMaintenance()
            if CursorObserverSettings.isEnabled() {
                cursorObserver.start()
            }
            if HermesObserverSettings.isEnabled() { hermesObserver.start() }
            if BuzzObserverSettings.isEnabled() {
                buzzObserver.start()
            }
            if AntigravityObserverSettings.isEnabled() {
                antigravityObserver.start()
            }
            configureCodexObserverDefaultIfNeeded()
            observeIntegrationSettings()
            syncCodexObserverState()
            configureManualRefreshSources()
        }
        registerLoginItemIfNeeded()
    }

    /// Terminate this instance if another copy is already running.
    /// Returns `true` if this process should exit.
    private func terminateIfAlreadyRunning() -> Bool {
        // Skip during unit tests — test host shares the bundle identifier.
        if isRunningUnitTests {
            return false
        }

        let others = NSRunningApplication.runningApplications(
            withBundleIdentifier: Bundle.main.bundleIdentifier ?? ""
        ).filter { $0 != .current }

        guard !others.isEmpty else { return false }
        NSApp.terminate(nil)
        return true
    }

    /// On first launch, register as a login item when the default is enabled.
    private func registerLoginItemIfNeeded() {
        let defaults = UserDefaults.standard
        let key = "launchAtLogin"
        // Only act on first launch (key not yet written by user)
        guard defaults.object(forKey: key) == nil else { return }
        defaults.set(true, forKey: key)
        try? LoginItemManager.setEnabled(true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.stopMonitoring()
        notifyMonitor.stop()
        codexObserver.stop()
        desktopActivityObserver.stop()
        cursorObserver.stop()
        buzzObserver.stop()
        hermesObserver.stop()
        antigravityObserver.stop()
        agentCoordinator.stopMaintenance()
        codexHookServer.stop()
        claudeHookServer.stop()
        if let integrationSettingsObserver {
            NotificationCenter.default.removeObserver(integrationSettingsObserver)
        }
    }

    /// One footer click re-fetches every adapter that supports on-demand
    /// refresh: the legacy provider pipeline (Codex, Claude Code, Cursor, and
    /// the rest), the exact Codex App Server limits, and a fresh desktop
    /// activity scan.
    private func configureManualRefreshSources() {
        refreshCoordinator.setSources([
            viewModel,
            codexObserver,
            desktopActivityObserver,
            cursorObserver,
            buzzObserver,
            hermesObserver,
            antigravityObserver
        ])
    }

    private func configureCodexObserverDefaultIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: CodexObserverSettings.enabledKey) == nil {
            defaults.set(true, forKey: CodexObserverSettings.enabledKey)
        }
    }

    private func observeIntegrationSettings() {
        integrationSettingsObserver = NotificationCenter.default.addObserver(
            forName: .agentIntegrationSettingsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncCodexObserverState()
                self?.syncCursorObserverState()
                self?.syncBuzzObserverState()
                self?.syncHermesObserverState()
                self?.syncAntigravityObserverState()
            }
        }
    }

    private func syncCodexObserverState() {
        if UserDefaults.standard.bool(forKey: CodexObserverSettings.enabledKey) {
            codexObserver.start()
        } else {
            codexObserver.stop()
        }
    }

    /// Keeps the Cursor session observer in step with its Settings toggle, so
    /// turning it off stops the polling immediately rather than at next launch.
    private func syncCursorObserverState() {
        if CursorObserverSettings.isEnabled() {
            cursorObserver.start()
        } else {
            cursorObserver.stop()
        }
    }

    private func syncHermesObserverState() {
        if HermesObserverSettings.isEnabled() { hermesObserver.start() }
        else { hermesObserver.stop() }
    }

    private func syncBuzzObserverState() {
        if BuzzObserverSettings.isEnabled() {
            buzzObserver.start()
        } else {
            buzzObserver.stop()
        }
    }

    private func syncAntigravityObserverState() {
        if AntigravityObserverSettings.isEnabled() {
            antigravityObserver.start()
        } else {
            antigravityObserver.stop()
        }
    }

    private var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Explicit one-shot command used by AgentBar's reviewed setup flow. Keeping
    /// installation inside the app ensures the tested merge/backup implementation
    /// is the only code that writes the two approved targets.
    private func runCodexBridgeInstallationCommand() -> Int32 {
        let sourceURL = Bundle.main.url(
            forResource: "agentbar-codex-bridge",
            withExtension: nil
        )
        do {
            let result = try CodexHookInstaller(bridgeSourceURL: sourceURL).install()
            let payload: [String: Any] = [
                "status": "installed",
                "changedPaths": result.changedPaths.map(\.path),
                "backupRoot": result.backupRoot?.path ?? NSNull(),
                "hooksPath": result.hooksURL.path,
                "bridgePath": result.bridgeURL.path
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([0x0A]))
            return 0
        } catch {
            let message = "AgentBar Codex bridge installation failed: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            return 1
        }
    }

    /// Explicit one-shot command for the reviewed Claude Code settings merge.
    /// It preserves every unrelated user setting and hook, backs up changed
    /// targets, and installs only the stable private launcher plus seven events.
    private func runClaudeBridgeInstallationCommand() -> Int32 {
        let sourceURL = Bundle.main.url(
            forResource: "agentbar-claude-bridge",
            withExtension: nil
        )
        do {
            let result = try ClaudeHookInstaller(bridgeSourceURL: sourceURL).install()
            let payload: [String: Any] = [
                "status": "installed",
                "changedPaths": result.changedPaths.map(\.path),
                "backupRoot": result.backupRoot?.path ?? NSNull(),
                "settingsPath": result.settingsURL.path,
                "bridgePath": result.bridgeURL.path
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([0x0A]))
            return 0
        } catch {
            let message = "AgentBar Claude Code bridge installation failed: \(error.localizedDescription)\n"
            FileHandle.standardError.write(Data(message.utf8))
            return 1
        }
    }
}
