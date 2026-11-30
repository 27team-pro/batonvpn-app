import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vless.dart';

/// Адрес бэкенда БатонVPN. Можно переопределить при сборке:
/// flutter build macos --dart-define=BATON_API=https://api.example.com
const apiBase = String.fromEnvironment(
  'BATON_API',
  defaultValue: 'http://95.179.151.68:8080',
);

class ServerInfo {
  final String id;
  final String name;
  final String country;
  final VlessServer? server;

  ServerInfo({
    required this.id,
    required this.name,
    required this.country,
    this.server,
  });

  String get flag {
    if (country.length != 2) return '🌐';
    final c = country.toUpperCase().codeUnits;
    return String.fromCharCodes([0x1F1E6 + c[0] - 65, 0x1F1E6 + c[1] - 65]);
  }
}

class Account {
  final String token;
  final bool active;
  final bool trial;
  final DateTime expiresAt;
  final String payUrl;
  final String supportUrl;
  final List<ServerInfo> servers;
  final Map<String, dynamic> raw;

  Account(this.raw)
    : token = raw['token'] as String,
      active = raw['active'] == true,
      trial = raw['trial'] == true,
      expiresAt = DateTime.parse(raw['expires_at'] as String).toLocal(),
      payUrl = (raw['pay_url'] ?? '') as String,
      supportUrl = (raw['support_url'] ?? '') as String,
      servers = [
        for (final s in (raw['servers'] as List? ?? const []))
          ServerInfo(
            id: '${s['id']}',
            name: '${s['name']}',
            country: '${s['country'] ?? ''}',
            server: VlessServer.tryParse('${s['link'] ?? ''}'),
          ),
      ];

  bool get isActiveNow => active && expiresAt.isAfter(DateTime.now());

  /// «Бесплатно до 28.02.2027» / «осталось 2 дн.» / «Подписка до 29.12.2026»
  String get periodText {
    final left = expiresAt.difference(DateTime.now());
    if (left.isNegative) return 'Подписка закончилась';
    if (trial) {
      if (left.inHours < 24) {
        return 'Пробный период: осталось ${left.inHours} ч';
      }
    }
    String two(int n) => n.toString().padLeft(2, '0');
    final date = '${two(expiresAt.day)}.${two(expiresAt.month)}.${expiresAt.year}';
    if (trial) {
      if (left.inDays > 14) return 'Бесплатно до $date';
      return 'Пробный период: осталось ${(left.inHours / 24).round()} дн.';
    }
    return 'Подписка до $date';
  }
}

class AccountApi {
  static const _kToken = 'account_token';
  static const _kCache = 'account_cache';

  static Future<Account?> cached() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kCache);
    if (raw == null) return null;
    try {
      return Account(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Future<String?> token() async =>
      (await SharedPreferences.getInstance()).getString(_kToken);

  static Future<void> _store(Map<String, dynamic> data) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kToken, data['token'] as String);
    await prefs.setString(_kCache, jsonEncode(data));
  }

  /// Первый запуск: создаёт аккаунт с пробным периодом.
  /// На одном компьютере пробный период выдаётся один раз.
  static Future<Account> register() async {
    final data = await _call(
      'POST',
      '/api/v1/register',
      body: {
        'device_id': await deviceId(),
        'platform': Platform.operatingSystem,
      },
    );
    await _store(data);
    return Account(data);
  }

  /// Обновляет срок подписки и список серверов.
  static Future<Account?> refresh() async {
    final t = await token();
    if (t == null) return null;
    final data = await _call('GET', '/api/v1/me', token: t);
    await _store(data);
    return Account(data);
  }

  static Future<Map<String, dynamic>> _call(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = 'BatonVPN/1.0 (${Platform.operatingSystem})';
    // Запросы к своему бэкенду идут напрямую, мимо системного прокси.
    client.findProxy = (_) => 'DIRECT';
    try {
      final req = await client.openUrl(method, Uri.parse('$apiBase$path'));
      if (token != null) req.headers.set('Authorization', 'Bearer $token');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close().timeout(const Duration(seconds: 15));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        throw ApiException(res.statusCode, text);
      }
      return jsonDecode(text) as Map<String, dynamic>;
    } on SocketException {
      throw ApiException(0, 'Нет связи с сервером БатонVPN');
    } finally {
      client.close(force: true);
    }
  }

  /// Стабильный идентификатор компьютера (в виде хеша, без личных данных).
  static Future<String> deviceId() async {
    String raw = '';
    try {
      if (Platform.isMacOS) {
        final r = await Process.run('/usr/sbin/ioreg', [
          '-rd1',
          '-c',
          'IOPlatformExpertDevice',
        ]);
        final m = RegExp(r'"IOPlatformUUID" = "([^"]+)"')
            .firstMatch(r.stdout as String);
        raw = m?.group(1) ?? '';
      } else if (Platform.isWindows) {
        final r = await Process.run('reg', [
          'query',
          r'HKLM\SOFTWARE\Microsoft\Cryptography',
          '/v',
          'MachineGuid',
        ]);
        final m = RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)')
            .firstMatch(r.stdout as String);
        raw = m?.group(1) ?? '';
      }
    } catch (_) {}
    if (raw.isEmpty) {
      final prefs = await SharedPreferences.getInstance();
      raw =
          prefs.getString('device_fallback') ??
          DateTime.now().microsecondsSinceEpoch.toString() +
              Platform.localHostname;
      await prefs.setString('device_fallback', raw);
    }
    return sha256
        .convert(utf8.encode('batonvpn:${Platform.operatingSystem}:$raw'))
        .toString();
  }
}

class ApiException implements Exception {
  final int code;
  final String message;
  ApiException(this.code, this.message);
  @override
  String toString() => code == 0 ? message : 'Ошибка сервера ($code)';
}
