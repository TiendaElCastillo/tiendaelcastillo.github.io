package cu.tiendaelcastillo.etecsa

import org.junit.Assert.assertEquals
import org.junit.Test

class NotificationMessageTimeResolverTest {
    @Test
    fun preservesMessagingStyleArrivalTimeWhenSyncOccursFiveHoursLater() {
        val arrivalTime = 1_798_467_000_000L
        val notificationPostedAt = arrivalTime + 5 * 60 * 60 * 1000L

        val resolved = NotificationMessageTimeResolver.resolve(
            messageTimestamps = listOf(arrivalTime),
            notificationWhen = notificationPostedAt,
            notificationPostedAt = notificationPostedAt
        )

        assertEquals(arrivalTime, resolved.timestampMillis)
        assertEquals(NotificationMessageTimeResolver.SOURCE_MESSAGING_STYLE_ARRIVAL, resolved.source)
    }

    @Test
    fun preservesMessagingStyleArrivalTimeWhenSyncOccursTwelveHoursLater() {
        val arrivalTime = 1_798_467_000_000L
        val notificationPostedAt = arrivalTime + 12 * 60 * 60 * 1000L

        val resolved = NotificationMessageTimeResolver.resolve(
            messageTimestamps = listOf(arrivalTime),
            notificationWhen = notificationPostedAt,
            notificationPostedAt = notificationPostedAt
        )

        assertEquals(arrivalTime, resolved.timestampMillis)
        assertEquals(NotificationMessageTimeResolver.SOURCE_MESSAGING_STYLE_ARRIVAL, resolved.source)
    }

    @Test
    fun notificationWhenFallbackIsMarkedAsUntrustedForAutomaticEtecsaMatch() {
        val notificationWhen = 1_798_467_000_000L
        val resolved = NotificationMessageTimeResolver.resolve(
            messageTimestamps = emptyList(),
            notificationWhen = notificationWhen,
            notificationPostedAt = notificationWhen + 5 * 60 * 60 * 1000L
        )

        assertEquals(notificationWhen, resolved.timestampMillis)
        assertEquals(NotificationMessageTimeResolver.SOURCE_NOTIFICATION_WHEN, resolved.source)
    }

    @Test
    fun postTimeFallbackIsMarkedAsUntrustedForAutomaticEtecsaMatch() {
        val postTime = 1_798_467_000_000L
        val resolved = NotificationMessageTimeResolver.resolve(
            messageTimestamps = emptyList(),
            notificationWhen = 0L,
            notificationPostedAt = postTime
        )

        assertEquals(postTime, resolved.timestampMillis)
        assertEquals(NotificationMessageTimeResolver.SOURCE_NOTIFICATION_POSTED, resolved.source)
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsMissingAllTimestampSources() {
        NotificationMessageTimeResolver.resolve(
            messageTimestamps = emptyList(),
            notificationWhen = 0L,
            notificationPostedAt = 0L
        )
    }
}
