import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'android_vpn.dart';
import 'system_proxy.dart';
import 'vless.dart';
import 'xray_config.dart';

enum VpnState { disconnected, connecting, connected, error }

/// Запускает Xray рядом с приложением и включает системный прокси.
/// На Android вместо этого поднимается служба VPN (см. android_vpn.dart).
class VpnEngine {
  Process? _proc;
  bool _androidOn = false;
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

  /// Запуски и остановки идут строго по очереди: иначе два Xray могут
  /// подняться одновременно, и один останется без присмотра.
  Future<void> _queue = Future.value();
  Future<T> _serial<T>(Future<T> Function() f) {
    final r = _queue.then((_) => f());
    _queue = r.then((_) {}, onError: (_) {});
    return r;
  }

  Future<void> start(VlessServer server) => _serial(() => _start(server));

  Future<void> stop() => _serial(_stop);

  /// Режим «Всё через VPN»: российские сайты тоже идут через сервер.
  static bool allThroughVpn = false;

  /// Последняя известная страна пользователя (код вида RU, UA).
  static String? _country;

  /// Российские сайты пускаем напрямую только из России. Из других стран
  /// (например, из Украины, где они заблокированы) напрямую они не
  /// откроются, поэтому там всё идёт через VPN.
  /// Страну узнаём у Cloudflare через свой домен; системный прокси к этому
  /// моменту уже выключен, так что видна настоящая страна.
  static Future<bool> _inRussia() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3)
      ..findProxy = (_) => 'DIRECT';
    try {
      final req = await client
          .getUrl(Uri.parse('https://batonvpn.com/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 3));
      final res = await req.close().timeout(const Duration(seconds: 3));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 3));
      final m = RegExp(r'^loc=([A-Z]{2})$', multiLine: true).firstMatch(body);
      if (m != null) _country = m.group(1);
    } catch (_) {
      // Нет ответа — оставляем прошлую страну.
    } finally {
      client.close(force: true);
    }
    // Не знаем страну — ведём себя как раньше (РФ напрямую).
    return _country == null || _country == 'RU';
  }

  Future<void> _startAndroid(VlessServer server) async {
    await AndroidVpn.stop();
    final cfg = buildXrayConfig(
      server,
      splitRu: !allThroughVpn && await _inRussia(),
      debug: batonDebug,
    );
    if (!await AndroidVpn.prepare()) {
      throw Exception('Нужно разрешение на VPN. Нажмите «ОК» в окне Android.');
    }
    await AndroidVpn.start(cfg);
    _androidOn = true;
  }

  Future<void> _start(VlessServer server) async {
    await _stop();
    if (Platform.isAndroid) return _startAndroid(server);
    final xray = findXray();
    if (xray == null) {
      throw Exception('Не найден движок Xray внутри приложения.');
    }
    // Если приложение в прошлый раз упало, его Xray мог остаться работать
    // со старым ключом и занять порты. Тогда новый Xray не стартует,
    // а трафик идёт через старый — и VPN «подключён», но не работает.
    await _killStray(xray);
    final dir = await getApplicationSupportDirectory();
    final cfg = File('${dir.path}${Platform.pathSeparator}config.json');
    await cfg.writeAsString(
      buildXrayConfig(server, splitRu: !allThroughVpn && await _inRussia()),
    );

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
    var exited = false;
    unawaited(proc.exitCode.then((_) => exited = true));
    proc.stdout.transform(utf8.decoder).listen(_log.write);
    proc.stderr.transform(utf8.decoder).listen(_log.write);

    // Даём ядру подняться и проверяем, что порт открылся именно им.
    final ok = await _waitPort(httpPort, const Duration(seconds: 5));
    await Future.delayed(const Duration(milliseconds: 150));
    if (!ok || exited) {
      await _stop();
      throw Exception('Xray не запустился.\n$log');
    }
    await SystemProxy.enable();
  }

  /// Останавливает Xray из этого же приложения, оставшийся от прошлого запуска.
  static Future<void> _killStray(File xray) async {
    try {
      if (Platform.isWindows) {
        final path = xray.path.replaceAll("'", "''");
        await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          "Get-Process xray -ErrorAction SilentlyContinue | "
              "Where-Object { \$_.Path -eq '$path' } | Stop-Process -Force",
        ]);
      } else {
        final r = await Process.run('pkill', ['-f', '${xray.path} run']);
        // Нашли и остановили: даём системе освободить порты.
        if (r.exitCode == 0) {
          await Future.delayed(const Duration(milliseconds: 400));
        }
      }
    } catch (_) {}
  }

  Future<void> _stop() async {
    if (Platform.isAndroid) {
      _androidOn = false;
      await AndroidVpn.stop();
      return;
    }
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

  bool get isRunning => Platform.isAndroid ? _androidOn : _proc != null;

  /// Android: служба VPN могла остаться от прошлого запуска приложения.
  /// Если она работает, подключаемся к ней, а не запускаем заново.
  Future<bool> adoptRunning() async {
    if (!Platform.isAndroid) return false;
    _androidOn = await AndroidVpn.isRunning();
    return _androidOn;
  }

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

  /// Куда спрашивать внешний IP: если один сервис недоступен, пробуем другой.
  static const _ipServices = [
    'https://api.ipify.org',
    'https://1.1.1.1/cdn-cgi/trace',
    'https://icanhazip.com',
  ];

  /// Узнаёт внешний IP через туннель: так видно, что VPN работает.
  /// [attempt] выбирает сервис по кругу, чтобы повторы шли через разные.
  static Future<String?> checkIp({
    bool viaProxy = true,
    int attempt = 0,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    if (viaProxy) client.findProxy = (_) => 'PROXY 127.0.0.1:$httpPort';
    final url = _ipServices[attempt % _ipServices.length];
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(const Duration(seconds: 8));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return null;
      // Cloudflare отвечает строками вида «ip=1.2.3.4».
      final m = RegExp(r'^ip=(.+)$', multiLine: true).firstMatch(body);
      final ip = (m?.group(1) ?? body).trim();
      return ip.isEmpty || ip.length > 45 ? null : ip;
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
