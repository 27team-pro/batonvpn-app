package com.batonvpn.app

/**
 * Мост к hev-socks5-tunnel (tun2socks): читает пакеты из виртуального
 * интерфейса VPN и передаёт их в локальный SOCKS-порт Xray.
 *
 * Имя пакета и класса зашиты в нативную библиотеку при сборке
 * (-DPKGNAME=com/batonvpn/app -DCLSNAME=TProxyService, см. jni/Application.mk),
 * поэтому переименовывать этот класс нельзя.
 */
class TProxyService {
    companion object {
        init {
            System.loadLibrary("hev-socks5-tunnel")
        }

        @JvmStatic
        external fun TProxyStartService(configPath: String, fd: Int)

        @JvmStatic
        external fun TProxyStopService()

        @JvmStatic
        external fun TProxyGetStats(): LongArray?
    }
}
