import XCTest
@testable import AgentBar

final class CursorSessionMapperTests: XCTestCase {

    private func header(
        id: String = "7cfc78f0-9f5a-42d3-b6f9-9ec13f30d307",
        blocking: Bool = false,
        unread: Bool = false,
        archived: Bool = false,
        subagent: Bool = false,
        draft: Bool = false,
        updatedAt: Date? = Date(timeIntervalSince1970: 1_785_489_585)
    ) -> CursorComposerHeader {
        CursorComposerHeader(
            composerId: id,
            workspaceId: "ws",
            createdAt: Date(timeIntervalSince1970: 1_785_489_000),
            lastUpdatedAt: updatedAt,
            isArchived: archived,
            isSubagent: subagent,
            hasBlockingPendingActions: blocking,
            hasUnreadMessages: unread,
            isDraft: draft
        )
    }

    private func metadata(
        status: String? = "none",
        mode: String? = "agent",
        model: CursorModelConfig? = nil,
        generating: Int = 0,
        continuing: Bool = false
    ) -> CursorComposerMetadata {
        CursorComposerMetadata(
            composerId: "7cfc78f0-9f5a-42d3-b6f9-9ec13f30d307",
            status: status,
            unifiedMode: mode,
            modelConfig: model,
            generatingBubbleCount: generating,
            isContinuationInProgress: continuing
        )
    }

    // MARK: - Model and effort

    /// The live shape captured from Cursor's own store on 2026-08-10.
    func testModelAndEffortAreReadFromTheSelectedModel() throws {
        let json = """
        {
          "composerId": "abc",
          "modelConfig": {
            "modelName": "grok-4.5",
            "maxMode": false,
            "selectedModels": [{
              "modelId": "grok-4.5",
              "parameters": [
                {"id": "effort", "value": "medium"},
                {"id": "fast", "value": "false"}
              ]
            }]
          }
        }
        """
        let decoded = try JSONDecoder().decode(
            CursorComposerMetadata.self,
            from: Data(json.utf8)
        )
        let identity = try XCTUnwrap(
            CursorSessionMapper.modelIdentity(metadata: decoded, observedAt: Date())
        )
        XCTAssertEqual(identity.identifier, "grok-4.5")
        XCTAssertEqual(identity.displayName, "Grok 4.5")
        XCTAssertEqual(identity.reasoningEffortOrVariant, "medium")
        XCTAssertEqual(identity.provenance, .localSessionMetadata)
        XCTAssertEqual(identity.compactLabel, "Grok 4.5 · medium")
    }

    func testComposerModelIsDisplayedWithItsFamilyName() {
        XCTAssertEqual(
            CursorSessionMapper.displayName(forModel: "composer-2.5"),
            "Composer 2.5"
        )
        XCTAssertEqual(CursorSessionMapper.displayName(forModel: "gpt-5.6"), "gpt-5.6")
    }

    /// Cursor's `default` is the auto-router placeholder, not a model. Showing
    /// it as one would name a model the user is not demonstrably running.
    func testAutoRouterPlaceholderYieldsNoModel() {
        let config = CursorModelConfig(
            modelName: "default",
            maxMode: false,
            selectedModels: [CursorSelectedModel(modelId: "default", parameters: [])]
        )
        XCTAssertNil(config.resolvedModelIdentifier)
        XCTAssertNil(
            CursorSessionMapper.modelIdentity(
                metadata: metadata(model: config),
                observedAt: Date()
            )
        )
    }

    func testMaxModeBecomesPartOfTheVariantLabel() {
        let withEffort = CursorModelConfig(
            modelName: "grok-4.5",
            maxMode: true,
            selectedModels: [
                CursorSelectedModel(
                    modelId: "grok-4.5",
                    parameters: [CursorModelParameter(id: "effort", value: "high")]
                )
            ]
        )
        XCTAssertEqual(CursorSessionMapper.variantLabel(for: withEffort), "high · max")

        let maxOnly = CursorModelConfig(
            modelName: "composer-2.5",
            maxMode: true,
            selectedModels: [CursorSelectedModel(modelId: "composer-2.5", parameters: [])]
        )
        XCTAssertEqual(CursorSessionMapper.variantLabel(for: maxOnly), "max")

        let neither = CursorModelConfig(
            modelName: "composer-2.5",
            maxMode: false,
            selectedModels: [CursorSelectedModel(modelId: "composer-2.5", parameters: [])]
        )
        XCTAssertNil(CursorSessionMapper.variantLabel(for: neither))
    }

    /// Only allowlisted parameters are read; anything else Cursor starts
    /// emitting is ignored rather than surfaced blind.
    func testUnknownModelParametersAreIgnored() {
        let model = CursorSelectedModel(
            modelId: "grok-4.5",
            parameters: [CursorModelParameter(id: "systemPrompt", value: "secret")]
        )
        XCTAssertNil(model.parameter(named: "systemPrompt"))
        XCTAssertNil(model.parameter(named: "effort"))
    }

    // MARK: - State

    func testGeneratingComposerIsWorking() {
        XCTAssertEqual(
            CursorSessionMapper.state(metadata: metadata(generating: 2), header: header()),
            .working
        )
        XCTAssertEqual(
            CursorSessionMapper.state(metadata: metadata(continuing: true), header: header()),
            .working
        )
    }

    /// A blocking pending action outranks generation: the composer can be
    /// mid-stream and still be unable to continue without the user.
    func testBlockingActionOutranksGeneration() {
        XCTAssertEqual(
            CursorSessionMapper.state(
                metadata: metadata(generating: 3),
                header: header(blocking: true)
            ),
            .waitingPermission
        )
    }

    func testUnreadMessagesNeedInput() {
        XCTAssertEqual(
            CursorSessionMapper.state(metadata: metadata(), header: header(unread: true)),
            .waitingInput
        )
    }

    func testCompletedStatusIsReported() {
        XCTAssertEqual(
            CursorSessionMapper.state(metadata: metadata(status: "completed"), header: header()),
            .completed
        )
    }

    /// Silence is never read as work: the resting `none` value and any
    /// unrecognised status both fail closed to inactive.
    func testRestingAndUnknownStatusAreNotTreatedAsWorking() {
        for status in ["none", "some-future-status", ""] {
            let state = CursorSessionMapper.state(
                metadata: metadata(status: status),
                header: header()
            )
            XCTAssertEqual(state, .inactive, "status \(status)")
            XCTAssertFalse(state.isWorking)
        }
    }

    // MARK: - Session construction

    func testDraftArchivedAndSubagentComposersAreNotShown() {
        for header in [
            header(archived: true),
            header(subagent: true),
            header(draft: true)
        ] {
            XCTAssertNil(
                CursorSessionMapper.session(
                    metadata: metadata(),
                    header: header,
                    observedAt: Date()
                )
            )
        }
    }

    func testSessionCarriesCursorIdentityAndProvenance() throws {
        let session = try XCTUnwrap(
            CursorSessionMapper.session(
                metadata: metadata(
                    model: CursorModelConfig(
                        modelName: "composer-2.5",
                        maxMode: false,
                        selectedModels: [
                            CursorSelectedModel(
                                modelId: "composer-2.5",
                                parameters: [CursorModelParameter(id: "fast", value: "true")]
                            )
                        ]
                    )
                ),
                header: header(),
                observedAt: Date()
            )
        )
        XCTAssertEqual(session.provider, .cursor)
        XCTAssertEqual(session.harness, .cursorComposer)
        XCTAssertEqual(session.source.integration, .cursorLocalSession)
        XCTAssertEqual(session.harnessModelLabel, "Cursor · Composer 2.5")
    }

    /// The row label is built from the mode and an opaque id fragment — never
    /// from Cursor's conversation title, which is derived from the user's first
    /// message.
    func testDisplayNameUsesModeAndOpaqueReferenceOnly() {
        let name = CursorSessionMapper.displayName(metadata: metadata(), header: header())
        XCTAssertEqual(name, "Cursor Agent 7cfc78f0")

        let chat = CursorSessionMapper.displayName(
            metadata: metadata(mode: "chat"),
            header: header()
        )
        XCTAssertEqual(chat, "Cursor Chat 7cfc78f0")
    }

    func testMissingModelDegradesRatherThanGuessing() throws {
        let session = try XCTUnwrap(
            CursorSessionMapper.session(
                metadata: metadata(),
                header: header(),
                observedAt: Date()
            )
        )
        XCTAssertNil(session.model)
        XCTAssertEqual(session.harnessModelLabel, "Cursor · Model unavailable")
    }
}
