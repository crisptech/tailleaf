package io.github.crisptech.tailleaf

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper

/** Android starts this about every 15 minutes, so that notes sync while the app is closed. */
class SyncJob : JobService() {
    companion object {
        private const val ID = 1

        /** The app ends a run by itself well before. */
        private const val LONGEST = 40_000L

        fun plan(context: Context, on: Boolean) {
            val scheduler = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
            val planned = scheduler.getPendingJob(ID) != null
            // Planning it again would start the 15 minutes anew.
            if (on == planned) return
            if (!on) return scheduler.cancel(ID)
            val job = JobInfo.Builder(ID, ComponentName(context, SyncJob::class.java))
                .setPeriodic(JobInfo.getMinPeriodMillis())
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setPersisted(true)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) job.setRequiresBatteryNotLow(true)
            scheduler.schedule(job.build())
        }
    }

    private val clock = Handler(Looper.getMainLooper())
    private var running: JobParameters? = null

    override fun onStartJob(params: JobParameters): Boolean {
        running = params
        clock.postDelayed({ end(params) }, LONGEST)
        StayService.revive(this)
        App.sync(this) { end(params) }
        return true
    }

    private fun end(params: JobParameters) {
        if (running != params) return
        running = null
        clock.removeCallbacksAndMessages(null)
        jobFinished(params, false)
    }

    /** Android wants it to end, for example because the network is gone. */
    override fun onStopJob(params: JobParameters): Boolean {
        running = null
        clock.removeCallbacksAndMessages(null)
        App.stopSync()
        return false
    }
}
