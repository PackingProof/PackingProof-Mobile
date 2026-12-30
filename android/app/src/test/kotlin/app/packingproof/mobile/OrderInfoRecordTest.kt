package app.packingproof.mobile

import org.junit.Assert.assertFalse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OrderInfoRecordTest {
    @Test
    fun sameOrderKeepsPreviouslyConfirmedRefundWhenIncomingPayloadIsIncomplete() {
        val previous = record(orderId = "ORDER-1", isPrintedRefund = true, refundStatus = "SUCCESS")
        val merged = record(orderId = "ORDER-1").mergePreservingConfirmedRefund(previous)

        assertTrue(merged.hasRefund)
        assertTrue(merged.isPrintedRefund)
    }

    @Test
    fun reusedTrackingNumberUsesNewOrderRefundState() {
        val previous = record(orderId = "ORDER-OLD", isPrintedRefund = true, refundStatus = "SUCCESS")
        val merged = record(orderId = "ORDER-NEW").mergePreservingConfirmedRefund(previous)

        assertFalse(merged.hasRefund)
        assertFalse(merged.isPrintedRefund)
    }

    @Test
    fun duplicateTrackingNumbersKeepFirstLatestOrder() {
        val latest = record(orderId = "ORDER-NEW")
        val older = record(orderId = "ORDER-OLD", isPrintedRefund = true)

        val result = OrderInfoRecord.latestByTrackingNumber(listOf(latest, older))

        assertEquals(1, result.size)
        assertEquals("ORDER-NEW", result.single().orderId)
        assertFalse(result.single().isPrintedRefund)
    }

    @Test
    fun partialNoteUpdateKeepsConfirmedRefundDetails() {
        val previous = record("A", isPrintedRefund = true, refundStatus = "SUCCESS")
            .copy(refundProductInfo = "ITEM")
        val updated = record("A").copy(buyerMessage = "updated")
            .mergePreservingConfirmedRefund(previous)
        assertTrue(updated.hasRefund && updated.isPrintedRefund)
        assertEquals("SUCCESS", updated.refundStatus)
        assertEquals("ITEM", updated.refundProductInfo)
        assertEquals("updated", updated.buyerMessage)
    }

    @Test
    fun batchKeepsLatestRealOrderAndSeparateTestMessages() {
        val batch = listOf(
            record("TEST").copy(isTest = true),
            record("NEW"),
            record("OLD", isPrintedRefund = true),
            record("EMPTY").copy(trackingNumber = " "),
        )
        val stored = OrderInfoRecord.latestByTrackingNumber(batch.filterNot { it.isTest })
        assertEquals(listOf("NEW"), stored.map { it.orderId })
        assertFalse(stored.single().hasRefund)
        assertEquals(listOf("TEST"), batch.filter { it.isTest }.map { it.orderId })
    }

    private fun record(
        orderId: String,
        isPrintedRefund: Boolean = false,
        refundStatus: String = "",
    ) = OrderInfoRecord(
        trackingNumber = "TRACK-1",
        orderId = orderId,
        buyerMessage = "",
        sellerMemo = "",
        productInfo = "",
        hasRefund = isPrintedRefund,
        isPrintedRefund = isPrintedRefund,
        refundStatus = refundStatus,
        refundProductInfo = "",
        pushTimeMillis = 1L,
    )
}
