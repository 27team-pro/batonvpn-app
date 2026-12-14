import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'proxy_guard.dart';
import 'xray_config.dart';

/// Включает и выключает системный прокси, чтобы браузер и программы
/// шли через локальный Xray.
class SystemProxy {
  static Future<void> enable() async {
    if (Platform.isMacOS) {
      await _mac(true);
    } else if (Platform.isWindows) {
      await _win(true);
      _startGuard();
    }
  }

  static Future<void> disable() async {
    if (Platform.isMacOS) {
      await _mac(false);
    } else if (Platform.isWindows) {
      // Сначала сторож: иначе начатая им запись включит прокси обратно.
      await _guard?.stop();
      _guard = null;
      await _win(false);
    }
  }

  // ---------- macOS ----------

  static Future<List<String>> _macServices() async {
    final r = await Process.run('/usr/sbin/networksetup', [
      '-listallnetworkservices',
    ]);
    return (r.stdout as String)
        .split('\n')
        .skip(1) // первая строка: пояснение
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('*'))
        .toList();
  }

  static List<List<String>> _macCommands(String svc, bool on) {
    if (on) {
      return [
        ['-setwebproxy', svc, '127.0.0.1', '$httpPort'],
        ['-setsecurewebproxy', svc, '127.0.0.1', '$httpPort'],
        ['-setsocksfirewallproxy', svc, '127.0.0.1', '$socksPort'],
        [
          '-setproxybypassdomains',
          svc,
          'localhost',
          '127.0.0.1',
          '*.local',
          '192.168.0.0/16',
          '10.0.0.0/8',
        ],
      ];
    }
    return [
      ['-setwebproxystate', svc, 'off'],
      ['-setsecurewebproxystate', svc, 'off'],
      ['-setsocksfirewallproxystate', svc, 'off'],
    ];
  }

  static Future<void> _mac(bool on) async {
    final services = await _macServices();
    final all = <List<String>>[
      for (final s in services) ..._macCommands(s, on),
    ];
    var failed = false;
    for (final args in all) {
      final r = await Process.run('/usr/sbin/networksetup', args);
      if (r.exitCode != 0) {
        failed = true;
        break;
      }
    }
    if (!failed) return;
    // Если macOS не дала поменять настройки, просим пароль один раз.
    String q(String a) => "'${a.replaceAll("'", "'\\''")}'";
    final script = all
        .map((a) => '/usr/sbin/networksetup ${a.map(q).join(' ')}')
        .join(' ; ');
    final escaped = script.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
    await Process.run('/usr/bin/osascript', [
      '-e',
      'do shell script "$escaped" with administrator privileges',
    ]);
  }

  // ---------- Windows ----------

  static const _key =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';

  static ProxyGuard? _guard;

  /// Пока VPN включён, возвращаем системный прокси, если его сбросила
  /// другая программа (другой VPN, антивирус, «антизапрет») или повторный
  /// запуск BatonVPN: иначе браузер тихо уходит в обход.
  static void _startGuard() {
    _guard?.stop();
    _guard = ProxyGuard(
      period: const Duration(seconds: 10),
      isIntact: isIntactOnWindows,
      restore: () => _win(true),
    )..start();
  }

  /// Стоит ли в Windows всё ещё наш прокси. Не смогли узнать — считаем, что
  /// да: лучше ничего не трогать.
  static Future<bool> isIntactOnWindows() async {
    final r = await Process.run(
      'reg',
      ['query', _key],
      // В других значениях ключа бывает что угодно, а нам нужны только
      // латинские строки: latin1 читает любые байты без ошибок.
      stdoutEncoding: latin1,
    );
    return r.exitCode != 0 || winProxyIntact(r.stdout as String);
  }

  /// Разбирает ответ `reg query`: прокси включён и ведёт на наш Xray.
  static bool winProxyIntact(String reg) =>
      RegExp(
        r'^\s*ProxyEnable\s+REG_DWORD\s+0x1\s*$',
        multiLine: true,
      ).hasMatch(reg) &&
      RegExp(
        '^\\s*ProxyServer\\s+REG_SZ\\s+127\\.0\\.0\\.1:$httpPort\\s*\$',
        multiLine: true,
      ).hasMatch(reg);

  static Future<void> _win(bool on) async {
    if (on) {
      await Process.run('reg', [
        'add', _key, '/v', 'ProxyServer', '/t', 'REG_SZ', //
        '/d', '127.0.0.1:$httpPort', '/f',
      ]);
      await Process.run('reg', [
        'add', _key, '/v', 'ProxyOverride', '/t', 'REG_SZ', //
        '/d', 'localhost;127.*;10.*;192.168.*;<local>', '/f',
      ]);
    }
    await Process.run('reg', [
      'add', _key, '/v', 'ProxyEnable', '/t', 'REG_DWORD', //
      '/d', on ? '1' : '0', '/f',
    ]);
    _winRefresh();
  }

  /// Сообщает Windows, что настройки прокси поменялись.
  static void _winRefresh() {
    try {
      final wininet = DynamicLibrary.open('wininet.dll');
      final setOption = wininet
          .lookupFunction<
            Int32 Function(IntPtr, Uint32, IntPtr, Uint32),
            int Function(int, int, int, int)
          >('InternetSetOptionW');
      const settingsChanged = 39;
      const refresh = 37;
      setOption(0, settingsChanged, 0, 0);
      setOption(0, refresh, 0, 0);
    } catch (_) {}
  }
}
