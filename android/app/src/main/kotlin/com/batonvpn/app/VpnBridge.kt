package com.batonvpn.app

/** Общее состояние между окном приложения и службой VPN. */
object VpnBridge {
    enum class Status { IDLE, STARTING, RUNNING, ERROR }

    @Volatile var status = Status.IDLE
    @Volatile var error: String = ""
    private val logBuf = StringBuilder()

    @Synchronized fun log(line: String) {
        logBuf.append(line).append('\n')
        if (logBuf.length > 8000) logBuf.delete(0, logBuf.length - 6000)
    }

    @Synchronized fun logText(): String = logBuf.toString()

    @Synchronized fun clearLog() = logBuf.setLength(0)
}
