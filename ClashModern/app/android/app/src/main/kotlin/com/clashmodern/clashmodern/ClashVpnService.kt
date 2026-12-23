package com.clashmodern.clashmodern

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.util.Log
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.util.UUID

class ClashVpnService : VpnService(), ComponentCallbacks2 {

    companion object {
        private const val TAG = "ClashVpnService"
        private const val CHANNEL_ID = "clashmodern_vpn"
        private const val NOTIFICATION_ID = 202612
        private const val DEFAULT_MEM_LIMIT_MB = 36

        // CMFA parity (bypass_private_route arrays): private ranges stay
        // reachable when "bypass private network" is on. The virtual DNS
        // portal route is re-added by the caller.
        private val PRIVATE_V4_ROUTES = listOf(
            "10.0.0.0" to 8,
            "172.16.0.0" to 12,
            "192.168.0.0" to 16,
            "169.254.0.0" to 16,
            "100.64.0.0" to 10
        )
        private val PRIVATE_V6_ROUTES = listOf(
            "fc00::" to 7,
            "fe80::" to 10
        )

        private const val RESTORE_STORE = "clashmodern_vpn_restore"

        /// Persisted "tunnel was running" flag consumed by RestartReceiver
        /// after BOOT_COMPLETED / MY_PACKAGE_REPLACED.
        fun setRestoreOnBoot(context: Context, running: Boolean) {
            context.getSharedPreferences(RESTORE_STORE, Context.MODE_PRIVATE)
                .edit()
                .putBoolean("running", running)
                .apply()
        }

        fun shouldRestoreOnBoot(context: Context): Boolean {
            return context.getSharedPreferences(RESTORE_STORE, Context.MODE_PRIVATE)
                .getBoolean("running", false)
        }

        fun runtimeConfigPathFor(context: Context): String {
            return java.io.File(defaultHomeDir(context), "runtime.yaml").path
        }

        @Volatile
        private var nativeLoaded = false

        @Volatile
        private var nativeLoadError: String? = null

        init {
            try {
                System.loadLibrary("clash")
                nativeLoaded = true
            } catch (t: Throwable) {
                nativeLoadError = t.message ?: t.javaClass.simpleName
                Log.e(TAG, "Failed to load libclash.so", t)
            }
        }

        fun defaultHomeDir(context: Context): String {
            val dir = File(context.filesDir, "clashmodern")
            if (!dir.exists()) {
                dir.mkdirs()
            }
            return dir.absolutePath
        }

        fun readSystemDnsServers(context: Context): List<String> {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return emptyList()
            val network = cm.activeNetwork ?: return emptyList()
            val props = cm.getLinkProperties(network) ?: return emptyList()
            return props.dnsServers
                .mapNotNull { it.hostAddress }
                .map { addr ->
                    val zoneIdx = addr.indexOf('%')
                    if (zoneIdx >= 0) addr.substring(0, zoneIdx) else addr
                }
                .distinct()
        }

        private fun allocateFreeLoopbackPort(): Int {
            ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { sock ->
                return sock.localPort
            }
        }
    }

    data class SessionState(
        val active: Boolean,
        val controllerEndpoint: String,
        val coreSecret: String,
        val startedAt: Long,
        val tunFd: Int,
        val systemDnsServers: List<String>,
        val homeDir: String
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "active" to active,
            "controllerEndpoint" to controllerEndpoint,
            "coreSecret" to coreSecret,
            "startedAt" to startedAt,
            "tunFd" to if (tunFd > 0) tunFd else null,
            "systemDns" to systemDnsServers,
            "homeDir" to homeDir
        )
    }

    inner class LocalBinder : Binder() {
        fun getService(): ClashVpnService = this@ClashVpnService
    }

    private val binder = LocalBinder()
    private val stateLock = Any()

    @Volatile
    private var tunPfd: ParcelFileDescriptor? = null

    @Volatile
    private var sessionState: SessionState? = null

    private external fun nativeStart(
        homeDir: String,
        configPath: String,
        controllerAddr: String,
        secret: String,
        tunFd: Int,
        memLimitMb: Int
    ): String?

    private external fun nativeStop()
    private external fun nativeIsRunning(): Boolean
    private external fun nativeForceGC()
    private external fun nativeVersion(): String

    override fun onBind(intent: Intent?): IBinder {
        if (intent?.action == SERVICE_INTERFACE) {
            return super.onBind(intent) ?: binder
        }
        return binder
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // BIND_AUTO_CREATE from MainActivity must not promote a foreground
        // service. Only startForegroundService() hits this path, and Android 12+
        // requires startForeground within ~5s of that call.
        try {
            promoteForegroundNotification("ClashModern VPN")
        } catch (t: Throwable) {
            Log.e(TAG, "startForeground failed in onStartCommand", t)
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() {
        Log.w(TAG, "VPN permission revoked by system; stopping session")
        stopVpnSession()
        super.onRevoke()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (nativeLoaded && level >= TRIM_MEMORY_UI_HIDDEN && isSessionRunning()) {
            try {
                nativeForceGC()
            } catch (t: Throwable) {
                Log.w(TAG, "nativeForceGC failed onTrimMemory($level)", t)
            }
        }
    }

    override fun onDestroy() {
        stopVpnSession()
        super.onDestroy()
    }

    fun isSessionRunning(): Boolean {
        val current = sessionState ?: return false
        return current.active && nativeLoaded && nativeIsRunning()
    }

    fun getCurrentState(): Map<String, Any?> {
        val home = defaultHomeDir(this)
        val dns = readSystemDnsServers(this)
        val current = synchronized(stateLock) { sessionState }
        if (current != null && isSessionRunning()) {
            return current.toMap()
        }
        return SessionState(
            active = false,
            controllerEndpoint = "",
            coreSecret = "",
            startedAt = 0L,
            tunFd = -1,
            systemDnsServers = dns,
            homeDir = home
        ).toMap()
    }

    fun startVpnSession(
        runtimeYamlOrPath: String,
        homeDirArg: String?,
        memLimitMbArg: Int?,
        dnsServersArg: List<String>?,
        requestedEndpoint: String?,
        requestedSecret: String?,
        accessMode: String? = null,
        accessPackages: List<String>? = null,
        allowIpv6: Boolean = false,
        bypassPrivateNetwork: Boolean = false,
        allowBypass: Boolean = false,
        systemProxy: Boolean = false,
        mixedPort: Int = 7890
    ): Map<String, Any?> {
        if (!nativeLoaded) {
            stopForegroundCompat()
            stopSelf()
            throw IllegalStateException("libclash.so not loaded: ${nativeLoadError ?: "unknown error"}")
        }

        synchronized(stateLock) {
            stopVpnSessionLocked()

            val homeDir = if (!homeDirArg.isNullOrBlank()) homeDirArg else defaultHomeDir(this)
            val homeFile = File(homeDir)
            if (!homeFile.exists()) {
                homeFile.mkdirs()
            }

            val configPath = resolveRuntimeConfigPath(homeFile, runtimeYamlOrPath)
            val memLimitMb = memLimitMbArg ?: DEFAULT_MEM_LIMIT_MB

            val systemDns = if (!dnsServersArg.isNullOrEmpty()) {
                dnsServersArg
            } else {
                readSystemDnsServers(this)
            }

            val endpoint = if (!requestedEndpoint.isNullOrBlank() && !requestedEndpoint.endsWith(":0")) {
                requestedEndpoint
            } else {
                "127.0.0.1:${allocateFreeLoopbackPort()}"
            }
            val secret = if (!requestedSecret.isNullOrBlank()) {
                requestedSecret
            } else {
                UUID.randomUUID().toString().replace("-", "")
            }

            promoteForegroundNotification("Starting ClashModern VPN...")

            val builder = Builder()
                .setSession("ClashModern")
                .setMtu(9000)
                .addAddress("172.19.0.1", 30)
                .addDnsServer("172.19.0.2")

            // CMFA parity: IPv6 interfaces/routes only when the dashboard
            // IPv6 switch is on (the core config keeps its own IPv6 knob).
            if (allowIpv6) {
                builder.addAddress("fdfe:dcba:9876::1", 126)
            }

            // Route everything by default; "bypass private network" replaces
            // the default route with the private ranges (LAN and intranet
            // stay reachable while connected) plus the virtual DNS route.
            if (bypassPrivateNetwork) {
                for ((ip, prefix) in PRIVATE_V4_ROUTES) {
                    builder.addRoute(ip, prefix)
                }
                builder.addRoute("172.19.0.2", 32)
                if (allowIpv6) {
                    for ((ip, prefix) in PRIVATE_V6_ROUTES) {
                        builder.addRoute(ip, prefix)
                    }
                    builder.addRoute("fdfe:dcba:9876::1", 128)
                }
            } else {
                builder.addRoute("0.0.0.0", 0)
                if (allowIpv6) {
                    builder.addRoute("::", 0)
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
            }

            // Per-app access control (ClashMeta for Android semantics): an
            // allowlist routes ONLY the listed apps through the tunnel, a
            // blocklist routes everything except the listed apps (the
            // dashboard itself is always excluded). VpnService rejects
            // mixing both lists, so exactly one branch applies. Loopback
            // RPC (dashboard ↔ core over 127.0.0.1) never traverses the tun.
            val packages = accessPackages.orEmpty()
            when (accessMode) {
                // CMFA AcceptSelected: the dashboard itself joins the allow
                // list (its loopback RPC never traverses the tun anyway).
                "allow" ->
                    for (pkg in packages + packageName) {
                        try {
                            builder.addAllowedApplication(pkg)
                        } catch (e: Exception) {
                            Log.w(TAG, "addAllowedApplication failed for $pkg", e)
                        }
                    }
                "block" -> {
                    try {
                        builder.addDisallowedApplication(packageName)
                    } catch (e: Exception) {
                        Log.w(TAG, "addDisallowedApplication failed for $packageName", e)
                    }
                    for (pkg in packages) {
                        try {
                            builder.addDisallowedApplication(pkg)
                        } catch (e: Exception) {
                            Log.w(TAG, "addDisallowedApplication failed for $pkg", e)
                        }
                    }
                }
                else ->
                    try {
                        builder.addDisallowedApplication(packageName)
                    } catch (e: Exception) {
                        Log.w(TAG, "addDisallowedApplication failed for $packageName", e)
                    }
            }

            // CMFA parity: Android 10+ system HTTP proxy can point the
            // proxy-aware apps straight at the core's mixed-port listener
            // (loopback is device-global; traffic never re-enters raw tun).
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && systemProxy) {
                try {
                    builder.setHttpProxy(
                        ProxyInfo.buildDirectProxy("127.0.0.1", mixedPort)
                    )
                } catch (e: Exception) {
                    Log.w(TAG, "setHttpProxy failed", e)
                }
            }

            if (allowBypass) {
                builder.allowBypass()
            }

            val pfd = try {
                builder.establish()
                    ?: throw IllegalStateException("VpnService.Builder.establish() returned null (permission missing or revoked)")
            } catch (t: Throwable) {
                stopForegroundCompat()
                stopSelf()
                throw t
            }

            tunPfd = pfd
            val fd = pfd.fd

            val err = nativeStart(homeDir, configPath, endpoint, secret, fd, memLimitMb)
            if (!err.isNullOrEmpty()) {
                try {
                    pfd.close()
                } catch (_: Throwable) {
                }
                tunPfd = null
                stopForegroundCompat()
                stopSelf()
                throw IllegalStateException("Mihomo core start failed: $err")
            }

            val state = SessionState(
                active = true,
                controllerEndpoint = endpoint,
                coreSecret = secret,
                startedAt = System.currentTimeMillis(),
                tunFd = fd,
                systemDnsServers = systemDns,
                homeDir = homeDir
            )
            sessionState = state
            setRestoreOnBoot(this@ClashVpnService, running = true)
            promoteForegroundNotification("Connected (${systemDns.size} DNS)")
            return state.toMap()
        }
    }

    fun stopVpnSession() {
        synchronized(stateLock) {
            stopVpnSessionLocked()
        }
        stopSelf()
    }

    private fun stopVpnSessionLocked() {
        if (nativeLoaded) {
            try {
                nativeStop()
            } catch (t: Throwable) {
                Log.w(TAG, "nativeStop failed", t)
            }
        }
        val pfd = tunPfd
        tunPfd = null
        if (pfd != null) {
            try {
                pfd.close()
            } catch (t: Throwable) {
                Log.w(TAG, "Closing TUN ParcelFileDescriptor failed", t)
            }
        }
        sessionState = null
        setRestoreOnBoot(this@ClashVpnService, running = false)
        stopForegroundCompat()
    }

    private fun resolveRuntimeConfigPath(homeDir: File, runtimeYamlOrPath: String): String {
        val trimmed = runtimeYamlOrPath.trim()
        if (trimmed.isEmpty()) {
            throw IllegalArgumentException("runtimeYaml is empty")
        }
        if (!trimmed.contains('\n') && !trimmed.contains('\r')) {
            val candidate = File(trimmed)
            if (candidate.exists() && candidate.isFile) {
                return candidate.absolutePath
            }
        }
        val target = File(homeDir, "runtime.yaml")
        target.writeText(runtimeYamlOrPath, Charsets.UTF_8)
        return target.absolutePath
    }

    private fun promoteForegroundNotification(text: String) {
        ensureNotificationChannel()
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pendingIntent = if (launchIntent != null) {
            PendingIntent.getActivity(
                this,
                0,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        } else {
            null
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setContentTitle("ClashModern")
            .setContentText(text)
            .setSmallIcon(applicationInfo.icon)
            .setOngoing(true)
        if (pendingIntent != null) {
            builder.setContentIntent(pendingIntent)
        }

        val notification = builder.build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java) ?: return
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "ClashModern VPN",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Keeps the ClashModern proxy tunnel active in the background"
                    setShowBadge(false)
                }
                nm.createNotificationChannel(channel)
            }
        }
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Throwable) {
        }
    }
}
