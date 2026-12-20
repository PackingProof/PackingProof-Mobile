package app.packingproof.mobile

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LanBackupWorkerOffsetTest {
    @Test
    fun lockingScreenSkipsServicePromotionButAllowsNextUpload() = runBlocking {
        var notifications = 0
        try {
            LanBackupDispatcher.hostForeground = true
            LanBackupDispatcher.updateNotificationIfForeground { notifications++ }
            LanBackupDispatcher.hostForeground = false
            LanBackupDispatcher.updateNotificationIfForeground { notifications++ }
            assertEquals(1, notifications)
            assertTrue(shouldRunBackupWork(autoEnabled = true, explicitJobId = null))
            assertFalse(shouldRunBackupWork(autoEnabled = false, explicitJobId = null))
        } finally {
            LanBackupDispatcher.hostForeground = false
        }
    }

    @Test
    fun onlyCompletedForegroundWorkContinuesInSameBatch() {
        assertTrue(canContinueBackupBatch(promoted = true, jobState = "completed"))
        assertFalse(canContinueBackupBatch(promoted = false, jobState = "completed"))
        for (state in listOf("paused", "uploading", "failed", null)) {
            assertFalse(canContinueBackupBatch(promoted = true, jobState = state))
        }
    }

    @Test
    fun manualUploadRunsWhileAutoBackupPaused() {
        assertTrue(shouldRunBackupWork(autoEnabled = false, explicitJobId = "job-manual"))
        assertTrue(shouldRunBackupWork(autoEnabled = true, explicitJobId = null))
        assertFalse(shouldRunBackupWork(autoEnabled = false, explicitJobId = null))
    }

    @Test
    fun hostOffsetIsAuthoritativeForInitialUploadOffset() {
        assertEquals(0L, resolveInitialUploadOffset(0L, 100L))
        assertEquals(37L, resolveInitialUploadOffset(37L, 100L))
    }

    @Test
    fun hostOffsetIsClampedToFileRange() {
        assertEquals(0L, resolveInitialUploadOffset(-1L, 100L))
        assertEquals(100L, resolveInitialUploadOffset(500L, 100L))
        assertEquals(0L, resolveInitialUploadOffset(0L, 0L))
    }

    @Test
    fun hostChunkSizeCannotCreateUnboundedWorkerBuffer() {
        assertEquals(256 * 1024, boundedUploadChunkSize(1))
        assertEquals(4 * 1024 * 1024, boundedUploadChunkSize(4 * 1024 * 1024))
        assertEquals(8 * 1024 * 1024, boundedUploadChunkSize(Int.MAX_VALUE))
    }
}
