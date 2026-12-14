import 'package:flutter/services.dart';

/// Android: VPN работает в службе VpnService (Kotlin), а здесь только
/// команды ей. Xray и tun2socks запускает служба.
class AndroidVpn {
  static const _ch = MethodChannel('baton/vpn');

  /// Просит у Android разрешение на VPN (окно «Разрешить?», один раз).
  /// false — пользователь отказал.
  static Future<bool> prepare() async =>
      await _ch.invokeMethod<bool>('prepare') ?? false;

  /// Запускает службу с готовым конфигом Xray и ждёт, пока туннель поднимется.
  static Future<void> start(String config) async {
    try {
      await _ch.invokeMethod<void>('start', {'config': config});
    } on PlatformException catch (e) {
      throw Exception(e.message ?? 'VPN не запустился.');
    }
  }

  static Future<void> stop() async {
    try {
      await _ch.invokeMethod<void>('stop');
    } on PlatformException {
      // Службы уже нет — значит, и останавливать нечего.
    }
  }

  /// Работает ли туннель прямо сейчас (служба могла упасть или остаться
  /// от прошлого запуска приложения).
  static Future<bool> isRunning() async {
    try {
      final m = await _ch.invokeMethod<Map>('status');
      return m?['running'] == true;
    } on PlatformException {
      return false;
    }
  }

  static Future<String> log() async {
    try {
      return await _ch.invokeMethod<String>('log') ?? '';
    } on PlatformException {
      return '';
    }
  }

  /// Стабильный идентификатор телефона (ANDROID_ID).
  static Future<String?> deviceId() async {
    try {
      return await _ch.invokeMethod<String>('deviceId');
    } on PlatformException {
      return null;
    }
  }
}
