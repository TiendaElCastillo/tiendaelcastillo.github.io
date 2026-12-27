package cu.tiendaelcastillo.etecsa

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

/**
 * Periodic safety net. It only wakes the unique one-time queue; it never
 * processes payment events itself, avoiding concurrent readers of the same batch.
 */
class CubacelSyncTriggerWorker(
    appContext: Context,
    params: WorkerParameters
) : Worker(appContext, params) {
    override fun doWork(): Result {
        CubacelSyncScheduler.enqueue(applicationContext)
        return Result.success()
    }
}
