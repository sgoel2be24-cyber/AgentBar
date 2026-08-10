import XCTest
@testable import AgentBar

/// Cursor's `composerData` blob is the richest content source AgentBar has ever
/// read from: prompt text, assistant text, tool output, todos, and code blocks
/// all sit beside the metadata this integration wants.
///
/// These tests are the enforcement of the project's privacy invariant for that
/// blob. They fail if the allowlist ever grows to include a content field, or if
/// content survives a decode.
final class CursorPrivacyBoundaryTests: XCTestCase {

    /// Fields observed in the real blob that carry conversation content.
    private static let contentKeys: Set<String> = [
        "text",
        "richText",
        "conversationMap",
        "fullConversationHeadersOnly",
        "todos",
        "codeBlockData",
        "context",
        "queueItems",
        "addedFiles",
        "newlyCreatedFiles",
        "originalFileStates",
        "allAttachedFileCodeChunksUris",
        "capabilityContexts",
        "blobEncryptionKey",
        "speculativeSummarizationEncryptionKey"
    ]

    func testAllowlistExcludesEveryKnownContentField() {
        XCTAssertTrue(
            CursorComposerMetadata.allowedKeys.isDisjoint(with: Self.contentKeys),
            """
            A content-bearing key entered the Cursor metadata allowlist: \
            \(CursorComposerMetadata.allowedKeys.intersection(Self.contentKeys))
            """
        )
    }

    func testAllowlistIsExactlyTheMetadataFields() {
        XCTAssertEqual(
            CursorComposerMetadata.allowedKeys,
            [
                "composerId",
                "status",
                "unifiedMode",
                "modelConfig",
                "generatingBubbleIds",
                "isContinuationInProgress",
                "totalLinesAdded",
                "totalLinesRemoved"
            ]
        )
    }

    /// A blob laced with content decodes successfully and carries none of it.
    func testContentFieldsAreDiscardedByTheDecoder() throws {
        let json = """
        {
          "composerId": "abc-123",
          "status": "completed",
          "unifiedMode": "agent",
          "text": "my secret prompt about the acquisition",
          "richText": "{\\"root\\":\\"secret rich text\\"}",
          "conversationMap": {"bubble-1": {"text": "assistant reply"}},
          "todos": [{"content": "secret todo"}],
          "codeBlockData": {"file.swift": "let apiKey = 42"},
          "context": {"fileSelections": ["/Users/someone/secret.txt"]},
          "generatingBubbleIds": ["bubble-1", "bubble-2"],
          "isContinuationInProgress": false,
          "totalLinesAdded": 5,
          "totalLinesRemoved": 2
        }
        """
        let decoded = try JSONDecoder().decode(
            CursorComposerMetadata.self,
            from: Data(json.utf8)
        )

        XCTAssertEqual(decoded.composerId, "abc-123")
        XCTAssertEqual(decoded.status, "completed")
        // The generating list is reduced to a count; the identifiers are dropped.
        XCTAssertEqual(decoded.generatingBubbleCount, 2)

        // Nothing reachable from the decoded value may contain the content.
        let dumped = String(describing: decoded)
        for secret in [
            "secret prompt",
            "secret rich text",
            "assistant reply",
            "secret todo",
            "apiKey",
            "secret.txt",
            "bubble-1"
        ] {
            XCTAssertFalse(
                dumped.contains(secret),
                "content leaked into the decoded metadata: \(secret)"
            )
        }
    }

    /// The session that reaches the store must not carry content either — in
    /// particular the display name is built from the mode and an id fragment,
    /// never from a conversation title.
    func testMappedSessionCarriesNoConversationContent() throws {
        let metadata = CursorComposerMetadata(
            composerId: "abc-123-def",
            status: "none",
            unifiedMode: "agent",
            modelConfig: CursorModelConfig(
                modelName: "grok-4.5",
                maxMode: false,
                selectedModels: [
                    CursorSelectedModel(
                        modelId: "grok-4.5",
                        parameters: [CursorModelParameter(id: "effort", value: "medium")]
                    )
                ]
            ),
            generatingBubbleCount: 1
        )
        let header = CursorComposerHeader(
            composerId: "abc-123-def",
            lastUpdatedAt: Date()
        )
        let session = try XCTUnwrap(
            CursorSessionMapper.session(
                metadata: metadata,
                header: header,
                observedAt: Date()
            )
        )
        XCTAssertNil(session.currentActivity)
        XCTAssertNil(session.workingDirectory)
        XCTAssertNil(session.projectName)
        XCTAssertEqual(session.displayName, "Cursor Agent abc")
    }

    /// Only the two documented parameter identifiers are readable, so a future
    /// `systemPrompt`-style parameter cannot be surfaced by accident.
    func testOnlyDocumentedModelParametersAreReadable() {
        XCTAssertEqual(CursorSelectedModel.allowedParameterIDs, ["effort", "fast"])
    }

    /// The header blob is read through an equally narrow type.
    func testHeaderFlagsDecodeIgnoresEverythingElse() throws {
        let flags = try XCTUnwrap(
            CursorLocalSessionReader.decodeHeaderFlags(
                """
                {"hasBlockingPendingActions": true,
                 "name": "Refactor the billing secret",
                 "isDraft": false}
                """
            )
        )
        XCTAssertEqual(flags.hasBlockingPendingActions, true)
        XCTAssertEqual(flags.isDraft, false)
        XCTAssertFalse(String(describing: flags).contains("billing secret"))
    }
}
