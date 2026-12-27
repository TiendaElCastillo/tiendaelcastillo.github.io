package cu.tiendaelcastillo.etecsa

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HttpRetryPolicyTest {
    @Test
    fun retriesTransientClientResponses() {
        listOf(408, 425, 429).forEach { status ->
            assertTrue("HTTP $status must be retried", HttpRetryPolicy.shouldRetry(status))
        }
    }

    @Test
    fun retriesServerErrors() {
        listOf(500, 502, 503, 504, 599).forEach { status ->
            assertTrue("HTTP $status must be retried", HttpRetryPolicy.shouldRetry(status))
        }
    }

    @Test
    fun doesNotRetryPermanentClientErrors() {
        listOf(400, 401, 403, 404, 409, 410, 422).forEach { status ->
            assertFalse("HTTP $status must be rejected or reviewed, not retried forever", HttpRetryPolicy.shouldRetry(status))
        }
    }

    @Test
    fun doesNotClassifySuccessfulResponsesAsRetries() {
        listOf(200, 201, 202, 204).forEach { status ->
            assertFalse("HTTP $status is not a retryable failure", HttpRetryPolicy.shouldRetry(status))
        }
    }
}
