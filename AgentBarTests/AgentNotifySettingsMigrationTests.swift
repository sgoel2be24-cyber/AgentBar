import XCTest
@testable import AgentBar

final class AgentHookConfigurationCheckerTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testDetectsConfiguredCodexAndClaudeHooks() throws {
        let codexConfig = tempDir.appendingPathComponent("codex.toml")
        try """
        notify = ["/tmp/agentbar-codex-hook.sh"]
        """.write(to: codexConfig, atomically: true, encoding: .utf8)

        let claudeSettings = tempDir.appendingPathComponent("claude.json")
        try """
        {"hooks":{"Stop":[{"hooks":[{"type":"command","command":"scripts/agentbar-hook.sh"}]}]}}
        """.write(to: claudeSettings, atomically: true, encoding: .utf8)

        let checker = AgentHookConfigurationChecker(
            codexConfigURL: codexConfig,
            claudeConfigURLs: [claudeSettings]
        )
        let now = Date(timeIntervalSince1970: 1_739_616_000)
        let status = checker.check(now: now)

        XCTAssertTrue(status.codex.isConfigured)
        XCTAssertTrue(status.claude.isConfigured)
        XCTAssertEqual(status.checkedAt, now)
    }

    func testReportsUnconfiguredHooksWhenAgentBarCommandIsMissing() throws {
        let codexConfig = tempDir.appendingPathComponent("codex.toml")
        try """
        model = "gpt-5.3-codex"
        """.write(to: codexConfig, atomically: true, encoding: .utf8)

        let claudeSettings = tempDir.appendingPathComponent("claude.json")
        try """
        {"hooks":{"Stop":[{"hooks":[{"type":"command","command":"osascript -e 'display notification \\"done\\"'"}]}]}}
        """.write(to: claudeSettings, atomically: true, encoding: .utf8)

        let checker = AgentHookConfigurationChecker(
            codexConfigURL: codexConfig,
            claudeConfigURLs: [claudeSettings]
        )
        let status = checker.check()

        XCTAssertFalse(status.codex.isConfigured)
        XCTAssertFalse(status.claude.isConfigured)
    }

    func testTreatsNotifyInsideTableAsUnconfigured() throws {
        let codexConfig = tempDir.appendingPathComponent("codex.toml")
        try """
        [mcp_servers.chrome-devtools]
        command = "npx"
        notify = ["/tmp/agentbar-codex-hook.sh"]
        """.write(to: codexConfig, atomically: true, encoding: .utf8)

        let checker = AgentHookConfigurationChecker(
            codexConfigURL: codexConfig,
            claudeConfigURLs: []
        )
        let status = checker.check()

        XCTAssertFalse(status.codex.isConfigured)
        XCTAssertTrue(status.codex.detail.contains("not configured"))
    }
}

final class CodexHookReadinessAuditorTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testMissingHooksPreservesExistingNotifyAndReportsNotInstalled() throws {
        let config = tempDir.appendingPathComponent("config.toml")
        try """
        notify = ["/existing/turn-ended"]

        [features]
        hooks = true
        """.write(to: config, atomically: true, encoding: .utf8)

        let report = makeAuditor(config: config).audit()

        XCTAssertTrue(report.existingNotifyConfigured)
        XCTAssertTrue(report.hookFeatureEnabled)
        XCTAssertEqual(report.trust, .notInstalled)
        XCTAssertEqual(report.missingEvents, CodexHookReadinessAuditor.requiredEvents)
    }

    func testCompleteDefinitionRequiresExplicitCodexTrustReview() throws {
        let config = tempDir.appendingPathComponent("config.toml")
        try "[features]\nhooks = true\n".write(to: config, atomically: true, encoding: .utf8)
        let hooks = tempDir.appendingPathComponent("hooks.json")
        let auditor = makeAuditor(config: config, hooks: hooks)
        try XCTUnwrap(auditor.proposedHooksDocument()).write(to: hooks)

        let report = auditor.audit()

        XCTAssertTrue(report.hasCompleteDefinition)
        XCTAssertEqual(report.trust, .installedUntrusted)
        XCTAssertTrue(report.detail.contains("/hooks"))
    }

    func testDisabledFeatureIsReportedWithoutChangingConfiguration() throws {
        let config = tempDir.appendingPathComponent("config.toml")
        let original = "[features]\nhooks = false\n"
        try original.write(to: config, atomically: true, encoding: .utf8)

        let report = makeAuditor(config: config).audit()

        XCTAssertFalse(report.hookFeatureEnabled)
        XCTAssertEqual(report.trust, .disabled)
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), original)
    }

    func testUnrelatedCommandsDoNotCountAsAgentBarEvents() throws {
        let config = tempDir.appendingPathComponent("config.toml")
        try "".write(to: config, atomically: true, encoding: .utf8)
        let hooks = tempDir.appendingPathComponent("hooks.json")
        try """
        {"hooks":{"PermissionRequest":[{"hooks":[{"type":"command","command":"/other/hook"}]}]}}
        """.write(to: hooks, atomically: true, encoding: .utf8)

        let report = makeAuditor(config: config, hooks: hooks).audit()

        XCTAssertTrue(report.hookFileExists)
        XCTAssertTrue(report.installedEvents.isEmpty)
        XCTAssertTrue(report.missingEvents.contains("PermissionRequest"))
    }

    func testProposalUsesBoundedPermissionDeadlineAndStableBridgeCommand() throws {
        let auditor = makeAuditor(config: tempDir.appendingPathComponent("config.toml"))
        let data = try XCTUnwrap(auditor.proposedHooksDocument())
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let groups = try XCTUnwrap(hooks["PermissionRequest"] as? [[String: Any]])
        let handlers = try XCTUnwrap(groups.first?["hooks"] as? [[String: Any]])

        XCTAssertEqual(handlers.first?["command"] as? String, "/private/agentbar-codex-bridge")
        XCTAssertEqual(handlers.first?["timeout"] as? Int, 125)
    }

    private func makeAuditor(
        config: URL,
        hooks: URL? = nil
    ) -> CodexHookReadinessAuditor {
        CodexHookReadinessAuditor(
            homeDirectory: tempDir,
            configURL: config,
            hooksURL: hooks ?? tempDir.appendingPathComponent("hooks.json"),
            bridgeCommand: "/private/agentbar-codex-bridge"
        )
    }
}

final class CodexHookInstallationPlannerTests: XCTestCase {
    private var tempDir: URL!
    private var hooksURL: URL!
    private var sourceURL: URL!
    private var targetURL: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        hooksURL = tempDir.appendingPathComponent(".codex/hooks.json")
        sourceURL = tempDir.appendingPathComponent("bundled-bridge")
        targetURL = tempDir.appendingPathComponent(".agentbar/bin/agentbar-codex-bridge")
        try! Data("bridge-v1".utf8).write(to: sourceURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testPreviewCreatesMissingFilesWithoutTouchingNotifyConfiguration() {
        let preview = makePlanner().preview()

        XCTAssertEqual(preview.hooksAction, .create)
        XCTAssertEqual(preview.bridgeAction, .create)
        XCTAssertTrue(preview.preservesExistingHooks)
        XCTAssertTrue(preview.preservesNotify)
        XCTAssertTrue(preview.backupPaths.isEmpty)
        XCTAssertNil(preview.blockingIssue)
    }

    func testMergePreservesUnrelatedHooksAndPlansBackup() throws {
        try FileManager.default.createDirectory(
            at: hooksURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let existing = Data(
            #"{"description":"keep me","custom":{"flag":true},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"/existing/policy"}]}]}}"#.utf8
        )
        try existing.write(to: hooksURL)

        let planner = makePlanner()
        let merged = try planner.renderMergedHooks(existing: existing)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let preview = planner.preview()

        XCTAssertEqual(root["description"] as? String, "keep me")
        XCTAssertNotNil(root["custom"])
        XCTAssertNotNil(hooks["PreToolUse"])
        XCTAssertNotNil(hooks["PermissionRequest"])
        XCTAssertEqual(preview.hooksAction, .update)
        XCTAssertEqual(preview.backupPaths, [hooksURL])
    }

    func testMalformedExistingHooksBlocksInsteadOfOverwriting() throws {
        try FileManager.default.createDirectory(
            at: hooksURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: hooksURL)

        let preview = makePlanner().preview()

        XCTAssertFalse(preview.isReady)
        XCTAssertTrue(preview.blockingIssue?.contains("will not alter") == true)
        XCTAssertEqual(try Data(contentsOf: hooksURL), Data("not-json".utf8))
    }

    private func makePlanner() -> CodexHookInstallationPlanner {
        CodexHookInstallationPlanner(
            homeDirectory: tempDir,
            hooksURL: hooksURL,
            bridgeSourceURL: sourceURL,
            bridgeTargetURL: targetURL
        )
    }
}

final class CodexHookInstallerTests: XCTestCase {
    private var tempDir: URL!
    private var hooksURL: URL!
    private var sourceURL: URL!
    private var targetURL: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        hooksURL = tempDir.appendingPathComponent(".codex/hooks.json")
        sourceURL = tempDir.appendingPathComponent("bundled-bridge")
        targetURL = tempDir.appendingPathComponent(".agentbar/bin/agentbar-codex-bridge")
        try! Data("bridge-v1".utf8).write(to: sourceURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testInstallCreatesOnlyReviewedTargetsWithRestrictivePermissions() throws {
        let result = try makeInstaller().install(now: Date(timeIntervalSince1970: 1_700_000_000))

        XCTAssertEqual(Set(result.changedPaths), Set([hooksURL, targetURL]))
        XCTAssertNil(result.backupRoot)
        XCTAssertEqual(try Data(contentsOf: targetURL), Data("bridge-v1".utf8))
        let hooksObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL)) as? [String: Any]
        )
        XCTAssertNotNil(hooksObject["hooks"])
        XCTAssertEqual(permissions(at: hooksURL), 0o600)
        XCTAssertEqual(permissions(at: targetURL), 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent(".codex/config.toml").path))
    }

    func testUpdateBacksUpBothFilesAndPreservesOtherHooks() throws {
        try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalHooks = Data(
            #"{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"/existing/policy"}]}]}}"#.utf8
        )
        let originalBridge = Data("bridge-v0".utf8)
        try originalHooks.write(to: hooksURL)
        try originalBridge.write(to: targetURL)

        let result = try makeInstaller().install(now: Date(timeIntervalSince1970: 1_700_000_000))
        let backupRoot = try XCTUnwrap(result.backupRoot)
        let backedHooks = backupRoot.appendingPathComponent(".codex/hooks.json")
        let backedBridge = backupRoot.appendingPathComponent(".agentbar/bin/agentbar-codex-bridge")
        let installedRoot = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: hooksURL)) as? [String: Any]
        )
        let installedHooks = try XCTUnwrap(installedRoot["hooks"] as? [String: Any])

        XCTAssertEqual(try Data(contentsOf: backedHooks), originalHooks)
        XCTAssertEqual(try Data(contentsOf: backedBridge), originalBridge)
        XCTAssertNotNil(installedHooks["PreToolUse"])
        XCTAssertNotNil(installedHooks["PermissionRequest"])
        XCTAssertEqual(try Data(contentsOf: targetURL), Data("bridge-v1".utf8))
    }

    func testSecondInstallIsIdempotent() throws {
        _ = try makeInstaller().install()
        let hooksBefore = try Data(contentsOf: hooksURL)
        let bridgeBefore = try Data(contentsOf: targetURL)

        let result = try makeInstaller().install()

        XCTAssertTrue(result.changedPaths.isEmpty)
        XCTAssertNil(result.backupRoot)
        XCTAssertEqual(try Data(contentsOf: hooksURL), hooksBefore)
        XCTAssertEqual(try Data(contentsOf: targetURL), bridgeBefore)
    }

    func testMalformedHooksRefusesInstallationBeforeWritingBridge() throws {
        try FileManager.default.createDirectory(at: hooksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: hooksURL)

        XCTAssertThrowsError(try makeInstaller().install())
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetURL.path))
        XCTAssertEqual(try Data(contentsOf: hooksURL), Data("not-json".utf8))
    }

    private func makeInstaller() -> CodexHookInstaller {
        CodexHookInstaller(
            homeDirectory: tempDir,
            hooksURL: hooksURL,
            bridgeSourceURL: sourceURL,
            bridgeTargetURL: targetURL
        )
    }

    private func permissions(at url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}

final class AgentNotifySettingsMigratorTests: XCTestCase {
    func testMergesLegacyInputToggleKeysIntoUnifiedSetting() {
        let suiteName = "AgentBarTests.AgentNotifySettingsMigrator.InputMerge.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create UserDefaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: "notificationPermissionRequiredEnabled")
        defaults.set(true, forKey: "notificationDecisionRequiredEnabled")

        AgentNotifySettingsMigrator.migrateIfNeeded(defaults: defaults)

        XCTAssertEqual(defaults.object(forKey: "notificationInputRequiredEnabled") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "notificationPermissionRequiredEnabled"))
        XCTAssertNil(defaults.object(forKey: "notificationDecisionRequiredEnabled"))
    }

    func testMergesAlertLegacyInputToggleKeysIntoUnifiedSetting() {
        let suiteName = "AgentBarTests.AgentNotifySettingsMigrator.AlertInputMerge.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create UserDefaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: "alertPermissionRequiredEnabled")
        defaults.set(true, forKey: "alertDecisionRequiredEnabled")

        AgentNotifySettingsMigrator.migrateIfNeeded(defaults: defaults)

        XCTAssertEqual(defaults.object(forKey: "notificationInputRequiredEnabled") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "alertPermissionRequiredEnabled"))
        XCTAssertNil(defaults.object(forKey: "alertDecisionRequiredEnabled"))
    }

    func testDoesNotOverwriteUnifiedInputSetting() {
        let suiteName = "AgentBarTests.AgentNotifySettingsMigrator.InputNoOverwrite.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create UserDefaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: "notificationInputRequiredEnabled")
        defaults.set(true, forKey: "notificationPermissionRequiredEnabled")
        defaults.set(true, forKey: "notificationDecisionRequiredEnabled")

        AgentNotifySettingsMigrator.migrateIfNeeded(defaults: defaults)

        XCTAssertEqual(defaults.object(forKey: "notificationInputRequiredEnabled") as? Bool, false)
        XCTAssertNil(defaults.object(forKey: "notificationPermissionRequiredEnabled"))
        XCTAssertNil(defaults.object(forKey: "notificationDecisionRequiredEnabled"))
    }

    func testMigratesLegacyKeysAndRemovesOldKeys() {
        let suiteName = "AgentBarTests.AgentNotifySettingsMigrator.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create UserDefaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: "alertsEnabled")
        defaults.set(true, forKey: "alertShowMessagePreview")
        defaults.set(0.5, forKey: "alertSoundVolume")
        defaults.set(1_739_616_000.5, forKey: "alertLastSeen_openai_codex")
        defaults.set(["abc"], forKey: "alertLastSeen_openai_codex_eventIDs")
        defaults.set(2, forKey: "alertLastSeen_openai_codex_cursorSchemaVersion")
        defaults.set(5.0, forKey: "alertPollingSeconds")

        AgentNotifySettingsMigrator.migrateIfNeeded(defaults: defaults)

        XCTAssertEqual(defaults.object(forKey: "notificationsEnabled") as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: "notificationShowMessagePreview") as? Bool, true)
        XCTAssertEqual(defaults.double(forKey: "notificationSoundVolume"), 0.5, accuracy: 0.000_001)
        XCTAssertEqual(defaults.double(forKey: "notificationLastSeen_openai_codex"), 1_739_616_000.5, accuracy: 0.000_001)
        XCTAssertEqual(defaults.stringArray(forKey: "notificationLastSeen_openai_codex_eventIDs"), ["abc"])
        XCTAssertEqual(defaults.integer(forKey: "notificationLastSeen_openai_codex_cursorSchemaVersion"), 2)

        XCTAssertNil(defaults.object(forKey: "alertsEnabled"))
        XCTAssertNil(defaults.object(forKey: "alertShowMessagePreview"))
        XCTAssertNil(defaults.object(forKey: "alertSoundVolume"))
        XCTAssertNil(defaults.object(forKey: "alertLastSeen_openai_codex"))
        XCTAssertNil(defaults.object(forKey: "alertLastSeen_openai_codex_eventIDs"))
        XCTAssertNil(defaults.object(forKey: "alertLastSeen_openai_codex_cursorSchemaVersion"))
        XCTAssertNil(defaults.object(forKey: "alertPollingSeconds"))
    }

    func testDoesNotOverwriteExistingNotificationValues() {
        let suiteName = "AgentBarTests.AgentNotifySettingsMigrator.NoOverwrite.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create UserDefaults suite")
            return
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: "notificationsEnabled")
        defaults.set(true, forKey: "alertsEnabled")

        AgentNotifySettingsMigrator.migrateIfNeeded(defaults: defaults)

        XCTAssertEqual(defaults.object(forKey: "notificationsEnabled") as? Bool, false)
        XCTAssertNil(defaults.object(forKey: "alertsEnabled"))
    }
}
