package app.packingproof.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BarcodeAnalysisPassPolicyTest {
    @Test
    fun `各镜头保持原识别框且中心命中绝不补扫`() {
        assertEquals(1.0, BarcodeAnalysisPassPolicy.centerForLens(1.0).cropScale)
        assertEquals(1.0, BarcodeAnalysisPassPolicy.centerForLens(2.0).cropScale)
        assertEquals(0.7, BarcodeAnalysisPassPolicy.centerForLens(0.5).cropScale)
        assertEquals(null, BarcodeAnalysisPassPolicy.full.cropScale)
        val gate = BarcodeFallbackGate()
        repeat(20) {
            assertFalse(gate.afterCenter(false, false, false))
            assertFalse(gate.afterCenter(true, false, false))
        }
    }

    @Test
    fun `第二次未命中补扫空场降频命中后紧接下一帧确认`() {
        val gate = BarcodeFallbackGate()
        fun miss() = gate.afterCenter(false, false, false)
        assertFalse(miss())
        assertTrue(miss())
        gate.afterFull(false)
        assertFalse(miss())
        assertFalse(miss())
        assertTrue(miss())
        gate.afterFull(true)
        assertTrue(miss())
        gate.afterFull(true)
        repeat(3) {
            assertFalse(miss())
            assertFalse(miss())
            assertTrue(miss())
            gate.afterFull(true)
        }
    }

    @Test
    fun `配对不扩大识别范围且输入失败立即回退`() {
        val gate = BarcodeFallbackGate()
        repeat(5) { assertFalse(gate.afterCenter(false, false, true)) }
        assertTrue(gate.afterCenter(false, true, false))
        gate.afterFull(false)
        assertTrue(gate.afterCenter(false, true, false))
    }

    @Test
    fun `不同方向下可读跨框条码但排除旁边和角落的条码`() {
        for (rotation in listOf(0, 90, 180, 270)) {
            val region = BarcodeFallbackRegion(1280, 720, rotation, 0.7)
            fun distance(x: Double, y: Double) =
                if (rotation % 180 == 0) region.distance(x, y) else region.distance(y, x)
            assertEquals(0.0, distance(640.0, 360.0))
            assertTrue(distance(880.0, 360.0) != null)
            assertEquals(null, distance(940.0, 360.0))
            assertEquals(null, distance(870.0, 590.0))
        }
    }

    @Test
    fun `按距离选码排除无坐标和等距歧义`() {
        val region = BarcodeFallbackRegion(1280, 720, 0, 1.0)
        fun pick(vararg codes: Pair<String, Double?>) =
            region.nearest(codes.toList(), { it.first }, { it.second })?.first
        assertEquals("A", pick("B" to 0.4, "A" to 0.1, "C" to null))
        assertEquals(null, pick("A" to 0.1, "B" to 0.15))
        assertEquals(null, pick("A" to null, "" to 0.0))
        assertEquals("A", pick("A" to 0.2, "A" to 0.21))
    }

    @Test
    fun `发现候选码后使用提速间隔`() {
        assertEquals(
            120L,
            BarcodeAnalysisPassPolicy.analysisIntervalMs(
                boosted = true,
                standardMs = 250L,
                boostMs = 120L,
            ),
        )
        assertEquals(
            250L,
            BarcodeAnalysisPassPolicy.analysisIntervalMs(
                boosted = false,
                standardMs = 250L,
                boostMs = 120L,
            ),
        )
    }

    @Test
    fun `面单码制与 Dart 工作识别保持一致`() {
        assertTrue(BarcodeAnalysisFormatPolicy.isPreferredFormat("code128"))
        assertTrue(BarcodeAnalysisFormatPolicy.isPreferredFormat("code39"))
        assertTrue(BarcodeAnalysisFormatPolicy.isPreferredFormat("code93"))
        assertTrue(BarcodeAnalysisFormatPolicy.isPreferredFormat("codabar"))
        assertFalse(BarcodeAnalysisFormatPolicy.isPreferredFormat("ean13"))
        assertFalse(BarcodeAnalysisFormatPolicy.isPreferredFormat("qr"))
        assertFalse(BarcodeAnalysisFormatPolicy.isPreferredFormat(null))
    }
}
