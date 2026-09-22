import XCTest
import AppKit
import SwiftUI
@testable import AgentBar

@MainActor
final class PopoverControllerTests: XCTestCase {
    nonisolated override func setUp() async throws {
        try await super.setUp()
        // The controller is a singleton; start every case from a known state.
        await MainActor.run { PopoverController.shared.resetForTesting() }
    }

    nonisolated override func tearDown() async throws {
        await MainActor.run { PopoverController.shared.resetForTesting() }
        try await super.tearDown()
    }

    func testShowSetsShownStateAndConfiguresPopover() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)

        let state = currentPopoverState()
        XCTAssertTrue(state.isShown)
        XCTAssertNotNil(state.popover)
        XCTAssertEqual(state.popover?.contentSize.width, DetailPopoverView.contentSize.width)
        XCTAssertEqual(state.popover?.contentSize.height, DetailPopoverView.contentSize.height)
        XCTAssertEqual(state.popover?.behavior, .transient)
        XCTAssertTrue(state.popover?.animates ?? false)
        XCTAssertTrue(state.popover?.contentViewController is NSHostingController<DetailPopoverView>)

        PopoverController.shared.hide()
        withExtendedLifetime(window) {}
    }

    func testToggleShowsThenHides() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.toggle(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(currentPopoverState().isShown)

        PopoverController.shared.toggle(relativeTo: button, viewModel: viewModel)
        XCTAssertFalse(currentPopoverState().isShown)
        XCTAssertNil(currentPopoverState().popover)

        PopoverController.shared.hide()
        withExtendedLifetime(window) {}
    }

    // MARK: - Escape

    func testEscapeDismissesOnlyWhileThePopoverIsVisible() {
        XCTAssertEqual(
            PopoverController.keyAction(
                keyCode: PopoverController.escapeKeyCode,
                modifiers: [],
                isShown: true
            ),
            .dismiss
        )
        XCTAssertEqual(
            PopoverController.keyAction(
                keyCode: PopoverController.escapeKeyCode,
                modifiers: [],
                isShown: false
            ),
            .pass
        )
    }

    func testOtherKeysAndCommandEscapeArePassedThrough() {
        // Return, Space, and arrow keys must keep working inside the popover.
        for keyCode: UInt16 in [36, 49, 125, 126] {
            XCTAssertEqual(
                PopoverController.keyAction(keyCode: keyCode, modifiers: [], isShown: true),
                .pass
            )
        }
        XCTAssertEqual(
            PopoverController.keyAction(
                keyCode: PopoverController.escapeKeyCode,
                modifiers: [.command],
                isShown: true
            ),
            .pass,
            "Command-Escape belongs to the system."
        )
        XCTAssertEqual(
            PopoverController.keyAction(
                keyCode: PopoverController.escapeKeyCode,
                modifiers: [.shift],
                isShown: true
            ),
            .dismiss
        )
    }

    func testEscapeHidesTheVisiblePopover() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(currentPopoverState().isShown)

        let consumed = PopoverController.shared.handleKeyDownForTesting(
            keyCode: PopoverController.escapeKeyCode
        )

        XCTAssertTrue(consumed, "Escape must be swallowed rather than forwarded.")
        XCTAssertFalse(currentPopoverState().isShown)
        XCTAssertNil(currentPopoverState().popover)

        PopoverController.shared.hide()
        withExtendedLifetime(window) {}
    }

    func testStatusItemClickToggleStillOpensAndClosesAfterEscapeSupport() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.toggle(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(currentPopoverState().isShown)
        PopoverController.shared.toggle(relativeTo: button, viewModel: viewModel)
        XCTAssertFalse(currentPopoverState().isShown)

        withExtendedLifetime(window) {}
    }

    func testKeyMonitorFollowsThePopoverLifecycleWithoutDuplicating() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        XCTAssertFalse(PopoverController.shared.hasKeyMonitorForTesting)

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(PopoverController.shared.hasKeyMonitorForTesting)

        // Showing again must not stack a second monitor.
        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(PopoverController.shared.hasKeyMonitorForTesting)

        PopoverController.shared.hide()
        XCTAssertFalse(PopoverController.shared.hasKeyMonitorForTesting)

        // A redundant hide must stay safe.
        PopoverController.shared.hide()
        XCTAssertFalse(PopoverController.shared.hasKeyMonitorForTesting)

        withExtendedLifetime(window) {}
    }

    func testInstalledMonitorConsumesARealEscapeKeyDown() throws {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(PopoverController.shared.hasKeyMonitorForTesting)

        let escape = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                isARepeat: false,
                keyCode: PopoverController.escapeKeyCode
            )
        )
        NSApp.sendEvent(escape)

        XCTAssertFalse(
            currentPopoverState().isShown,
            "The installed local monitor must dismiss on a real Escape key down."
        )
        XCTAssertFalse(PopoverController.shared.hasKeyMonitorForTesting)

        PopoverController.shared.hide()
        withExtendedLifetime(window) {}
    }

    // MARK: - Escape on the real popover

    /// The bug this covers: AgentBar is an `LSUIElement` accessory app, so it is
    /// never the active application unless it says so. An inactive app's window
    /// cannot become key, macOS keeps routing key events to the frontmost app,
    /// and the local monitor therefore never sees Escape at all — even though it
    /// works perfectly under XCTest, whose host app is already foreground.
    func testShowActivatesTheAppSoTheRealPopoverCanReceiveKeyEvents() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        XCTAssertFalse(PopoverController.shared.didRequestActivation)

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)

        XCTAssertTrue(
            PopoverController.shared.didRequestActivation,
            "Without activation the popover window can never become key."
        )

        PopoverController.shared.hide()
        withExtendedLifetime(window) {}
    }

    /// The responder-chain path, which is what AppKit itself uses for Escape and
    /// which needs no Accessibility or Input Monitoring permission.
    func testRealPopoverContentAnswersEscapeFromTheResponderChain() throws {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(currentPopoverState().isShown)

        let responder = try XCTUnwrap(
            PopoverController.shared.escapeResponderForTesting,
            "The popover must be hosted by the Escape-aware controller."
        )
        responder.cancelOperation(nil)

        XCTAssertFalse(currentPopoverState().isShown)
        XCTAssertNil(currentPopoverState().popover)
        XCTAssertFalse(
            PopoverController.shared.hasKeyMonitorForTesting,
            "The monitor must not outlive the popover it was installed for."
        )

        withExtendedLifetime(window) {}
    }

    func testResponderChainConsumesEscapeButForwardsOtherKeys() throws {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        let responder = try XCTUnwrap(PopoverController.shared.escapeResponderForTesting)

        // Return must keep working inside the popover.
        responder.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        XCTAssertTrue(
            currentPopoverState().isShown,
            "Only Escape dismisses; other keys stay available to the content."
        )

        // Command-Escape belongs to the system.
        responder.keyDown(
            with: try makeKeyEvent(
                keyCode: PopoverController.escapeKeyCode,
                characters: "\u{1B}",
                modifiers: [.command]
            )
        )
        XCTAssertTrue(currentPopoverState().isShown)

        responder.keyDown(
            with: try makeKeyEvent(
                keyCode: PopoverController.escapeKeyCode,
                characters: "\u{1B}"
            )
        )
        XCTAssertFalse(currentPopoverState().isShown)

        withExtendedLifetime(window) {}
    }

    func testKeyMonitorIsRemovedWhenThePopoverDismissesItself() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(PopoverController.shared.hasKeyMonitorForTesting)

        PopoverController.shared.simulateExternalCloseForTesting()

        XCTAssertFalse(currentPopoverState().isShown)
        XCTAssertFalse(
            PopoverController.shared.hasKeyMonitorForTesting,
            "A self-dismissal must not leak the monitor."
        )

        // A repeat notification must stay safe.
        PopoverController.shared.simulateExternalCloseForTesting()
        XCTAssertFalse(PopoverController.shared.hasKeyMonitorForTesting)

        withExtendedLifetime(window) {}
    }

    // MARK: - Status-item click

    func testClickingTheIconAgainClosesRatherThanReopening() {
        XCTAssertEqual(
            PopoverController.toggleAction(isShown: true, secondsSinceExternalClose: nil),
            .hide
        )
        // The transient popover already dismissed itself on this mouse-down.
        XCTAssertEqual(
            PopoverController.toggleAction(isShown: false, secondsSinceExternalClose: 0),
            .ignore
        )
        XCTAssertEqual(
            PopoverController.toggleAction(isShown: false, secondsSinceExternalClose: 0.1),
            .ignore
        )
        // A later, deliberate click opens normally again.
        XCTAssertEqual(
            PopoverController.toggleAction(
                isShown: false,
                secondsSinceExternalClose: PopoverController.reopenSuppressionInterval
            ),
            .show
        )
        XCTAssertEqual(
            PopoverController.toggleAction(isShown: false, secondsSinceExternalClose: nil),
            .show
        )
    }

    /// An explicit `hide()` — Escape, or opening Settings — must not suppress the
    /// next click, only a dismissal the click itself caused.
    func testExplicitHideDoesNotSuppressTheNextClick() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        PopoverController.shared.hide()

        PopoverController.shared.toggle(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(
            currentPopoverState().isShown,
            "Escape then click must reopen the popover."
        )

        PopoverController.shared.hide()
        withExtendedLifetime(window) {}
    }

    func testSelfDismissalFollowedByTheSameClickDoesNotReopen() {
        let viewModel = UsageViewModel(providers: [])
        let (window, button) = makeButtonWindow()

        PopoverController.shared.show(relativeTo: button, viewModel: viewModel)
        // The transient popover closes on the mouse-down; the button action then
        // runs for that very same click.
        PopoverController.shared.simulateExternalCloseForTesting()
        PopoverController.shared.toggle(relativeTo: button, viewModel: viewModel)

        XCTAssertFalse(
            currentPopoverState().isShown,
            "Clicking the menu-bar icon again must close, not reopen."
        )

        // The click after that opens normally.
        PopoverController.shared.toggle(relativeTo: button, viewModel: viewModel)
        XCTAssertTrue(currentPopoverState().isShown)

        PopoverController.shared.hide()
        withExtendedLifetime(window) {}
    }

    func testEscapeOnAHiddenPopoverDoesNothing() {
        PopoverController.shared.hide()

        let consumed = PopoverController.shared.handleKeyDownForTesting(
            keyCode: PopoverController.escapeKeyCode
        )

        XCTAssertFalse(consumed)
        XCTAssertFalse(currentPopoverState().isShown)
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    private func makeButtonWindow() -> (NSWindow, NSButton) {
        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 120))
        let button = NSButton(title: "Toggle", target: nil, action: nil)
        button.frame = NSRect(x: 40, y: 40, width: 120, height: 32)
        contentView.addSubview(button)

        let window = NSWindow(
            contentRect: contentView.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.contentView = contentView
        window.layoutIfNeeded()
        contentView.layoutSubtreeIfNeeded()
        return (window, button)
    }

    private func currentPopoverState() -> (popover: NSPopover?, isShown: Bool) {
        let mirror = Mirror(reflecting: PopoverController.shared)
        var popover: NSPopover?
        var isShown = false

        for child in mirror.children {
            if child.label == "popover" {
                popover = child.value as? NSPopover
            }
            if child.label == "isShown", let value = child.value as? Bool {
                isShown = value
            }
        }

        return (popover, isShown)
    }
}
