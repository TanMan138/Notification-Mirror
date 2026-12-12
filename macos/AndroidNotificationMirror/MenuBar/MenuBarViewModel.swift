import Foundation
import ServiceManagement

private let appFilterKey = "com.androidnotificationmirror.appFilter"
private let appIconsKey = "com.androidnotificationmirror.appIcons"
private let mutesSyncedProjectsKey = "com.androidnotificationmirror.mutesSyncedProjects"

@Observable
final class MenuBarViewModel {
    static let shared = MenuBarViewModel()

    var isConfigured: Bool = false
    var realtimeConnectionStatus: RealtimeConnectionStatus = .disconnected
    /// Every app seen on this Mac or muted on the server, keyed by `appKey`.
    /// True means mirrored. Once muting is available this mirrors the server set,
    /// so it is also what gets uploaded when the Mac moves to a new project.
    var appFilter: [String: Bool] = [:]
    var appIcons: [String: String] = [:]
    var launchAtLogin: Bool = false
    private(set) var mutingState: MutingState = .unknown

    var mutingAvailable: Bool { mutingState == .available }

    enum RealtimeConnectionStatus: String {
        case connected = "Connected"
        case disconnected = "Disconnected"
    }

    private enum WriteResult {
        case applied
        case failed
        /// The project changed meanwhile; nothing to apply or report.
        case superseded
    }

    /// One configured project. Compared by identity so a result that arrives
    /// after a project switch is dropped rather than applied to the new one.
    private final class MutingSession {
        let store: MutedAppsStore
        let projectURL: String

        init(store: MutedAppsStore, projectURL: String) {
            self.store = store
            self.projectURL = projectURL
        }
    }

    private let defaults: UserDefaults
    private var mutingSession: MutingSession?
    /// The last queued muting operation; see `queued`.
    private var lastMutingTask: Task<Void, Never>?
    /// Choices made before a project was attached: tapping a banner action can
    /// launch the app. Replayed once it is, so the first fetch cannot undo them.
    private var choicesBeforeAttach: [String: Bool] = [:]
    /// Reports writes the server refused or never received. The menu and the
    /// banner have both closed by then, so nothing else would say so.
    var onWriteFailed: ((_ apps: [String], _ mirrored: Bool) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadAppFilter()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// The key both apps and the database compare on. Must match the SQL
    /// `mirror_app_key`: non-breaking space to space, trim spaces, empty becomes
    /// "Unknown".
    static func appKey(_ raw: String?) -> String {
        let trimmed = (raw ?? "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " "))
        return trimmed.isEmpty ? "Unknown" : trimmed
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func loadAppFilter() {
        if let data = defaults.data(forKey: appFilterKey),
           let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) {
            // Older builds keyed on a whitespace-trimmed name, which kept
            // non-breaking spaces. A mute under any spelling wins.
            for (name, enabled) in decoded {
                let key = Self.appKey(name)
                appFilter[key] = (appFilter[key] ?? true) && enabled
            }
        }
        if let data = defaults.data(forKey: appIconsKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            for (name, icon) in decoded.sorted(by: { $0.key < $1.key }) {
                let key = Self.appKey(name)
                if appIcons[key] == nil { appIcons[key] = icon }
            }
        }
    }

    private func saveAppFilter() {
        if let data = try? JSONEncoder().encode(appFilter) {
            defaults.set(data, forKey: appFilterKey)
        }
        if let data = try? JSONEncoder().encode(appIcons) {
            defaults.set(data, forKey: appIconsKey)
        }
    }

    /// Registers an app if new (default enabled), returns whether to show the notification.
    /// The database already drops muted rows when muting is available; this also
    /// covers old projects and banners that were in flight when the mute landed.
    @MainActor
    func shouldShowNotification(forApp appName: String?, appIconBase64: String? = nil) -> Bool {
        let name = Self.appKey(appName)
        if appFilter[name] == nil {
            appFilter[name] = true
            if let icon = appIconBase64 {
                appIcons[name] = icon
            }
            saveAppFilter()
        } else if let icon = appIconBase64, appIcons[name] == nil {
            appIcons[name] = icon
            saveAppFilter()
        }
        return appFilter[name] ?? true
    }

    /// Local only. Use `setAppMirrored` from the UI.
    func setAppEnabled(_ name: String, _ enabled: Bool) {
        appFilter[Self.appKey(name)] = enabled
        saveAppFilter()
    }

    // MARK: - Muting

    /// Points muting at a project, or at nothing when unconfigured. Resets the
    /// state until the first fetch for that project answers.
    func attachMuting(store: MutedAppsStore?, projectURL: String?) {
        if let store, let projectURL {
            mutingSession = MutingSession(store: store, projectURL: projectURL)
        } else {
            mutingSession = nil
        }
        mutingState = .unknown
        lastMutingTask = nil

        guard let session = mutingSession else { return }
        // Queued here, synchronously, so they land before the first fetch.
        for (key, mirrored) in choicesBeforeAttach {
            let replay = enqueue { await self.write(key, mirrored, session) }
            Task { if await replay.value == .failed { self.onWriteFailed?([key], mirrored) } }
        }
        choicesBeforeAttach = [:]
    }

    /// Fetches the server set and applies it. The first success for a project
    /// uploads this Mac's mutes before adopting the server set, so moving to a
    /// new project carries them over instead of wiping them.
    @MainActor
    @discardableResult
    func refreshMutes() async -> MutingState {
        guard let session = mutingSession else { return mutingState }
        return await queued { await self.fetchAndApply(session) }
    }

    @MainActor
    private func fetchAndApply(_ session: MutingSession) async -> MutingState {
        guard session === mutingSession else { return mutingState }
        do {
            var server = Set(try await session.store.fetchMutedApps().map(Self.appKey))
            guard session === mutingSession else { return mutingState }

            if !syncedProjects.contains(session.projectURL) {
                let local = Set(appFilter.filter { !$0.value }.keys)
                for name in local.subtracting(server).sorted() {
                    try await session.store.muteApp(name)
                }
                guard session === mutingSession else { return mutingState }
                server.formUnion(local)
                markSynced(session.projectURL)
            }

            apply(server)
            mutingState = .available
        } catch MutedAppsError.tableMissing {
            if session === mutingSession { mutingState = .tableMissing }
        } catch {
            // Offline or similar: keep whatever is known. An available state
            // stays available with the last fetched set.
        }
        return mutingState
    }

    /// Changes one app's checkmark. Writes through to the server when the
    /// server is the truth; a failed write changes nothing.
    @MainActor
    @discardableResult
    func setAppMirrored(_ name: String, _ mirrored: Bool) async -> Bool {
        let key = Self.appKey(name)
        guard let session = mutingSession else {
            // Recorded before any suspension, so a project attached a moment
            // later cannot miss it.
            choicesBeforeAttach[key] = mirrored
            setAppEnabled(key, mirrored)
            return true
        }
        let result = await queued { await self.write(key, mirrored, session) }
        if result == .failed { onWriteFailed?([key], mirrored) }
        return result == .applied
    }

    @MainActor
    private func write(_ key: String, _ mirrored: Bool, _ session: MutingSession?) async -> WriteResult {
        guard session === mutingSession else { return .superseded }
        if let session, writesThrough(session) {
            do {
                if mirrored {
                    try await session.store.unmuteApp(key)
                } else {
                    try await session.store.muteApp(key)
                }
            } catch {
                return .failed
            }
            guard session === mutingSession else { return .superseded }
        }
        setAppEnabled(key, mirrored)
        return .applied
    }

    func setAllAppsMirrored(_ mirrored: Bool) async {
        let session = mutingSession
        var failed: [String] = []
        for name in appFilter.keys.sorted() where appFilter[name] != mirrored {
            if await queued({ await self.write(name, mirrored, session) }) == .failed {
                failed.append(name)
            }
        }
        if !failed.isEmpty { onWriteFailed?(failed, mirrored) }
    }

    /// Runs muting reads and writes one at a time, in the order they were asked
    /// for. Overlapping them let an older answer overwrite a newer one, and let
    /// a toggle made during the first upload be undone by it.
    @MainActor
    private func queued<T: Sendable>(_ operation: @escaping @MainActor () async -> T) async -> T {
        await enqueue(operation).value
    }

    /// Takes the place in line immediately, without waiting for the result.
    private func enqueue<T: Sendable>(_ operation: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let previous = lastMutingTask
        let task = Task { @MainActor in
            await previous?.value
            return await operation()
        }
        lastMutingTask = Task { _ = await task.value }
        return task
    }

    /// Before a project's first sync, a toggle stays local and is uploaded by
    /// that sync. After it, a local-only toggle would be undone by the next
    /// fetch, so the write is attempted even while offline, and fails cleanly.
    private func writesThrough(_ session: MutingSession) -> Bool {
        switch mutingState {
        case .available: return true
        case .tableMissing: return false
        case .unknown: return syncedProjects.contains(session.projectURL)
        }
    }

    private func apply(_ muted: Set<String>) {
        for key in appFilter.keys {
            appFilter[key] = !muted.contains(key)
        }
        for key in muted where appFilter[key] == nil {
            appFilter[key] = false
        }
        saveAppFilter()
    }

    private var syncedProjects: Set<String> {
        Set(defaults.stringArray(forKey: mutesSyncedProjectsKey) ?? [])
    }

    private func markSynced(_ projectURL: String) {
        var projects = syncedProjects
        projects.insert(projectURL)
        defaults.set(projects.sorted(), forKey: mutesSyncedProjectsKey)
    }
}
