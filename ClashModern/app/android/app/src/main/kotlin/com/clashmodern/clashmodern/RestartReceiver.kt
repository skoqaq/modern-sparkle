package com.clashmodern.clashmodern

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper

/**
 * Restores the VPN tunnel after a reboot or an app update when it was
 * running before (ClashMeta for Android parity: shouldStartClashOnBoot).
 * The tunnel config and dashboard arguments are persisted by the service on
 * each successful start and replayed here exactly.
 */
class RestartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                if (!ClashVpnService.shouldRestoreOnBoot(context)) {
                    return
                }
                restore(context, goAsync())
            }
        }
    }

    private fun restore(context: Context, pending: PendingResult) {
        val mainHandler = Handler(Looper.getMainLooper())
        var finished = false
        lateinit var serviceConnection: ServiceConnection

        fun finish(unbind: Boolean, conn: ServiceConnection?) {
            if (finished) return
            finished = true
            if (unbind && conn != null) {
                try {
                    context.unbindService(conn)
                } catch (_: Throwable) {
                }
            }
            pending.finish()
        }

        serviceConnection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                val binder = service as? ClashVpnService.LocalBinder
                if (binder == null) {
                    finish(true, this)
                    return
                }
                val svc = binder.getService()
                val conn = this
                // Session startup performs JNI/core readiness waits; never run it on the main thread.
                Thread {
                    try {
                        ClashVpnService.startForegroundServiceCompat(
                            context,
                            Intent(context, ClashVpnService::class.java)
                        )
                        ClashVpnService.startFromRestore(context, svc)
                    } catch (_: Throwable) {
                        context.stopService(Intent(context, ClashVpnService::class.java))
                    } finally {
                        mainHandler.post { finish(true, conn) }
                    }
                }.start()
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                mainHandler.post { finish(false, null) }
            }
        }
        val bound = try {
            context.bindService(
                Intent(context, ClashVpnService::class.java),
                serviceConnection,
                Context.BIND_AUTO_CREATE
            )
        } catch (_: Throwable) {
            false
        }
        if (!bound) {
            finish(false, null)
        }
    }
}
