import Cocoa
import SwiftUI
import Combine

@MainActor
final class StatusBarController {
    private var statusItem: NSStatusItem?
    private var hostingView: NSHostingView<StackedBarView>?
    private var cancellables: Set<AnyCancellable> = []
    private var setupRetryCount = 0
    private let maxSetupRetries = 10

    private let viewModel: UsageViewModel
    private let agentCoordinator: AgentBarStateCoordinator?
    private let refreshCoordinator: ManualRefreshCoordinator?
    private let approvalCoordinator: CodexDesktopApprovalCoordinator?
    private var workingSessions: [AgentSession] = []
    private var attentionSessions: [AgentSession] = []
    private var pendingRequestCount = 0

    init(
        viewModel: UsageViewModel,
        agentCoordinator: AgentBarStateCoordinator? = nil,
        refreshCoordinator: ManualRefreshCoordinator? = nil,
        approvalCoordinator: CodexDesktopApprovalCoordinator? = nil
    ) {
        self.viewModel = viewModel
        self.agentCoordinator = agentCoordinator
        self.refreshCoordinator = refreshCoordinator
        self.approvalCoordinator = approvalCoordinator
    }

    func setup() {
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(
                withLength: StatusBarDisplayPlanner.AgentPresentation.idle.statusItemLength
            )
        }

        guard let button = statusItem?.button else {
            retrySetup()
            return
        }

        setupRetryCount = 0
        hostingView?.removeFromSuperview()

        let barView = makeBarView()
        let hosting = NSHostingView(rootView: barView)
        hosting.frame = button.bounds
        hosting.autoresizingMask = [.width, .height]
        button.addSubview(hosting)
        self.hostingView = hosting

        if cancellables.isEmpty {
            // Observe ViewModel changes
            viewModel.$lastError
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    self.render()
                }
                .store(in: &cancellables)

            if let sessionStore = agentCoordinator?.sessionStore {
                sessionStore.$workingSessions
                    .combineLatest(sessionStore.$attentionSessions)
                    .receive(on: RunLoop.main)
                    .sink { [weak self] working, attention in
                        guard let self else { return }
                        self.workingSessions = working
                        self.attentionSessions = attention
                        self.render()
                    }
                    .store(in: &cancellables)
            }

            if let permissionStore = agentCoordinator?.permissionStore {
                permissionStore.$pending
                    .receive(on: RunLoop.main)
                    .sink { [weak self] requests in
                        self?.pendingRequestCount = requests.count
                        self?.render()
                    }
                    .store(in: &cancellables)
            }
        }

        // Click action — toggle popover
        button.target = self
        button.action = #selector(statusItemClicked)

        // Collapse the item back to the width the current state actually needs.
        render()
    }

    private func makeBarView() -> StackedBarView {
        StackedBarView(
            presentation: StatusBarDisplayPlanner.agentPresentation(
                workingSessions: workingSessions,
                attentionSessions: attentionSessions,
                pendingRequestCount: pendingRequestCount
            ),
            hasError: viewModel.lastError != nil
        )
    }

    private func render() {
        let presentation = StatusBarDisplayPlanner.agentPresentation(
            workingSessions: workingSessions,
            attentionSessions: attentionSessions,
            pendingRequestCount: pendingRequestCount
        )
        statusItem?.length = presentation.statusItemLength
        guard let button = statusItem?.button else { return }
        hostingView?.frame = button.bounds
        hostingView?.rootView = StackedBarView(
            presentation: presentation,
            hasError: viewModel.lastError != nil
        )
    }

    private func retrySetup() {
        guard setupRetryCount < maxSetupRetries else { return }
        setupRetryCount += 1

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.setup()
        }
    }

    @objc private func statusItemClicked() {
        guard let button = statusItem?.button else { return }
        PopoverController.shared.toggle(
            relativeTo: button,
            viewModel: viewModel,
            agentCoordinator: agentCoordinator,
            refreshCoordinator: refreshCoordinator,
            approvalCoordinator: approvalCoordinator
        )
    }
}
