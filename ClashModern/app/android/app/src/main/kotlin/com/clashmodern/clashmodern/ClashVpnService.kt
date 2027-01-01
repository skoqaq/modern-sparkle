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
import android.net.IpPrefix
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.security.SecureRandom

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

        fun startForegroundServiceCompat(context: Context, intent: Intent) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        private fun saveRestoreConfig(
            context: Context,
            homeDir: String,
            memLimitMb: Int,
            dnsServers: List<String>,
            accessMode: String?,
            accessPackages: List<String>?,
            allowIpv6: Boolean,
            bypassPrivateNetwork: Boolean,
            allowBypass: Boolean,
            systemProxy: Boolean,
            mixedPort: Int
        ) {
            val json = JSONObject()
                .put("homeDir", homeDir)
                .put("memLimitMb", memLimitMb)
                .put("dnsServers", JSONArray(dnsServers))
                .put("accessMode", accessMode ?: "")
                .put("accessPackages", JSONArray(accessPackages.orEmpty()))
                .put("allowIpv6", allowIpv6)
                .put("bypassPrivateNetwork", bypassPrivateNetwork)
                .put("allowBypass", allowBypass)
                .put("systemProxy", systemProxy)
                .put("mixedPort", mixedPort)
            context.getSharedPreferences(RESTORE_STORE, Context.MODE_PRIVATE)
                .edit()
                .putString("config", json.toString())
                .apply()
        }

        /// Re-create the tunnel using the exact settings stored by the last
        /// successful dashboard start (Tile / boot restore parity).
        fun startFromRestore(context: Context, svc: ClashVpnService): Map<String, Any?> {
            val raw = context.getSharedPreferences(RESTORE_STORE, Context.MODE_PRIVATE)
                .getString("config", null)
            val json = if (raw != null) {
                try {
                    JSONObject(raw)
                } catch (_: Throwable) {
                    JSONObject()
                }
            } else {
                JSONObject()
            }
            fun stringList(key: String): List<String>? {
                val arr = json.optJSONArray(key) ?: return null
                val out = ArrayList<String>(arr.length())
                for (i in 0 until arr.length()) {
                    val v = arr.optString(i, "")
                    if (v.isNotEmpty()) out.add(v)
                }
                return out
            }
            val homeDir = json.optString("homeDir", "").ifEmpty { null }
            val runtimePath = if (homeDir != null) {
                File(homeDir, "runtime.yaml").path
            } else {
                runtimeConfigPathFor(context)
            }
            return svc.startVpnSession(
                runtimeYamlOrPath = runtimePath,
                homeDirArg = homeDir,
                memLimitMbArg = if (json.has("memLimitMb")) json.optInt("memLimitMb") else null,
                dnsServersArg = stringList("dnsServers"),
                requestedEndpoint = null,
                requestedSecret = null,
                accessMode = json.optString("accessMode", "").ifEmpty { null },
                accessPackages = stringList("accessPackages"),
                allowIpv6 = json.optBoolean("allowIpv6", false),
                bypassPrivateNetwork = json.optBoolean("bypassPrivateNetwork", false),
                allowBypass = json.optBoolean("allowBypass", false),
                systemProxy = json.optBoolean("systemProxy", false),
                mixedPort = json.optInt("mixedPort", 7890)
            )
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

        private val secureRandom = SecureRandom()

        /// Matches desktop MAX_CONTROLLER_PORT_ATTEMPTS for random-mode retries.
        private const val MAX_CONTROLLER_PORT_ATTEMPTS = 5

        private fun generateStrongSecret(): String {
            val bytes = ByteArray(32)
            secureRandom.nextBytes(bytes)
            return bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
        }

        /// Keep the controller loopback-only. A non-loopback host is clamped to
        /// 127.0.0.1 with the same port so explicit fixed-port configs remain
        /// compatible without exposing the controller on LAN interfaces. A zero
        /// or malformed endpoint returns null so the caller allocates a fresh
        /// ephemeral loopback port.
        private fun normalizeLoopbackEndpoint(raw: String?): String? {
            val value = raw?.trim().orEmpty()
            if (value.isEmpty()) return null
            val idx = value.lastIndexOf(':')
            if (idx <= 0 || idx >= value.length - 1) return null
            val host = value.substring(0, idx)
                .trim()
                .removePrefix("[")
                .removeSuffix("]")
                .lowercase()
            val port = value.substring(idx + 1).toIntOrNull() ?: return null
            if (port !in 1..65535) return null
            val isLoopback = host == "localhost" || host == "::1" || host == "127.0.0.1" || host.startsWith("127.")
            if (!isLoopback) return "127.0.0.1:$port"
            return if (host.contains(':')) "[$host]:$port" else "$host:$port"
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
            try {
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

            val requestedEp = normalizeLoopbackEndpoint(requestedEndpoint)
            val secret = if (!requestedSecret.isNullOrBlank()) {
                requestedSecret
            } else {
                generateStrongSecret()
            }

            promoteForegroundNotification("Starting ClashModern VPN...")

            // Always capture both address families so IPv6 cannot leak past
            // the tunnel when the dashboard disables IPv6 processing.
            val builder = Builder()
                .setSession("ClashModern")
                .setMtu(9000)
                .addAddress("172.19.0.1", 30)
                .addAddress("fdfe:dcba:9876::1", 126)
                .addDnsServer("172.19.0.2")
                .addRoute("0.0.0.0", 0)
                .addRoute("::", 0)

            // "Bypass private network" excludes LAN/intranet prefixes from the
            // tunnel while keeping the default routes. Android 13+ supports
            // excludeRoute; older releases keep routing LAN through the core.
            if (bypassPrivateNetwork && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                for ((ip, prefix) in PRIVATE_V4_ROUTES + PRIVATE_V6_ROUTES) {
                    try {
                        builder.excludeRoute(IpPrefix(InetAddress.getByName(ip), prefix))
                    } catch (e: Exception) {
                        Log.w(TAG, "excludeRoute failed for $ip/$prefix", e)
                    }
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
                // Keep the dashboard/core UID outside the tunnel: there is no
                // VpnService.protect hook, so allowing it would loop core
                // upstream sockets back into our own TUN device.
                "allow" -> {
                    if (packages.isEmpty()) {
                        Log.w(TAG, "allowlist mode selected with no packages; excluding dashboard only")
                        try {
                            builder.addDisallowedApplication(packageName)
                        } catch (e: Exception) {
                            Log.w(TAG, "addDisallowedApplication failed for $packageName", e)
                        }
                    } else {
                        for (pkg in packages) {
                            if (pkg == packageName) continue
                            try {
                                builder.addAllowedApplication(pkg)
                            } catch (e: Exception) {
                                Log.w(TAG, "addAllowedApplication failed for $pkg", e)
                            }
                        }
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

            // Secret timing guard: the secret is passed only to the embedded core.
            // nativeStart verifies the loopback listener is owned by this process
            // before sending any authenticated /version probe, and sessionState
            // (which exposes coreSecret to the dashboard) is created only after
            // nativeStart succeeds. Random mode retries up to 5 attempts on a
            // PORT_CONFLICT from the Go core (foreign listener on the port);
            // explicit fixed endpoints keep a single attempt with a clear error.
            var chosenEndpoint = requestedEp
            var startErr: String? = null
            val maxAttempts = if (requestedEp == null) MAX_CONTROLLER_PORT_ATTEMPTS else 1
            for (attempt in 1..maxAttempts) {
                val endpoint = requestedEp ?: "127.0.0.1:${allocateFreeLoopbackPort()}"
                chosenEndpoint = endpoint
                startErr = nativeStart(homeDir, configPath, endpoint, secret, fd, memLimitMb)
                if (startErr == null) break
                if (startErr.startsWith("PORT_CONFLICT") && attempt < maxAttempts) continue
                break
            }
            if (!startErr.isNullOrEmpty()) {
                try {
                    pfd.close()
                } catch (_: Throwable) {
                }
                tunPfd = null
                stopForegroundCompat()
                stopSelf()
                throw IllegalStateException("Mihomo core start failed: $startErr")
            }

            val state = SessionState(
                active = true,
                controllerEndpoint = chosenEndpoint ?: "",
                coreSecret = secret,
                startedAt = System.currentTimeMillis(),
                tunFd = fd,
                systemDnsServers = systemDns,
                homeDir = homeDir
            )
            sessionState = state
            saveRestoreConfig(
                this@ClashVpnService,
                homeDir = homeDir,
                memLimitMb = memLimitMb,
                dnsServers = systemDns,
                accessMode = accessMode,
                accessPackages = accessPackages,
                allowIpv6 = allowIpv6,
                bypassPrivateNetwork = bypassPrivateNetwork,
                allowBypass = allowBypass,
                systemProxy = systemProxy,
                mixedPort = mixedPort
            )
            setRestoreOnBoot(this@ClashVpnService, running = true)
            promoteForegroundNotification("Connected (${systemDns.size} DNS)")
            return state.toMap()
            } catch (t: Throwable) {
                try {
                    stopVpnSessionLocked()
                } catch (_: Throwable) {
                }
                stopSelf()
                throw t
            }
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
            .setSmallIcon(R.drawable.ic_stat_notify)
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
