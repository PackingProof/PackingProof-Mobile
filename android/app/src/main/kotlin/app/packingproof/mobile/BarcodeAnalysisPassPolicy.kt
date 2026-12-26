package app.packingproof.mobile

/** 空比例使用原始相机帧，其余为短边对应比例的中心正方形。 */
internal data class BarcodeAnalysisPass(val label: String, val cropScale: Double?)

internal object BarcodeAnalysisPassPolicy {
    private val ultraWide = BarcodeAnalysisPass("crop70", 0.7)
    private val standard = BarcodeAnalysisPass("crop100", 1.0)
    val full = BarcodeAnalysisPass("full", null)

    // 必须与 Dart scan_guide_geometry.dart 的识别框同步。
    fun centerForLens(zoomRatio: Double) = if (zoomRatio < 1.0) ultraWide else standard

    /**
     * 识别间隔：默认 [standardMs]；发现候选码后进入提速窗口用 [boostMs]。
     * 与镜头无关，超广角、主摄、长焦共用同一套变速策略。
     */
    fun analysisIntervalMs(
        boosted: Boolean,
        standardMs: Long,
        boostMs: Long,
    ): Long = if (boosted) boostMs else standardMs
}

/**
 * 只在连续两次中心未读到面单后补扫，空场景每三次才重试。
 * 兜底命中后紧接着补一次供双帧确认，持续停留的同一码不会一直双扫。
 */
internal class BarcodeFallbackGate {
    private var remaining = 2
    private var previousHit = false

    fun afterCenter(hit: Boolean, failed: Boolean, pairing: Boolean): Boolean {
        if (failed || hit || pairing) {
            remaining = 2
            previousHit = false
            return failed
        }
        return --remaining <= 0
    }

    fun afterFull(hit: Boolean) {
        remaining = if (hit && !previousHit) 1 else 3
        previousHit = hit
    }
}

/** ML Kit 返回旋转后的坐标。只接纳中心落在识别框内切圆内的码，允许两端跨框。 */
internal class BarcodeFallbackRegion(width: Int, height: Int, rotation: Int, scale: Double) {
    private val rotated = rotation % 180 != 0
    private val cx = (if (rotated) height else width) / 2.0
    private val cy = (if (rotated) width else height) / 2.0
    private val side = minOf(width, height) * scale

    fun distance(x: Double, y: Double): Double? =
        (kotlin.math.hypot(x - cx, y - cy) / side).takeIf { it < 0.5 }

    // 两个不同单号与准星近乎等距时宁可等下一帧，也不按面积或返回顺序猜。
    fun <T> nearest(items: List<T>, value: (T) -> String?, distance: (T) -> Double?): T? {
        val ranked = items.mapNotNull { item ->
            if (value(item).isNullOrBlank()) null else distance(item)?.let { item to it }
        }.sortedBy { it.second }
        val first = ranked.firstOrNull() ?: return null
        val next = ranked.firstOrNull { value(it.first) != value(first.first) }
        return if (next != null && next.second - first.second < 0.1) null else first.first
    }
}

/** 与 Dart BarcodeCandidatePolicy.workScanFormats 保持一致。 */
internal object BarcodeAnalysisFormatPolicy {
    private val preferredFormats = setOf("code128", "code39", "code93", "codabar")

    fun isPreferredFormat(formatName: String?): Boolean =
        formatName != null && formatName in preferredFormats
}
