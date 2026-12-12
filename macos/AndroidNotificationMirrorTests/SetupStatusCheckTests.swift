import Foundation
import Testing
@testable import AndroidNotificationMirror

@Suite struct SetupStatusCheckTests {

    @Test func acceptsAFullyConfiguredProject() {
        let status = SetupStatus(inPublication: true, replicaIdentityFull: true, replyColumns: true)

        #expect(NotificationRepository.setupCheck(status, mutedAppsTable: true) == .ok)
    }

    @Test func reportsAnOutdatedSchemaWhenOnlyReplyColumnsAreMissing() {
        let status = SetupStatus(inPublication: true, replicaIdentityFull: true, replyColumns: false)

        #expect(NotificationRepository.setupCheck(status, mutedAppsTable: true) == .setupOutdated)
    }

    @Test func prefersTheRealtimeFailureWhenBothAreWrong() {
        let status = SetupStatus(inPublication: false, replicaIdentityFull: true, replyColumns: false)

        #expect(NotificationRepository.setupCheck(status, mutedAppsTable: true) == .realtimeNotReady)
    }

    @Test func treatsAMissingStatusRowAsAnOlderSetup() {
        #expect(NotificationRepository.setupCheck(nil, mutedAppsTable: true) == .realtimeNotReady)
    }

    @Test func reportsAnOutdatedSchemaWhenOnlyTheMutedAppsTableIsMissing() {
        let status = SetupStatus(inPublication: true, replicaIdentityFull: true, replyColumns: true)

        #expect(NotificationRepository.setupCheck(status, mutedAppsTable: false) == .setupOutdated)
    }

    @Test func prefersTheRealtimeFailureOverAMissingMutedAppsTable() {
        let status = SetupStatus(inPublication: true, replicaIdentityFull: false, replyColumns: true)

        #expect(NotificationRepository.setupCheck(status, mutedAppsTable: false) == .realtimeNotReady)
    }

    @Test func outdatedSetupCopyDoesNotBlameReplies() {
        #expect(!ConnectionCheck.setupOutdated.userMessage.contains("replies"))
    }

    @Test func decodesAStatusRowMissingTheReplyColumnsField() throws {
        let json = Data(#"{"in_publication": true, "replica_identity_full": true}"#.utf8)

        let status = try JSONDecoder().decode(SetupStatus.self, from: json)

        #expect(status.replyColumns == false)
    }
}
