package app.packingproof.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraCapabilityRuntimePolicyTest {
    @Test
    fun `bright preview stays smooth until dimmed and wakes immediately`() {
        val cadence = IdlePreviewCadence()
        fun draw(frame: Int, dimmed: Boolean) =
            cadence.shouldDraw(frame * 25_000_000L, encoding = false, dimmed = dimmed)
        repeat(4800) { assertTrue(draw(it, false)) }
        assertTrue((4800..5000).any { !draw(it, true) })
        repeat(400) { assertTrue(draw(5001 + it, false)) }
    }

    @Test
    fun `idle preview reduces draws only after warmup and never throttles encoding`() {
        for (fps in listOf(15, 24, 30, 60)) {
            val cadence = IdlePreviewCadence()
            fun tick(frame: Int, encoding: Boolean = false) =
                cadence.shouldDraw(frame * 1_000_000_000L / fps, encoding, dimmed = true)
            repeat(3 * fps) { assertTrue(tick(it)) }
            val idle = (3 * fps until 5 * fps).count { tick(it) }
            assertEquals(30, idle)
            repeat(4 * fps) { assertTrue(tick(5 * fps + it, encoding = true)) }
            repeat(2 * fps) { assertTrue(tick(9 * fps + it)) }
        }
    }

    @Test
    fun `resuming preview resets idle cadence even after clock discontinuities`() {
        val cadence = IdlePreviewCadence()
        repeat(121) { cadence.shouldDraw(it * 25_000_000L, false, dimmed = true) }
        assertFalse(cadence.shouldDraw(3_025_000_000L, false, dimmed = true))
        assertTrue(cadence.shouldDraw(5_000_000_000L, false, dimmed = true))
        assertTrue(cadence.shouldDraw(5_025_000_000L, false, dimmed = true))
        assertTrue(cadence.shouldDraw(0L, false, dimmed = true))
    }

    @Test
    fun `session fallback only degrades full and unverified modes`() {
        assertEquals(
            CameraCapabilityMode.ENCODER_ANALYSIS,
            CameraCapabilityRuntimePolicy.effectiveRecordingMode(
                CameraCapabilityMode.FULL,
                sessionFallback = true,
            ),
        )
        assertEquals(
            CameraCapabilityMode.ENCODER_ANALYSIS,
            CameraCapabilityRuntimePolicy.effectiveRecordingMode(
                CameraCapabilityMode.UNVERIFIED,
                sessionFallback = true,
            ),
        )
        assertEquals(
            CameraCapabilityMode.ALTERNATING,
            CameraCapabilityRuntimePolicy.effectiveRecordingMode(
                CameraCapabilityMode.ALTERNATING,
                sessionFallback = true,
            ),
        )
        assertEquals(
            CameraCapabilityMode.FULL,
            CameraCapabilityRuntimePolicy.effectiveRecordingMode(
                CameraCapabilityMode.FULL,
                sessionFallback = false,
            ),
        )
    }

    @Test
    fun `preview pauses only while recording in encoder analysis mode`() {
        assertTrue(
            CameraPreviewOutputPolicy.pausePreview(
                recording = true,
                mode = CameraCapabilityMode.ENCODER_ANALYSIS,
            ),
        )
        assertFalse(
            CameraPreviewOutputPolicy.pausePreview(
                recording = false,
                mode = CameraCapabilityMode.ENCODER_ANALYSIS,
            ),
        )
        assertFalse(
            CameraPreviewOutputPolicy.pausePreview(
                recording = true,
                mode = CameraCapabilityMode.FULL,
            ),
        )
    }
}
