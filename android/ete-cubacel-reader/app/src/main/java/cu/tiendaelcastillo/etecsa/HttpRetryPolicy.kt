package cu.tiendaelcastillo.etecsa

/**
 * HTTP responses that should not permanently reject a locally captured payment notice.
 *
 * Timeouts, early-data retries and rate limits are transient. Treating them as a
 * permanent 4xx rejection would remove a valid event from the synchronization queue.
 */
object HttpRetryPolicy {
    fun shouldRetry(statusCode: Int): Boolean =
        statusCode == 408 ||
            statusCode == 425 ||
            statusCode == 429 ||
            statusCode in 500..599
}
