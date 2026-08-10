import AppKit
import ApplicationServices

/// The real Accessibility implementation behind ``CodexDesktopApprovalCoordinator``.
///
/// Scope rules, all enforced here:
/// - Only a running application whose bundle identifier is in
///   ``CodexDesktopApplicationIdentity/allowedBundleIdentifiers`` is ever opened
///   as an `AXUIElement`. No other process is inspected.
/// - Only `AXRole`, `AXTitle`, and `AXEnabled` are read, and the title is folded
///   into a ``CodexApprovalControl`` before it leaves ``matchedControl(of:)``.
///   `AXValue`, `AXDescription`, and `AXHelp` — which could carry prompt or
///   command text — are never requested.
/// - Traversal is bounded in depth and node count so a large window tree cannot
///   turn a popover refresh into a long walk.
/// - `AXIsProcessTrustedWithOptions` is only called with the prompt option from
///   an explicit user action in Settings.
@MainActor
final class AXCodexDesktopApprovalDriver: CodexDesktopAccessibilityDriving {
    private static let maximumDepth = 12
    private static let maximumVisitedNodes = 600
    private static let maximumWindows = 8

    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    // MARK: - Trust

    func isProcessTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    /// `kAXTrustedCheckOptionPrompt` is imported as a mutable global, so the
    /// documented key string is used directly to stay concurrency-safe.
    private static let trustedCheckOptionPromptKey = "AXTrustedCheckOptionPrompt"

    func requestTrustPrompt() {
        let options = [Self.trustedCheckOptionPromptKey: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else { return }
        workspace.open(url)
    }

    // MARK: - Observation

    func observeApprovalControls(at now: Date) -> CodexApprovalObservation? {
        guard let application = targetApplication() else { return nil }
        let pid = application.processIdentifier
        guard pid > 0 else { return nil }

        let appElement = AXUIElementCreateApplication(pid)
        let windows = copyElements(of: appElement, attribute: kAXWindowsAttribute)
            .prefix(Self.maximumWindows)

        // Handles are only valid for the observation that produced them.
        elementCache.removeAll(keepingCapacity: true)
        cachedProcessIdentifiers.removeAll(keepingCapacity: true)
        cachedControls.removeAll(keepingCapacity: true)

        var candidates: [CodexApprovalControlCandidate] = []
        for (index, window) in windows.enumerated() {
            // The window identity is an opaque, position-derived token. It exists
            // only to prove that a matched pair lives in one window; it carries
            // no title or content.
            let windowIdentity = "\(pid).window.\(index)"
            var visited = 0
            collectControls(
                in: window,
                pid: pid,
                windowIdentity: windowIdentity,
                depth: 0,
                visited: &visited,
                into: &candidates
            )
        }

        return CodexApprovalObservation(
            processIdentifier: pid,
            bundleIdentifier: application.bundleIdentifier,
            candidates: candidates,
            observedAt: now
        )
    }

    func press(_ handle: AccessibilityElementHandle, processIdentifier: pid_t) -> Bool {
        guard let element = elementCache[handle],
              cachedProcessIdentifiers[handle] == processIdentifier,
              let expectedControl = cachedControls[handle] else {
            return false
        }
        // Re-verify identity at press time: a handle matched moments ago must
        // still belong to the same verified process and still be an enabled
        // control with the same recognised label.
        guard let application = targetApplication(),
              application.processIdentifier == processIdentifier,
              matchedControl(of: element) == expectedControl,
              isEnabled(element) else {
            return false
        }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    // MARK: - Target lookup

    private func targetApplication() -> NSRunningApplication? {
        workspace.runningApplications.first {
            CodexDesktopApplicationIdentity.isTrusted(bundleIdentifier: $0.bundleIdentifier)
                && !$0.isTerminated
        }
    }

    // MARK: - Traversal

    /// Handles are only valid for the observation that produced them; the cache
    /// is rebuilt on every scan so a stale element can never be pressed.
    private var elementCache: [AccessibilityElementHandle: AXUIElement] = [:]
    private var cachedProcessIdentifiers: [AccessibilityElementHandle: pid_t] = [:]
    private var cachedControls: [AccessibilityElementHandle: CodexApprovalControl] = [:]
    private var handleSequence = 0

    private func collectControls(
        in element: AXUIElement,
        pid: pid_t,
        windowIdentity: String,
        depth: Int,
        visited: inout Int,
        into candidates: inout [CodexApprovalControlCandidate]
    ) {
        guard depth <= Self.maximumDepth, visited < Self.maximumVisitedNodes else { return }
        visited += 1

        if let control = matchedControl(of: element) {
            handleSequence += 1
            let handle = AccessibilityElementHandle("\(windowIdentity).control.\(handleSequence)")
            elementCache[handle] = element
            cachedProcessIdentifiers[handle] = pid
            cachedControls[handle] = control
            candidates.append(
                CodexApprovalControlCandidate(
                    handle: handle,
                    control: control,
                    processIdentifier: pid,
                    windowIdentity: windowIdentity,
                    isEnabled: isEnabled(element)
                )
            )
            return
        }

        for child in copyElements(of: element, attribute: kAXChildrenAttribute) {
            collectControls(
                in: child,
                pid: pid,
                windowIdentity: windowIdentity,
                depth: depth + 1,
                visited: &visited,
                into: &candidates
            )
        }
    }

    /// Reads only the role and title, and immediately folds the title into a
    /// known control. The raw label is never returned or stored.
    private func matchedControl(of element: AXUIElement) -> CodexApprovalControl? {
        guard let role = copyString(of: element, attribute: kAXRoleAttribute),
              role == kAXButtonRole else {
            return nil
        }
        return CodexApprovalControlMatcher.control(
            forTitle: copyString(of: element, attribute: kAXTitleAttribute)
        )
    }

    private func isEnabled(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXEnabledAttribute as CFString,
            &value
        ) == .success else {
            return false
        }
        return (value as? Bool) ?? false
    }

    private func copyElements(of element: AXUIElement, attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        ) == .success else {
            return []
        }
        return value as? [AXUIElement] ?? []
    }

    private func copyString(of element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        ) == .success else {
            return nil
        }
        return value as? String
    }
}
