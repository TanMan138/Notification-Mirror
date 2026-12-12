import Foundation

/// The muted_apps table, seen from the view model. A row means muted. Keys are
/// always `MenuBarViewModel.appKey` values, never raw app names.
///
/// `NotificationRepository` is the only real implementation; the protocol exists
/// so the sync logic can be tested without a network.
protocol MutedAppsStore: AnyObject {
    func fetchMutedApps() async throws -> Set<String>
    /// Succeeds when the app is already muted.
    func muteApp(_ appName: String) async throws
    /// Succeeds when the app is not muted.
    func unmuteApp(_ appName: String) async throws
}

enum MutedAppsError: Error {
    /// The project was set up before muting existed.
    case tableMissing
}

enum MutingState: Equatable {
    /// Nothing fetched yet for this project, or the last attempt failed for a
    /// reason other than a missing table.
    case unknown
    /// The server set has been fetched; toggles write through.
    case available
    /// Old project: muting only hides banners on this Mac.
    case tableMissing
}
