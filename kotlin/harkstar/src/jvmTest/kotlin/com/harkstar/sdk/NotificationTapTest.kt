package com.harkstar.sdk

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class NotificationTapTest {
    @Test
    fun `a tap is recognised, with Firebase's own extras left out of the data`() {
        val extras = mapOf(
            "google.message_id" to "0:17%m1",
            "google.sent_time" to "1700000000000",
            "gcm.n.analytics_data" to "x",
            "from" to "123456",
            "collapse_key" to "com.example",
            "campaign_id" to "cmp_1",
            "deeplink" to "app://sale?campaign_id=cmp_1",
        )

        val (data, messageId) = NotificationTap.parse(extras)!!

        assertEquals("0:17%m1", messageId)
        assertEquals(mapOf("campaign_id" to "cmp_1", "deeplink" to "app://sale?campaign_id=cmp_1"), data)
    }

    @Test
    fun `an ordinary launch is not a tap`() {
        assertNull(NotificationTap.parse(mapOf("campaign_id" to "cmp_1")))
    }

    @Test
    fun `the library's own notifications parse the same way`() {
        val data = mapOf("campaign_id" to "cmp_1")
        assertEquals(data to "m1", NotificationTap.parse(NotificationTap.extras(data, "m1")))
    }
}
