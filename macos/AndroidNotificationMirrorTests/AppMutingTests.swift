import Foundation
import Supabase
import Testing
@testable import AndroidNotificationMirror

/// Holds one store call open so a test can act while it is in flight.
@MainActor
final class Gate {
    private(set) var reached = false
    private var isOpen = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        reached = true
        if isOpen { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func open() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }

    func untilReached() async {
        while !reached { await Task.yield() }
    }
}

/// Lets already-started tasks run as far as they can.
@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// Stands in for the muted_apps table. Mirrors the server's semantics: muting
/// an already muted app and unmuting an app that is not muted both succeed.
@MainActor
final class FakeMutedAppsStore: MutedAppsStore {
    var muted: Set<String>
    var fetchError: Error?
    var writeError: Error?
    private(set) var muteCalls: [String] = []
    private(set) var unmuteCalls: [String] = []
    var beforeFetchReturns: (() -> Void)?
    /// Each is consumed by the next matching call. The fetch gate holds the
    /// answer taken before it closed, like a slow response.
    var fetchGate: Gate?
    var muteGate: Gate?

    init(muted: Set<String> = []) {
        self.muted = muted
    }

    func fetchMutedApps() async throws -> Set<String> {
        if let fetchError { throw fetchError }
        beforeFetchReturns?()
        let snapshot = muted
        if let gate = fetchGate {
            fetchGate = nil
            await gate.wait()
        }
        return snapshot
    }

    func muteApp(_ appName: String) async throws {
        muteCalls.append(appName)
        if let gate = muteGate {
            muteGate = nil
            await gate.wait()
        }
        if let writeError { throw writeError }
        muted.insert(appName)
    }

    func unmuteApp(_ appName: String) async throws {
        unmuteCalls.append(appName)
        if let writeError { throw writeError }
        muted.remove(appName)
    }
}

private let projectA = "https://aaaaaaaaaaaaaaaaaaaa.supabase.co"
private let projectB = "https://bbbbbbbbbbbbbbbbbbbb.supabase.co"
private let offline = URLError(.notConnectedToInternet)

@MainActor
@Suite struct AppMutingTests {

    private func isolatedDefaults() -> UserDefaults {
        let suiteName = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    // MARK: - Ordering

    @Test func aToggleDuringTheFirstUploadIsNotLost() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        viewModel.setAppEnabled("Slack", false)
        let store = FakeMutedAppsStore()
        let gate = Gate()
        store.muteGate = gate
        viewModel.attachMuting(store: store, projectURL: projectA)

        let sync = Task { await viewModel.refreshMutes() }
        await gate.untilReached()
        let toggle = Task { await viewModel.setAppMirrored("Slack", true) }
        await settle()
        gate.open()
        _ = await sync.value
        _ = await toggle.value

        #expect(viewModel.appFilter["Slack"] == true)
        #expect(store.muted.isEmpty)
    }

    @Test func writesReachTheServerInTapOrder() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()
        let gate = Gate()
        store.muteGate = gate

        let mute = Task { await viewModel.setAppMirrored("Slack", false) }
        await gate.untilReached()
        let unmute = Task { await viewModel.setAppMirrored("Slack", true) }
        await settle()
        gate.open()
        _ = await mute.value
        _ = await unmute.value

        #expect(viewModel.appFilter["Slack"] == true)
        #expect(store.muted.isEmpty)
    }

    @Test func anOlderFetchDoesNotOverwriteANewerOne() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()
        let gate = Gate()
        store.fetchGate = gate

        let older = Task { await viewModel.refreshMutes() }
        await gate.untilReached()
        store.muted = ["Slack"]
        let newer = Task { await viewModel.refreshMutes() }
        await settle()
        gate.open()
        _ = await older.value
        _ = await newer.value

        #expect(viewModel.appFilter["Slack"] == false)
    }

    // MARK: - Before the app is ready, and failures

    @Test func aChoiceMadeBeforeTheProjectIsAttachedReachesTheServer() async {
        let defaults = isolatedDefaults()
        let store = FakeMutedAppsStore()
        let earlier = MenuBarViewModel(defaults: defaults)
        earlier.attachMuting(store: store, projectURL: projectA)
        await earlier.refreshMutes()

        // A relaunch caused by tapping the banner action.
        let viewModel = MenuBarViewModel(defaults: defaults)
        await viewModel.setAppMirrored("Slack", false)
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        #expect(store.muted == ["Slack"])
        #expect(viewModel.appFilter["Slack"] == false)
    }

    @Test func aFailedWriteSaysWhichAppAndWhichWay() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()
        var failures: [String] = []
        viewModel.onWriteFailed = { apps, mirrored in failures.append("\(apps.joined(separator: ",")) \(mirrored)") }
        store.writeError = offline

        await viewModel.setAppMirrored("Slack", false)

        #expect(failures == ["Slack false"])
    }

    @Test func disableAllReportsItsFailuresOnce() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Mail")
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()
        var reports: [[String]] = []
        viewModel.onWriteFailed = { apps, _ in reports.append(apps) }
        store.writeError = offline

        await viewModel.setAllAppsMirrored(false)

        #expect(reports == [["Mail", "Slack"]])
    }

    @Test func attachingWhileAnEarlyChoiceIsStillQueuedDoesNotDropIt() async {
        let defaults = isolatedDefaults()
        let store = FakeMutedAppsStore()
        let earlier = MenuBarViewModel(defaults: defaults)
        earlier.attachMuting(store: store, projectURL: projectA)
        await earlier.refreshMutes()

        let viewModel = MenuBarViewModel(defaults: defaults)
        let tap = Task { await viewModel.setAppMirrored("Slack", false) }
        // Let the tap start, but not finish, before the project arrives.
        await Task.yield()
        viewModel.attachMuting(store: store, projectURL: projectA)
        _ = await tap.value
        await viewModel.refreshMutes()

        #expect(store.muted == ["Slack"])
        #expect(viewModel.appFilter["Slack"] == false)
    }

    @Test func aFailedReplayOfAnEarlyChoiceIsReported() async {
        let defaults = isolatedDefaults()
        let store = FakeMutedAppsStore()
        let earlier = MenuBarViewModel(defaults: defaults)
        earlier.attachMuting(store: store, projectURL: projectA)
        await earlier.refreshMutes()

        let viewModel = MenuBarViewModel(defaults: defaults)
        var failures: [[String]] = []
        viewModel.onWriteFailed = { apps, _ in failures.append(apps) }
        await viewModel.setAppMirrored("Slack", false)
        store.writeError = offline
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()
        await settle()

        #expect(failures == [["Slack"]])
    }

    // MARK: - App key

    @Test func appKeyTurnsANonBreakingSpaceIntoASpace() {
        #expect(MenuBarViewModel.appKey("Google\u{00A0}Maps") == "Google Maps")
    }

    @Test func appKeyTrimsSpacesAndTrailingNonBreakingSpaces() {
        #expect(MenuBarViewModel.appKey("  Slack \u{00A0}") == "Slack")
    }

    @Test func appKeyFallsBackToUnknown() {
        #expect(MenuBarViewModel.appKey(nil) == "Unknown")
        #expect(MenuBarViewModel.appKey("") == "Unknown")
        #expect(MenuBarViewModel.appKey(" \u{00A0} ") == "Unknown")
    }

    @Test func variantsOfOneNameShareOneFilterEntry() {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Google\u{00A0}Maps")
        viewModel.setAppEnabled("Google Maps", false)

        #expect(viewModel.shouldShowNotification(forApp: "Google Maps ") == false)
        #expect(viewModel.appFilter.keys.sorted() == ["Google Maps"])
    }

    @Test func normalisesKeysStoredByAnOlderBuild() throws {
        let defaults = isolatedDefaults()
        let legacy = ["Google\u{00A0}Maps": false, "Google Maps": true, "Slack": true]
        defaults.set(try JSONEncoder().encode(legacy), forKey: "com.androidnotificationmirror.appFilter")

        let viewModel = MenuBarViewModel(defaults: defaults)

        // A mute under either spelling survives the merge.
        #expect(viewModel.appFilter == ["Google Maps": false, "Slack": true])
    }

    // MARK: - First sync per project

    @Test func firstFetchUploadsLocalMutesAndAdoptsTheServerSet() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        _ = viewModel.shouldShowNotification(forApp: "Signal")
        viewModel.setAppEnabled("Slack", false)
        let store = FakeMutedAppsStore(muted: ["Telegram"])
        viewModel.attachMuting(store: store, projectURL: projectA)

        let state = await viewModel.refreshMutes()

        #expect(state == .available)
        #expect(viewModel.mutingAvailable)
        #expect(store.muteCalls == ["Slack"])
        #expect(store.muted == ["Slack", "Telegram"])
        #expect(viewModel.appFilter == ["Slack": false, "Signal": true, "Telegram": false])
    }

    @Test func laterFetchesTreatTheServerAsTheTruth() async {
        let defaults = isolatedDefaults()
        let store = FakeMutedAppsStore(muted: ["Slack"])
        let first = MenuBarViewModel(defaults: defaults)
        first.attachMuting(store: store, projectURL: projectA)
        await first.refreshMutes()

        // Unmuted elsewhere while this Mac was not running.
        store.muted = []
        let second = MenuBarViewModel(defaults: defaults)
        second.attachMuting(store: store, projectURL: projectA)
        await second.refreshMutes()

        #expect(store.muteCalls.isEmpty)
        #expect(second.appFilter["Slack"] == true)
    }

    @Test func switchingProjectUploadsLocalMutesInsteadOfWipingThem() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let storeA = FakeMutedAppsStore(muted: ["Slack"])
        viewModel.attachMuting(store: storeA, projectURL: projectA)
        await viewModel.refreshMutes()

        let storeB = FakeMutedAppsStore()
        viewModel.attachMuting(store: storeB, projectURL: projectB)
        await viewModel.refreshMutes()

        #expect(storeB.muted == ["Slack"])
        #expect(viewModel.appFilter["Slack"] == false)
    }

    @Test func aFailedUploadKeepsLocalMutesAndRetriesTheUploadNextTime() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        viewModel.setAppEnabled("Slack", false)
        let store = FakeMutedAppsStore()
        store.writeError = offline
        viewModel.attachMuting(store: store, projectURL: projectA)

        let state = await viewModel.refreshMutes()

        #expect(state == .unknown)
        #expect(viewModel.appFilter["Slack"] == false)

        store.writeError = nil
        await viewModel.refreshMutes()
        #expect(store.muted == ["Slack"])
        #expect(viewModel.mutingAvailable)
    }

    @Test func ignoresAResultForAProjectThatWasSwitchedAwayFrom() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let storeA = FakeMutedAppsStore(muted: ["Slack"])
        let storeB = FakeMutedAppsStore()
        storeA.beforeFetchReturns = { viewModel.attachMuting(store: storeB, projectURL: projectB) }
        viewModel.attachMuting(store: storeA, projectURL: projectA)

        await viewModel.refreshMutes()

        #expect(viewModel.appFilter["Slack"] == nil)
        #expect(viewModel.mutingState == .unknown)
    }

    // MARK: - Old project without the table

    @Test func aMissingTableKeepsTheLocalHideOnlyFilter() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        viewModel.setAppEnabled("Slack", false)
        let store = FakeMutedAppsStore()
        store.fetchError = MutedAppsError.tableMissing
        viewModel.attachMuting(store: store, projectURL: projectA)

        let state = await viewModel.refreshMutes()

        #expect(state == .tableMissing)
        #expect(viewModel.mutingAvailable == false)
        #expect(viewModel.shouldShowNotification(forApp: "Slack") == false)
    }

    @Test func togglesStayLocalWhileTheTableIsMissing() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        let store = FakeMutedAppsStore()
        store.fetchError = MutedAppsError.tableMissing
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        let changed = await viewModel.setAppMirrored("Slack", false)

        #expect(changed)
        #expect(store.muteCalls.isEmpty)
        #expect(viewModel.appFilter["Slack"] == false)
    }

    @Test func anOfflineFetchKeepsAKnownServerSet() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let store = FakeMutedAppsStore(muted: ["Slack"])
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        store.fetchError = offline
        let state = await viewModel.refreshMutes()

        #expect(state == .available)
        #expect(viewModel.appFilter["Slack"] == false)
    }

    // MARK: - Write-through

    @Test func togglingWritesThroughOnceAvailable() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Slack\u{00A0}")
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        await viewModel.setAppMirrored("Slack", false)
        #expect(store.muted == ["Slack"])
        #expect(viewModel.appFilter["Slack"] == false)

        await viewModel.setAppMirrored("Slack", true)
        #expect(store.muted.isEmpty)
        #expect(viewModel.appFilter["Slack"] == true)
    }

    @Test func aFailedWriteLeavesTheCheckmarkAsItWas() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()
        store.writeError = offline

        let changed = await viewModel.setAppMirrored("Slack", false)

        #expect(changed == false)
        #expect(viewModel.appFilter["Slack"] == true)
    }

    @Test func writesThroughWhileOfflineAtLaunchForASyncedProject() async {
        let defaults = isolatedDefaults()
        let store = FakeMutedAppsStore()
        let first = MenuBarViewModel(defaults: defaults)
        _ = first.shouldShowNotification(forApp: "Slack")
        first.attachMuting(store: store, projectURL: projectA)
        await first.refreshMutes()

        // Next launch, no network yet: the change must not live only locally,
        // where the next successful fetch would silently undo it.
        let second = MenuBarViewModel(defaults: defaults)
        store.fetchError = offline
        store.writeError = offline
        second.attachMuting(store: store, projectURL: projectA)
        await second.refreshMutes()

        let changed = await second.setAppMirrored("Slack", false)

        #expect(changed == false)
        #expect(store.muteCalls == ["Slack"])
        #expect(second.appFilter["Slack"] == true)
    }

    @Test func staysLocalBeforeTheFirstSyncOfAProject() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        let store = FakeMutedAppsStore()
        store.fetchError = offline
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        await viewModel.setAppMirrored("Slack", false)

        #expect(store.muteCalls.isEmpty)
        #expect(viewModel.appFilter["Slack"] == false)
    }

    @Test func mutingTwiceAndUnmutingTwiceIsHarmless() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        #expect(await viewModel.setAppMirrored("Slack", false))
        #expect(await viewModel.setAppMirrored("Slack", false))
        #expect(await viewModel.setAppMirrored("Slack", true))
        #expect(await viewModel.setAppMirrored("Slack", true))
        #expect(viewModel.appFilter["Slack"] == true)
    }

    @Test func disableAllWritesEveryAppAndKeepsOnlyTheOnesThatSucceeded() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        _ = viewModel.shouldShowNotification(forApp: "Signal")
        _ = viewModel.shouldShowNotification(forApp: "Slack")
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        await viewModel.setAllAppsMirrored(false)

        #expect(store.muted == ["Signal", "Slack"])
        #expect(viewModel.appFilter.values.allSatisfy { $0 == false })
    }

    @Test func detachingStopsWriteThrough() async {
        let viewModel = MenuBarViewModel(defaults: isolatedDefaults())
        let store = FakeMutedAppsStore()
        viewModel.attachMuting(store: store, projectURL: projectA)
        await viewModel.refreshMutes()

        viewModel.attachMuting(store: nil, projectURL: nil)
        await viewModel.setAppMirrored("Slack", false)

        #expect(store.muteCalls.isEmpty)
        #expect(viewModel.mutingState == .unknown)
    }

    // MARK: - Repository error mapping

    @Test func recognisesTheMissingTableError() {
        let error = PostgrestError(
            code: "PGRST205",
            message: "Could not find the table 'public.muted_apps' in the schema cache"
        )

        #expect(NotificationRepository.isTableMissing(error))
    }

    @Test func doesNotMistakeOtherFailuresForAMissingTable() {
        #expect(NotificationRepository.isTableMissing(offline) == false)
        #expect(NotificationRepository.isTableMissing(
            PostgrestError(code: "42501", message: "permission denied for table muted_apps")
        ) == false)
    }
}
