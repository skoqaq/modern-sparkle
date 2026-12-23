package com.clashmodern.clashmodern

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder

/**
 * Restores the VPN tunnel after a reboot or an app update when it was
 * running before (ClashMeta for Android parity: shouldStartClashOnBoot).
 * The tunnel config is the dashboard-rendered home/runtime.yaml, so the
 * dashboard must have started a tunnel at least once.
 */
class RestartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                if (!ClashVpnService.shouldRestoreOnBoot(context)) {
                    return
                }
                restore(context)
            }
        }
    }

    private fun restore(context: Context) {
        var vpnService: ClashVpnService? = null
        val serviceConnection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                val binder = service as? ClashVpnService.LocalBinder ?: return
                val svc = binder.getService()
                vpnService = svc
                context.startForegroundService(Intent(context, ClashVpnService::class.java))
                try {
                    svc.startVpnSession(
                        runtimeYamlOrPath = ClashVpnService.runtimeConfigPathFor(context),
                        homeDirArg = null,
                        memLimitMbArg = null,
                        dnsServersArg = null,
                        requestedEndpoint = null,
                        requestedSecret = null
                    )
                } catch (_: Throwable) {
                    context.stopService(Intent(context, ClashVpnService::class.java))
                }
                // Keep the service bound for the process lifetime is not
                // needed: the foreground service outlives this receiver.
                context.unbindService(this)
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                vpnService = null
            }
        }
        context.bindService(
            Intent(context, ClashVpnService::class.java),
            serviceConnection,
            Context.BIND_AUTO_CREATE
        )
    }
}
