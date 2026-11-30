import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'system_proxy.dart';
import 'vless.dart';
import 'xray_config.dart';

enum VpnState { disconnected, connecting, connected, error }

/// Запускает Xray рядом с приложением и включает системный прокси.
class VpnEngine {
  Process? _proc;
  final _log = StringBuffer();
  String get log => _log.toString();

  /// Где лежит xray: в Windows рядом с .exe, в Mac внутри .app/Contents/Resources.
  static File? findXray() {
    final exeDir = File(Platform.resolvedExecutable).parent;
    final candidates = <String>[
      if (Platform.isWindows) '${exeDir.path}\\core\\xray.exe',
      if (Platform.isWindows) '${exeDir.path}\\xray.exe',
      if (Platform.isMacOS) '${exeDir.parent.path}/Resources/xray/xray',
      if (Platform.isMacOS) '${exeDir.parent.path}/Resources/xray',
      '${exeDir.path}/xray',
    ];
    for (final c in candidates) {
      final f = File(c);
      if (f.existsSync() && f.statSync().type == FileSystemEntityType.file) {
        return f;
      }
    }
    return null;
  }

  Future<void> start(VlessServer server) async {
    await stop();
    final xray = findXray();
    if (xray == null) {
      throw Exception('Не найден движок Xray внутри приложения.');
    }
    final dir = await getApplicationSupportDirectory();
    final cfg = File('${dir.path}${Platform.pathSeparator}config.json');
    await cfg.writeAsString(buildXrayConfig(server));

    if (!Platform.isWindows) {
      await Process.run('chmod', ['+x', xray.path]);
    }
    _log.clear();
    final proc = await Process.start(
      xray.path,
      ['run', '-c', cfg.path],
      workingDirectory: xray.parent.path,
      environment: {'XRAY_LOCATION_ASSET': xray.parent.path},
    );
    _proc = proc;
    proc.stdout.transform(utf8.decoder).listen(_log.write);
    proc.stderr.transform(utf8.decoder).listen(_log.write);

    // Даём ядру подняться и проверяем, что порт открылся.
    final ok = await _waitPort(httpPort, const Duration(seconds: 5));
    if (!ok) {
      await stop();
      throw Exception('Xray не запустился.\n$log');
    }
    await SystemProxy.enable();
  }

  Future<void> stop() async {
    final p = _proc;
    _proc = null;
    if (p != null) {
      p.kill();
      await p.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          p.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    }
    await SystemProxy.disable();
  }

  bool get isRunning => _proc != null;

  Future<bool> _waitPort(int port, Duration timeout) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      try {
        final s = await Socket.connect(
          '127.0.0.1',
          port,
          timeout: const Duration(milliseconds: 300),
        );
        s.destroy();
        return true;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 200));
      }
    }
    return false;
  }

  /// Узнаёт внешний IP через туннель: так видно, что VPN работает.
  static Future<String?> checkIp({bool viaProxy = true}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    if (viaProxy) client.findProxy = (_) => 'PROXY 127.0.0.1:$httpPort';
    try {
      final req = await client.getUrl(Uri.parse('https://api.ipify.org'));
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await res.transform(utf8.decoder).join();
      return body.trim();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Скачивает подписку (список серверов) по ссылке.
  static Future<String> fetchSubscription(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = 'BatonVPN/1.0';
    try {
      final req = await client.getUrl(Uri.parse(url.trim()));
      final res = await req.close();
      if (res.statusCode != 200) {
        throw Exception('Сервер подписки ответил ${res.statusCode}');
      }
      return await res.transform(utf8.decoder).join();
    } finally {
      client.close(force: true);
    }
  }
}
