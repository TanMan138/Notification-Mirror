package com.tanmay.notificationmirror.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class SetupStatusCheckTest {

    @Test
    fun `accepts a fully configured project`() {
        val status = SetupStatus(inPublication = true, replicaIdentityFull = true, replyColumns = true)

        assertEquals(ConnectionCheck.Ok, setupCheck(status))
    }

    @Test
    fun `reports an outdated schema when only the reply columns are missing`() {
        val status = SetupStatus(inPublication = true, replicaIdentityFull = true, replyColumns = false)

        assertEquals(ConnectionCheck.SetupOutdated, setupCheck(status))
    }

    @Test
    fun `prefers the realtime failure when both are wrong`() {
        val status = SetupStatus(inPublication = false, replicaIdentityFull = true, replyColumns = false)

        assertEquals(ConnectionCheck.RealtimeNotReady, setupCheck(status))
    }

    @Test
    fun `treats a missing status row as a setup that predates the function`() {
        assertEquals(ConnectionCheck.RealtimeNotReady, setupCheck(null))
    }

    @Test
    fun `reports an outdated schema when only the muted apps table is missing`() {
        val status = SetupStatus(inPublication = true, replicaIdentityFull = true, replyColumns = true)

        assertEquals(ConnectionCheck.SetupOutdated, setupCheck(status, mutedAppsPresent = false))
    }

    @Test
    fun `prefers the realtime failure over a missing muted apps table`() {
        val status = SetupStatus(inPublication = true, replicaIdentityFull = false, replyColumns = true)

        assertEquals(ConnectionCheck.RealtimeNotReady, setupCheck(status, mutedAppsPresent = false))
    }

    @Test
    fun `a clean muted apps probe means the table is present`() {
        assertTrue(mutedAppsPresent(null))
    }

    @Test
    fun `a missing table failure means muted apps is absent`() {
        val e = Exception("Could not find the table 'public.muted_apps' in the schema cache")

        assertFalse(mutedAppsPresent(e))
    }

    @Test
    fun `a network failure does not count as a missing muted apps table`() {
        assertTrue(mutedAppsPresent(IOException("socket closed")))
    }
}
