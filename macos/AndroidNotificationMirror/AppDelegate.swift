import AppKit
import OSLog

private let log = Logger(subsystem: "com.tanman138.AndroidNotificationMirror", category: "AppDelegate")
private let mutingRetryInterval: Duration = .seconds(60)

// AppKit delivers these callbacks on the main thread, and the stores it owns are
// main-actor isolated. Stating it keeps older toolchains from inferring otherwise.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private let configStore = ConfigStore()
    private var repository: NotificationRepository?
    private var presenter: NotificationPresenter?
    private var pipeline: Task<Void, Never>?

    /// Lets the setup window read and write the same store.
    var sharedConfigStore: ConfigStore { configStore }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let presenter = NotificationPresenter { [weak self] rowID, key in
            Task { await self?.repository?.markDismissed(rowID: rowID, notificationKey: key) }
        } onReplyRequested: { [weak self] rowID, key, text in
            Task {
                await self?.repository?.sendReply(rowID: rowID, notificationKey: key, text: text)
            }
        } onMuteRequested: { appName in
            Task { await MenuBarViewModel.shared.setAppMirrored(appName, false) }
        }
        self.presenter = presenter
        MenuBarViewModel.shared.onWriteFailed = { [weak presenter] apps, mirrored in
            Task { await presenter?.presentMuteFailure(apps: apps, mirrored: mirrored) }
        }
        SetupWindowController.shared.configStore = configStore

        Task {
            await presenter.requestAuthorization()
            for await config in configStore.configChanges() {
                await restart(with: config, presenter: presenter)
            }
        }
    }

    /// Cancelling the previous pipeline terminates its AsyncStreams, which
    /// releases the old realtime channel before the new client subscribes.
    private func restart(with config: SupabaseConfig?, presenter: NotificationPresenter) async {
        pipeline?.cancel()
        pipeline = nil
        repository = nil

        await MainActor.run { MenuBarViewModel.shared.isConfigured = config != nil }
        MenuBarViewModel.shared.attachMuting(store: nil, projectURL: nil)

        guard let config, let client = SupabaseProvider.makeClient(config) else {
            log.error("Supabase is not configured. Open Set Up… from the menu bar.")
            await MainActor.run { MenuBarViewModel.shared.realtimeConnectionStatus = .disconnected }
            return
        }

        let repository = NotificationRepository(client: client)
        self.repository = repository
        MenuBarViewModel.shared.attachMuting(store: repository, projectURL: config.url)

        pipeline = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.consumeEvents(from: repository, into: presenter) }
                group.addTask { await self.syncMutes(with: repository) }
                group.addTask {
                    for await status in repository.socketStatus() {
                        await MainActor.run {
                            MenuBarViewModel.shared.realtimeConnectionStatus =
                                status == .connected ? .connected : .disconnected
                        }
                    }
                }
            }
        }
    }

    /// Fetches until the server set is known, then follows it. The realtime
    /// channel is joined only after a successful fetch, so a project without the
    /// table never tries to stream it.
    private func syncMutes(with repository: NotificationRepository) async {
        let viewModel = MenuBarViewModel.shared
        while !Task.isCancelled, await viewModel.refreshMutes() != .available {
            try? await Task.sleep(for: mutingRetryInterval)
        }
        guard !Task.isCancelled else { return }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                // A stream that ends means the join failed or the channel
                // dropped; join again after a pause.
                while !Task.isCancelled {
                    for await _ in repository.mutedAppChanges() {
                        await viewModel.refreshMutes()
                    }
                    try? await Task.sleep(for: mutingRetryInterval)
                }
            }
            group.addTask {
                // Changes made while the socket was down are never replayed.
                var wasConnected = true
                for await status in repository.socketStatus() {
                    if status == .connected, !wasConnected {
                        await viewModel.refreshMutes()
                    }
                    wasConnected = status == .connected
                }
            }
        }
    }

    private func consumeEvents(
        from repository: NotificationRepository,
        into presenter: NotificationPresenter
    ) async {
        for await event in repository.mirrorEvents() {
            switch event {
            case .incoming(let notification):
                let shouldShow = await MainActor.run {
                    MenuBarViewModel.shared.shouldShowNotification(
                        forApp: notification.appName,
                        appIconBase64: notification.base64Icon
                    )
                }
                if shouldShow {
                    await presenter.present(notification)
                }
            case .replyResult(let result):
                // A delivered reply needs no announcement; a lost one does.
                if !result.delivered {
                    await presenter.presentReplyFailure(result)
                }
            }
        }
    }
}
