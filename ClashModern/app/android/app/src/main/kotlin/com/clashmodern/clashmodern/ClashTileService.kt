package com.clashmodern.clashmodern

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Quick-settings tile that starts and stops the VPN tunnel, mirroring the
 * ClashMeta for Android tile. The runtime configuration written by the
 * dashboard (home/runtime.yaml) is reused, so the tile only works after the
 * dashboard has started a tunnel at least once (VPN permission persists).
 */
class ClashTileService : TileService() {
    private val mainHandler = Handler(Looper.getMainLooper())

    private var vpnService: ClashVpnService? = null
    private var serviceBound = false
    private val pending = mutableListOf<(ClashVpnService) -> Unit>()

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            val binder = service as? ClashVpnService.LocalBinder ?: return
            val svc = binder.getService()
            vpnService = svc
            val queued = synchronized(pending) {
                val copy = pending.toList()
                pending.clear()
                copy
            }
            queued.forEach { it(svc) }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            vpnService = null
        }
    }

    override fun onClick() {
        val tile = qsTile ?: return

        // Always query the bound service state off the main thread: an
        // unbound tile must not assume "not running" and restart the tunnel.
        bindVpnService { svc ->
            Thread {
                try {
                    if (svc.isSessionRunning()) {
                        svc.stopVpnSession()
                        stopService(Intent(this, ClashVpnService::class.java))
                        mainHandler.post { updateTile(qsTile, running = false, label = "") }
                    } else {
                        ClashVpnService.startForegroundServiceCompat(
                            this,
                            Intent(this, ClashVpnService::class.java)
                        )
                        ClashVpnService.startFromRestore(this, svc)
                        mainHandler.post { updateTile(qsTile, running = true, label = "") }
                    }
                } catch (_: Throwable) {
                    stopService(Intent(this, ClashVpnService::class.java))
                    mainHandler.post { updateTile(qsTile, running = false, label = "") }
                }
            }.start()
        }
        updateTile(tile, running = false, label = "")
    }

    override fun onStartListening() {
        super.onStartListening()
        bindVpnService { svc ->
            updateTile(qsTile, running = svc.isSessionRunning(), label = "")
        }
    }

    override fun onStopListening() {
        unbindVpnService()
        super.onStopListening()
    }

    override fun onDestroy() {
        unbindVpnService()
        super.onDestroy()
    }

    private fun bindVpnService(action: (ClashVpnService) -> Unit) {
        val svc = vpnService
        if (svc != null) {
            action(svc)
            return
        }
        synchronized(pending) {
            pending.add(action)
        }
        serviceBound = bindService(
            Intent(this, ClashVpnService::class.java),
            connection,
            Context.BIND_AUTO_CREATE
        )
    }

    private fun unbindVpnService() {
        if (!serviceBound) return
        try {
            unbindService(connection)
        } catch (_: Throwable) {
        }
        serviceBound = false
        vpnService = null
    }

    private fun updateTile(tile: Tile?, running: Boolean, label: String) {
        tile ?: return
        tile.state = if (running) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = if (label.isEmpty()) getString(R.string.tile_label) else label
        tile.icon = Icon.createWithResource(this, R.drawable.ic_stat_notify)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(R.string.tile_subtitle)
        }
        tile.updateTile()
    }
}
