import Cocoa
import SwiftUI

/// What a key press should do while the popover is on screen.
enum PopoverKeyAction: Hashable, Sendable {
    /// Let the event through untouched.
    case pass
    /// Close the popover and swallow the event.
    case dismiss
}

/// What a status-item click should do.
enum PopoverToggleAction: Hashable, Sendable {
    case show
    case hide
    /// The popover already closed itself on this very mouse-down; re-opening
    /// would make the click look like it did nothing.
    case ignore
}

/// Hosts the popover content and answers Escape from the AppKit responder chain.
///
/// This is the permission-free route: `cancelOperation(_:)` is the standard
/// Escape action AppKit sends down the responder chain, so no Accessibility or
/// Input Monitoring consent is involved. It only fires once the popover window
/// is key, which is exactly what ``PopoverController/show(relativeTo:viewModel:agentCoordinator:refreshCoordinator:approvalCoordinator:)``
/// now guarantees by activating the app.
final class EscapeDismissingHostingController<Content: View>: NSHostingController<Content> {
    var onCancel: (@MainActor () -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        let action = PopoverController.keyAction(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            isShown: true
        )
        guard action == .dismiss else {
            super.keyDown(with: event)
            return
        }
        onCancel?()
    }
}

@MainActor
final class PopoverController {
    static let shared = PopoverController()

    /// `kVK_Escape`.
    static let escapeKeyCode: UInt16 = 53

    /// A `.transient` popover dismisses itself on the same mouse-down that also
    /// fires the status-item action. Ignoring a toggle that lands inside this
    /// window is what keeps "click the icon again" closing the popover instead
    /// of immediately re-opening it.
    static let reopenSuppressionInterval: TimeInterval = 0.25

    /// AgentBar is an `LSUIElement` accessory app, so it is never the active
    /// application unless it says so. That is the whole reason Escape used to do
    /// nothing: an inactive app's window cannot become key, macOS keeps routing
    /// key events to the frontmost regular app, and a local `NSEvent` monitor
    /// therefore never sees the key down at all. Under XCTest the host app is
    /// already a regular foreground app, which is why the monitor always worked
    /// in tests — so the activation is recorded rather than performed there, and
    /// the suite never steals focus from whatever the user is doing.
    static let isRunningUnitTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    private var popover: NSPopover?
    private var isShown = false
    private var keyMonitor: Any?
    private var lastExternalCloseAt: Date?
    private var didActivateApp = false

    /// Set on every `show`, whether or not the activation is actually performed.
    private(set) var didRequestActivation = false

    private init() {}

    /// Pure decision used by the responder chain, the live monitor, and tests.
    ///
    /// Escape only dismisses; it never confirms, denies, or otherwise changes
    /// state. A Command-modified Escape belongs to the system, so it passes
    /// through untouched.
    static func keyAction(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isShown: Bool
    ) -> PopoverKeyAction {
        guard isShown, keyCode == escapeKeyCode else { return .pass }
        guard !modifiers.contains(.command) else { return .pass }
        return .dismiss
    }

    /// Pure decision for a status-item click.
    static func toggleAction(
        isShown: Bool,
        secondsSinceExternalClose: TimeInterval?
    ) -> PopoverToggleAction {
        if isShown { return .hide }
        if let secondsSinceExternalClose,
           secondsSinceExternalClose >= 0,
           secondsSinceExternalClose < reopenSuppressionInterval {
            return .ignore
        }
        return .show
    }

    func toggle(
        relativeTo button: NSButton,
        viewModel: UsageViewModel,
        agentCoordinator: AgentBarStateCoordinator? = nil,
        refreshCoordinator: ManualRefreshCoordinator? = nil,
        approvalCoordinator: CodexDesktopApprovalCoordinator? = nil
    ) {
        let action = Self.toggleAction(
            isShown: isShown,
            secondsSinceExternalClose: lastExternalCloseAt.map { Date().timeIntervalSince($0) }
        )

        switch action {
        case .hide:
            hide()
        case .show:
            show(
                relativeTo: button,
                viewModel: viewModel,
                agentCoordinator: agentCoordinator,
                refreshCoordinator: refreshCoordinator,
                approvalCoordinator: approvalCoordinator
            )
        case .ignore:
            // The dismissal already happened; consume this click and allow the
            // next one to open normally.
            lastExternalCloseAt = nil
        }
    }

    func show(
        relativeTo button: NSButton,
        viewModel: UsageViewModel,
        agentCoordinator: AgentBarStateCoordinator? = nil,
        refreshCoordinator: ManualRefreshCoordinator? = nil,
        approvalCoordinator: CodexDesktopApprovalCoordinator? = nil
    ) {
        let popover = NSPopover()
        popover.contentSize = NSSize(
            width: DetailPopoverView.contentSize.width,
            height: DetailPopoverView.contentSize.height
        )
        popover.behavior = .transient
        popover.animates = true

        let controller = EscapeDismissingHostingController(
            rootView: DetailPopoverView(
                viewModel: viewModel,
                agentCoordinator: agentCoordinator,
                refreshCoordinator: refreshCoordinator,
                approvalCoordinator: approvalCoordinator
            )
        )
        controller.onCancel = { [weak self] in
            self?.hide()
        }
        popover.contentViewController = controller

        // Become the active app *before* showing, so the popover window can
        // become key and actually receive the Escape key down.
        activateForKeyboardInput()

        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.delegate = PopoverDelegateHandler.shared
        self.popover = popover
        isShown = true
        lastExternalCloseAt = nil
        installKeyMonitor()

        DispatchQueue.main.async {
            guard let window = popover.contentViewController?.view.window else { return }
            // Clear first responder so no button shows a focus ring on open;
            // the key window itself is all Escape handling needs.
            window.makeFirstResponder(nil)
            window.makeKey()
        }
    }

    func hide() {
        removeKeyMonitor()
        let closing = popover
        // Cleared first so the delegate callback recognises this as our own
        // close and does not arm the re-open suppression window.
        popover = nil
        isShown = false
        lastExternalCloseAt = nil
        closing?.performClose(nil)
        deactivateIfNeeded()
    }

    /// The popover dismissed itself — an outside click, or a second click on the
    /// status item, which `.transient` behaviour handles before our action runs.
    fileprivate func popoverClosedExternally() {
        guard isShown || popover != nil else { return }
        removeKeyMonitor()
        popover = nil
        isShown = false
        lastExternalCloseAt = Date()
        deactivateIfNeeded()
    }

    // MARK: - Activation

    private func activateForKeyboardInput() {
        didRequestActivation = true
        guard !Self.isRunningUnitTests else { return }
        NSApp.activate()
        didActivateApp = true
    }

    /// Hand focus back to whatever the user was in, but never while AgentBar is
    /// showing an ordinary window such as Settings.
    ///
    /// Deferred by one run-loop turn because "open Settings" hides the popover
    /// first and orders its window front immediately afterwards; checking then
    /// sees the window that is about to take focus.
    private func deactivateIfNeeded() {
        guard didActivateApp else { return }
        didActivateApp = false
        DispatchQueue.main.async {
            let hasOrdinaryWindow = NSApp.windows.contains {
                $0.isVisible && $0.styleMask.contains(.titled)
            }
            guard !hasOrdinaryWindow else { return }
            NSApp.deactivate()
        }
    }

    // MARK: - Escape handling

    /// Installed with the popover and removed with it, so exactly one monitor
    /// exists while the popover is visible and none exists afterwards.
    ///
    /// A *local* monitor is deliberate: it only sees events already delivered to
    /// AgentBar, so it needs no Accessibility or Input Monitoring consent. It is
    /// the primary Escape path now that the app activates on show, and the
    /// responder-chain handler in ``EscapeDismissingHostingController`` backs it
    /// up once focus moves inside the popover.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let action = Self.keyAction(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                isShown: self.isShown
            )
            guard action == .dismiss else { return event }
            self.hide()
            return nil
        }
    }

    private func removeKeyMonitor() {
        guard let keyMonitor else { return }
        NSEvent.removeMonitor(keyMonitor)
        self.keyMonitor = nil
    }

    #if DEBUG
    var hasKeyMonitorForTesting: Bool { keyMonitor != nil }

    var escapeResponderForTesting: EscapeDismissingHostingController<DetailPopoverView>? {
        popover?.contentViewController as? EscapeDismissingHostingController<DetailPopoverView>
    }

    /// Drives the same code path the live monitor uses, without synthesising an
    /// `NSEvent`. Returns `true` when the press was consumed.
    @discardableResult
    func handleKeyDownForTesting(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let action = Self.keyAction(keyCode: keyCode, modifiers: modifiers, isShown: isShown)
        guard action == .dismiss else { return false }
        hide()
        return true
    }

    /// Simulates the popover dismissing itself, so the status-item click path
    /// can be tested without a window server.
    func simulateExternalCloseForTesting() {
        popoverClosedExternally()
    }

    func resetForTesting() {
        hide()
        lastExternalCloseAt = nil
        didRequestActivation = false
    }
    #endif
}

// Simple delegate to track popover closure
@MainActor
private final class PopoverDelegateHandler: NSObject, NSPopoverDelegate {
    static let shared = PopoverDelegateHandler()

    nonisolated func popoverDidClose(_ notification: Notification) {
        // AppKit delivers this on the main thread. Handling it synchronously is
        // what lets the status-item click see the close that its own mouse-down
        // just caused.
        MainActor.assumeIsolated {
            PopoverController.shared.popoverClosedExternally()
        }
    }
}
