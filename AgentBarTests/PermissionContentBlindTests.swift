import XCTest
@testable import AgentBar

final class PermissionContentBlindTests: XCTestCase {
    func testConstructedPermissionRequestNeverRetainsCommandText() {
        let request = PermissionRequest(
            id: RequestID("req-1"),
            sessionID: SessionID("session-1"),
            provider: .codex,
            harness: .codexRuntime,
            kind: .command,
            title: PermissionKind.command.displayName,
            summary: "Codex requested permission to use Bash.",
            commandPreview: "sudo rm -rf /tmp/cache",
            workingDirectory: URL(fileURLWithPath: "/tmp/project"),
            projectName: "project",
            model: nil,
            providerRisk: nil,
            interactionMode: .unknown,
            createdAt: Date(timeIntervalSince1970: 1),
            decisionDeadline: Date(timeIntervalSince1970: 121)
        )

        XCTAssertNil(request.commandPreview)
        XCTAssertTrue(request.requiresSecondConfirmation)
        XCTAssertFalse(request.summary.contains("sudo"))
        XCTAssertFalse(request.summary.contains("/tmp/cache"))
    }
}
