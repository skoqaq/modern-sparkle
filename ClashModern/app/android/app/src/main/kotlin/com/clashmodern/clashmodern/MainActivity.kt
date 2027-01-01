package com.clashmodern.clashmodern

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL_NAME = "clashmodern/vpn"
        private const val REQ_VPN_PERMISSION = 4001
        private const val REQ_NOTIFICATION_PERMISSION = 4002
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()

    private var vpnService: ClashVpnService? = null
    private var serviceBound = false
    private var pendingPermissionResult: MethodChannel.Result? = null
    private val pendingServiceRunnables = mutableListOf<(ClashVpnService) -> Unit>()

    private val serviceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            val binder = service as? ClashVpnService.LocalBinder ?: return
            val svc = binder.getService()
            vpnService = svc
            val queued = synchronized(pendingServiceRunnables) {
                val copy = pendingServiceRunnables.toList()
                pendingServiceRunnables.clear()
                copy
            }
            queued.forEach { it(svc) }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            vpnService = null
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
        applyOrientationPolicy()
        bindVpnService()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        applyOrientationPolicy()
    }

    private fun applyOrientationPolicy() {
        requestedOrientation = if (resources.configuration.smallestScreenWidthDp >= 600) {
            ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        } else {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                handleMethodCall(call, result)
            }
    }

    override fun onStart() {
        super.onStart()
        bindVpnService()
    }

    override fun onDestroy() {
        pendingPermissionResult?.let {
            pendingPermissionResult = null
            it.error("CANCELLED", "activity destroyed", null)
        }
        if (serviceBound) {
            try {
                unbindService(serviceConnection)
            } catch (_: Throwable) {
            }
            serviceBound = false
        }
        vpnService = null
        worker.shutdown()
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_VPN_PERMISSION) {
            val res = pendingPermissionResult
            pendingPermissionResult = null
            res?.success(resultCode == Activity.RESULT_OK)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun bindVpnService() {
        if (serviceBound) return
        val intent = Intent(this, ClashVpnService::class.java)
        serviceBound = bindService(intent, serviceConnection, Context.BIND_AUTO_CREATE)
    }

    private fun withVpnService(action: (ClashVpnService) -> Unit) {
        val current = vpnService
        if (current != null) {
            action(current)
            return
        }
        synchronized(pendingServiceRunnables) {
            pendingServiceRunnables.add(action)
        }
        bindVpnService()
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "requestVpnPermission" -> {
                maybeRequestNotificationPermission()
                val prepareIntent = VpnService.prepare(this)
                if (prepareIntent == null) {
                    result.success(true)
                } else {
                    pendingPermissionResult?.success(false)
                    pendingPermissionResult = result
                    @Suppress("DEPRECATION")
                    startActivityForResult(prepareIntent, REQ_VPN_PERMISSION)
                }
            }

            "isRunning" -> {
                val svc = vpnService
                if (svc != null) {
                    result.success(svc.isSessionRunning())
                } else {
                    result.success(false)
                }
            }

            "getSystemDns" -> {
                result.success(ClashVpnService.readSystemDnsServers(this))
            }

            "getInstalledApps" -> {
                val pm = packageManager
                val apps = pm.getInstalledApplications(0)
                    .filter { pm.getLaunchIntentForPackage(it.packageName) != null }
                    .map {
                        mapOf(
                            "package" to it.packageName,
                            "label" to (it.loadLabel(pm)?.toString() ?: it.packageName)
                        )
                    }
                    .sortedBy { it["label"]?.lowercase() ?: "" }
                result.success(apps)
            }

            "shareBackup" -> {
                val path = (call.arguments as? Map<*, *>)?.get("path") as? String ?: ""
                val file = resolveShareableBackup(path)
                if (file == null) {
                    result.error("NOT_FOUND", "backup missing or not shareable: $path", null)
                    return
                }
                val uri = androidx.core.content.FileProvider.getUriForFile(
                    this,
                    fileProviderAuthority(),
                    file
                )
                val intent = Intent(Intent.ACTION_SEND)
                    .setType("application/zip")
                    .putExtra(Intent.EXTRA_STREAM, uri)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                startActivity(Intent.createChooser(intent, null))
                result.success(null)
            }

            "getLogcat" -> {
                worker.execute {
                    try {
                        val process = ProcessBuilder(
                            "logcat", "-d", "-t", "2000",
                            "-s", "ClashModernCore", "ClashVpnService"
                        )
                            .redirectErrorStream(true)
                            .start()
                        val out = process.inputStream.bufferedReader().readText()
                        process.waitFor()
                        mainHandler.post { result.success(out.takeLast(200_000)) }
                    } catch (t: Throwable) {
                        mainHandler.post {
                            result.error("LOGCAT_FAILED", t.message ?: t.javaClass.simpleName, null)
                        }
                    }
                }
            }

            "getVpnState" -> {
                val svc = vpnService
                if (svc != null) {
                    result.success(svc.getCurrentState())
                } else {
                    result.success(
                        mapOf(
                            "active" to false,
                            "controllerEndpoint" to "",
                            "coreSecret" to "",
                            "startedAt" to 0L,
                            "tunFd" to null,
                            "systemDns" to ClashVpnService.readSystemDnsServers(this),
                            "homeDir" to ClashVpnService.defaultHomeDir(this)
                        )
                    )
                }
            }

            "startVpn" -> {
                val prepareIntent = VpnService.prepare(this)
                if (prepareIntent != null) {
                    result.error("VPN_PERMISSION_REQUIRED", "VPN permission not granted", null)
                    return
                }
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                val runtimeYaml = (args["runtimeYaml"] as? String)
                    ?: (args["runtimePath"] as? String)
                    ?: ""
                val homeDir = args["homeDir"] as? String
                val memLimitMb = (args["memLimitMb"] as? Number)?.toInt()
                val dnsServers = (args["dnsServers"] as? List<*>)
                    ?.mapNotNull { it as? String }
                val controllerEndpoint = args["controllerEndpoint"] as? String
                val coreSecret = args["coreSecret"] as? String
                val accessMode = args["accessMode"] as? String
                val accessPackages = (args["accessPackages"] as? List<*>)
                    ?.mapNotNull { it as? String }
                val allowIpv6 = args["allowIpv6"] as? Boolean ?: false
                val bypassPrivateNetwork = args["bypassPrivateNetwork"] as? Boolean ?: false
                val allowBypass = args["allowBypass"] as? Boolean ?: false
                val systemProxy = args["systemProxy"] as? Boolean ?: false
                val mixedPort = (args["mixedPort"] as? Number)?.toInt() ?: 7890

                val serviceIntent = Intent(this, ClashVpnService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(serviceIntent)
                } else {
                    startService(serviceIntent)
                }

                withVpnService { svc ->
                    worker.execute {
                        try {
                            val state = svc.startVpnSession(
                                runtimeYamlOrPath = runtimeYaml,
                                homeDirArg = homeDir,
                                memLimitMbArg = memLimitMb,
                                dnsServersArg = dnsServers,
                                requestedEndpoint = controllerEndpoint,
                                requestedSecret = coreSecret,
                                accessMode = accessMode,
                                accessPackages = accessPackages,
                                allowIpv6 = allowIpv6,
                                bypassPrivateNetwork = bypassPrivateNetwork,
                                allowBypass = allowBypass,
                                systemProxy = systemProxy,
                                mixedPort = mixedPort
                            )
                            mainHandler.post { result.success(state) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error(
                                    "VPN_START_FAILED",
                                    t.message ?: t.javaClass.simpleName,
                                    null
                                )
                            }
                        }
                    }
                }
            }

            "stopVpn" -> {
                val svc = vpnService
                if (svc == null) {
                    result.success(null)
                    return
                }
                worker.execute {
                    try {
                        svc.stopVpnSession()
                        mainHandler.post { result.success(null) }
                    } catch (t: Throwable) {
                        mainHandler.post {
                            result.error(
                                "VPN_STOP_FAILED",
                                t.message ?: t.javaClass.simpleName,
                                null
                            )
                        }
                    }
                }
            }

            "moveTaskToBack" -> {
                moveTaskToBack(true)
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun maybeRequestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_NOTIFICATION_PERMISSION)
            }
        }
    }

    private fun fileProviderAuthority(): String = "${applicationInfo.packageName}.fileprovider"

    private fun backupShareRoot(): File =
        File(filesDir, "clashmodern/backups").canonicalFile

    private fun resolveShareableBackup(path: String): File? {
        if (path.isBlank()) return null
        val file = try {
            File(path).canonicalFile
        } catch (_: Throwable) {
            return null
        }
        if (!file.isFile) return null
        val root = backupShareRoot()
        val prefix = root.path + File.separator
        return if (file.path == root.path || file.path.startsWith(prefix)) file else null
    }
}
