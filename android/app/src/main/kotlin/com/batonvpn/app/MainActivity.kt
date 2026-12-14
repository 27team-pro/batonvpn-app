package com.batonvpn.app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val reqVpn = 7001
    private var pendingPrepare: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "baton/vpn")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Окно Android «Разрешить VPN?» (один раз) и разрешение на уведомления.
                    "prepare" -> prepare(result)
                    "start" -> start(call.argument<String>("config") ?: "", result)
                    "stop" -> {
                        stopVpn()
                        result.success(null)
                    }
                    "status" -> result.success(
                        mapOf(
                            "running" to (VpnBridge.status == VpnBridge.Status.RUNNING),
                            "error" to VpnBridge.error,
                        )
                    )
                    "log" -> {
                        val hev = File(filesDir, "tunnel.log")
                        val tail = if (hev.exists()) hev.readText().takeLast(4000) else "(нет)"
                        result.success(VpnBridge.logText() + "\n--- tun2socks ---\n" + tail)
                    }
                    "deviceId" -> result.success(
                        Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID)
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun prepare(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7002)
        }
        val intent = VpnService.prepare(this)
        if (intent == null) {
            result.success(true)
            return
        }
        pendingPrepare?.success(false)
        pendingPrepare = result
        @Suppress("DEPRECATION")
        startActivityForResult(intent, reqVpn)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == reqVpn) {
            pendingPrepare?.success(resultCode == Activity.RESULT_OK)
            pendingPrepare = null
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun start(config: String, result: MethodChannel.Result) {
        File(filesDir, "config.json").writeText(config)
        VpnBridge.status = VpnBridge.Status.STARTING
        VpnBridge.error = ""
        val intent = Intent(this, BatonVpnService::class.java).setAction(BatonVpnService.ACTION_START)
        startForegroundService(intent)
        // Ждём в отдельном потоке: окно не зависает, пока поднимается туннель.
        Thread {
            val end = System.currentTimeMillis() + 20000
            while (System.currentTimeMillis() < end) {
                val s = VpnBridge.status
                if (s == VpnBridge.Status.RUNNING || s == VpnBridge.Status.ERROR) break
                Thread.sleep(150)
            }
            runOnUiThread {
                when (VpnBridge.status) {
                    VpnBridge.Status.RUNNING -> result.success(null)
                    VpnBridge.Status.ERROR -> result.error("vpn", VpnBridge.error, null)
                    else -> {
                        stopVpn()
                        result.error("vpn", "VPN не успел запуститься.\n" + VpnBridge.logText(), null)
                    }
                }
            }
        }.start()
    }

    private fun stopVpn() {
        val s = BatonVpnService.instance
        if (s != null) {
            startService(Intent(this, BatonVpnService::class.java).setAction(BatonVpnService.ACTION_STOP))
        }
        VpnBridge.status = VpnBridge.Status.IDLE
    }
}
