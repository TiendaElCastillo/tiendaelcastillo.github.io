package cu.tiendaelcastillo.etecsa

data class NotificationMessageTime(
    val timestampMillis: Long,
    val source: String
)

/**
 * Separates the original SMS message timestamp from the time Android posted
 * the notification. Only MessagingStyle message timestamps are used for
 * automatic ETECSA reconciliation; display/post timestamps are fallbacks.
 */
object NotificationMessageTimeResolver {
    const val SOURCE_MESSAGING_STYLE = "messaging_style"
    const val SOURCE_NOTIFICATION_WHEN = "notification_when"
    const val SOURCE_NOTIFICATION_POSTED = "notification_posted"

    fun resolve(
        messageTimestamps: List<Long>,
        notificationWhen: Long,
        notificationPostedAt: Long
    ): NotificationMessageTime {
        val messageTime = messageTimestamps.filter { it > 0L }.maxOrNull()
        if (messageTime != null) {
            return NotificationMessageTime(messageTime, SOURCE_MESSAGING_STYLE)
        }
        if (notificationWhen > 0L) {
            return NotificationMessageTime(notificationWhen, SOURCE_NOTIFICATION_WHEN)
        }
        require(notificationPostedAt > 0L) { "No se encontró una marca temporal válida para el aviso." }
        return NotificationMessageTime(notificationPostedAt, SOURCE_NOTIFICATION_POSTED)
    }
}
