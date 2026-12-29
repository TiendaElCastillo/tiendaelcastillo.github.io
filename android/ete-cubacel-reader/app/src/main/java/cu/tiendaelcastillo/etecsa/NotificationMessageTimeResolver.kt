package cu.tiendaelcastillo.etecsa

data class NotificationMessageTime(
    val timestampMillis: Long,
    val source: String
)

/**
 * Separates the time the SMS arrived at the messaging app from Android's
 * notification display/post time. MessagingStyle is NOT the SMSC sent time.
 * It is only an arrival-time hint for matching against a nearby order.
 */
object NotificationMessageTimeResolver {
    const val SOURCE_MESSAGING_STYLE_ARRIVAL = "messaging_style_arrival"
    const val SOURCE_NOTIFICATION_WHEN = "notification_when"
    const val SOURCE_NOTIFICATION_POSTED = "notification_posted"

    fun resolve(
        messageTimestamps: List<Long>,
        notificationWhen: Long,
        notificationPostedAt: Long
    ): NotificationMessageTime {
        val messageTime = messageTimestamps.filter { it > 0L }.maxOrNull()
        if (messageTime != null) {
            return NotificationMessageTime(messageTime, SOURCE_MESSAGING_STYLE_ARRIVAL)
        }
        if (notificationWhen > 0L) {
            return NotificationMessageTime(notificationWhen, SOURCE_NOTIFICATION_WHEN)
        }
        require(notificationPostedAt > 0L) { "No se encontró una marca temporal válida para el aviso." }
        return NotificationMessageTime(notificationPostedAt, SOURCE_NOTIFICATION_POSTED)
    }
}
