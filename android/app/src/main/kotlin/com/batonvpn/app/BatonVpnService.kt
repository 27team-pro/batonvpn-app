package com.batonvpn.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket

/**
 * VPN для Android: Xray слушает SOCKS на 127.0.0.1, tun2socks переводит
 * пакеты из виртуального интерфейса в этот SOCKS.
 *
 * Само приложение исключено из VPN (addDisallowedApplication): так
 * исходящие соединения Xray идут напрямую к серверу и не зацикливаются.
 */
class BatonVpnService : VpnService() {
    companion object {
        const val ACTION_START = "com.batonvpn.app.START"
        const val ACTION_STOP = "com.batonvpn.app.STOP"
        const val SOCKS_PORT = 10808
        const val MAPDNS_ADDRESS = "198.18.0.2"
        private const val CHANNEL = "vpn"
        private const val NOTIFICATION_ID = 1

        @Volatile
        var instance: BatonVpnService? = null
    }

    private var tun: ParcelFileDescriptor? = null
    private var xray: Process? = null
    private var worker: Thread? = null
    @Volatile private var stopping = false

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                shutdown()
                return START_NOT_STICKY
            }
            ACTION_START -> {
                instance = this
                stopping = false
                showForeground()
                if (worker?.isAlive != true) {
                    worker = Thread({ run() }, "baton-vpn").also { it.start() }
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() {
        // Пользователь выключил VPN в системе или включил другой.
        shutdown()
    }

    override fun onDestroy() {
        shutdown()
        super.onDestroy()
    }

    private fun run() {
        try {
            VpnBridge.clearLog()
            VpnBridge.error = ""
            VpnBridge.status = VpnBridge.Status.STARTING

            val assets = prepareAssets()
            val cfg = File(filesDir, "config.json")
            if (!cfg.exists()) throw IllegalStateException("Нет конфигурации VPN.")

            startXray(assets, cfg)
            if (!waitPort(SOCKS_PORT, 8000)) {
                throw IllegalStateException("Xray не запустился.\n" + VpnBridge.logText())
            }
            if (stopping) return
            startTunnel()
            if (stopping) return

            VpnBridge.status = VpnBridge.Status.RUNNING
            updateNotification()

            // Если Xray упал сам, выключаем VPN: иначе интернет пропадёт без пояснений.
            val p = xray
            while (p != null && p.isAlive && !stopping) {
                try {
                    val st = TProxyService.TProxyGetStats()
                    if (st != null && st.size >= 4) {
                        VpnBridge.log("tun: пакетов туда ${st[0]} (${st[1]} Б), обратно ${st[2]} (${st[3]} Б)")
                    }
                } catch (_: Throwable) {
                }
                Thread.sleep(5000)
            }
            if (!stopping) {
                throw IllegalStateException("Xray остановился.\n" + VpnBridge.logText())
            }
        } catch (e: Throwable) {
            if (!stopping) {
                VpnBridge.error = e.message ?: e.toString()
                VpnBridge.status = VpnBridge.Status.ERROR
                shutdown(keepError = true)
            }
        }
    }

    /** Копирует списки сайтов (geoip, geosite) из приложения в файлы. */
    private fun prepareAssets(): File {
        val dir = File(filesDir, "xray").also { it.mkdirs() }
        for (name in listOf("geoip.dat", "geosite.dat")) {
            // Файлы небольшие (около 0,7 МБ), копируем при каждом запуске:
            // так после обновления приложения всегда свежие списки.
            val out = File(dir, name)
            assets.open("xray/$name").use { i -> out.outputStream().use { o -> i.copyTo(o) } }
        }
        return dir
    }

    private fun startXray(assetDir: File, cfg: File) {
        val bin = File(applicationInfo.nativeLibraryDir, "libxray.so")
        if (!bin.exists()) throw IllegalStateException("В приложении нет движка Xray.")
        val pb = ProcessBuilder(bin.absolutePath, "run", "-c", cfg.absolutePath)
        pb.environment()["XRAY_LOCATION_ASSET"] = assetDir.absolutePath
        pb.directory(filesDir)
        pb.redirectErrorStream(true)
        val p = pb.start()
        xray = p
        Thread({
            try {
                p.inputStream.bufferedReader().forEachLine { VpnBridge.log(it) }
            } catch (_: Throwable) {
            }
        }, "baton-xray-log").also { it.isDaemon = true }.start()
    }

    private fun startTunnel() {
        val builder = Builder()
            .setSession("БатонVPN")
            .setMtu(1500)
            .addAddress("198.18.0.1", 32)
            .addAddress("fc00::1", 128)
            .addRoute("0.0.0.0", 0)
            .addRoute("::", 0)
            // DNS отвечает сам туннель (mapdns): имя сайта превращается в
            // временный адрес, а в Xray уходит уже с именем. Так правила по
            // доменам работают, и DNS не зависит от UDP через сервер.
            .addDnsServer(MAPDNS_ADDRESS)
        // Сами не идём через VPN: Xray ходит к серверу напрямую.
        builder.addDisallowedApplication(packageName)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        val fd = builder.establish()
            ?: throw IllegalStateException("Android не дал создать VPN. Разрешите VPN для БатонVPN.")
        tun = fd

        val conf = File(filesDir, "tunnel.yml")
        val hevLog = File(filesDir, "tunnel.log")
        hevLog.delete()
        // Подробный журнал только в пробных сборках (BATON_DEBUG): Xray тогда
        // пишет loglevel info.
        val debug = File(filesDir, "config.json").readText().contains("\"loglevel\": \"info\"")
        conf.writeText(
            """
            tunnel:
              mtu: 1500
              ipv4: 198.18.0.1
              ipv6: 'fc00::1'
            socks5:
              port: $SOCKS_PORT
              address: 127.0.0.1
              udp: 'udp'
            mapdns:
              address: $MAPDNS_ADDRESS
              port: 53
              network: 100.64.0.0
              netmask: 255.192.0.0
              cache-size: 10000
            misc:
              task-stack-size: 81920
              connect-timeout: 5000
              read-write-timeout: 60000
              log-file: ${hevLog.absolutePath}
              log-level: ${if (debug) "info" else "warn"}
            """.trimIndent() + "\n"
        )
        // В отдельном потоке: если вызов держит поток до остановки, ничего не зависнет.
        Thread({
            try {
                TProxyService.TProxyStartService(conf.absolutePath, fd.fd)
            } catch (e: Throwable) {
                VpnBridge.log("tun2socks: $e")
            }
        }, "baton-tun").start()
        Thread.sleep(300)
    }

    private fun waitPort(port: Int, timeoutMs: Long): Boolean {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end && !stopping) {
            if (xray?.isAlive != true) return false
            try {
                Socket().use { it.connect(InetSocketAddress("127.0.0.1", port), 300) }
                return true
            } catch (_: Throwable) {
                Thread.sleep(200)
            }
        }
        return false
    }

    @Synchronized
    private fun shutdown(keepError: Boolean = false) {
        if (stopping && tun == null && xray == null) return
        stopping = true
        try {
            if (tun != null) TProxyService.TProxyStopService()
        } catch (_: Throwable) {
        }
        try {
            tun?.close()
        } catch (_: Throwable) {
        }
        tun = null
        xray?.let {
            it.destroy()
            try {
                if (!it.waitFor(2, java.util.concurrent.TimeUnit.SECONDS)) it.destroyForcibly()
            } catch (_: Throwable) {
            }
        }
        xray = null
        if (!keepError) VpnBridge.status = VpnBridge.Status.IDLE
        instance = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    // ---------- уведомление ----------

    private fun showForeground() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "VPN", NotificationManager.IMPORTANCE_LOW)
            )
        }
        val n = buildNotification("Подключаемся…")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }

    private fun updateNotification() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification("VPN включён"))
    }

    private fun buildNotification(text: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val stop = PendingIntent.getService(
            this, 1,
            Intent(this, BatonVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, CHANNEL) else Notification.Builder(this)
        return b.setSmallIcon(R.drawable.ic_stat_vpn)
            .setContentTitle("БатонVPN")
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(
                Notification.Action.Builder(
                    android.graphics.drawable.Icon.createWithResource(this, R.drawable.ic_stat_vpn),
                    "Отключить",
                    stop,
                ).build()
            )
            .build()
    }
}
