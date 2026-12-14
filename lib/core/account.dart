import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'android_vpn.dart';
import 'vless.dart';

/// Адрес бэкенда БатонVPN. Можно переопределить при сборке:
/// flutter build macos --dart-define=BATON_API=https://api.example.com
const _apiOverride = String.fromEnvironment('BATON_API');

/// Куда ходит приложение за аккаунтом и ключами, по порядку.
/// Сначала https через batonvpn.com (Cloudflare проксирует на бэкенд),
/// если недоступно — напрямую на сервер. Так приложение получит ключи,
/// даже если в стране заблокирован один из адресов.
const apiBases = [
  if (_apiOverride != '') _apiOverride,
  'https://batonvpn.com',
  'http://95.179.151.68:8080',
];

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

  /// Номер аккаунта: его называют поддержке.
  final int? id;
  final DateTime? createdAt;

  /// Сколько устройств уже в аккаунте и сколько можно.
  final int? devices;
  final int maxDevices;
  final List<ServerInfo> servers;
  final Map<String, dynamic> raw;

  Account(this.raw)
    : token = raw['token'] as String,
      active = raw['active'] == true,
      trial = raw['trial'] == true,
      expiresAt = DateTime.parse(raw['expires_at'] as String).toLocal(),
      payUrl = (raw['pay_url'] ?? '') as String,
      supportUrl = (raw['support_url'] ?? '') as String,
      id = (raw['id'] as num?)?.toInt(),
      createdAt = DateTime.tryParse('${raw['created_at'] ?? ''}')?.toLocal(),
      devices = (raw['devices'] as num?)?.toInt(),
      maxDevices = (raw['max_devices'] as num?)?.toInt() ?? 3,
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

  static const _months = [
    'января',
    'февраля',
    'марта',
    'апреля',
    'мая',
    'июня',
    'июля',
    'августа',
    'сентября',
    'октября',
    'ноября',
    'декабря',
  ];

  /// «8 марта 2027»
  static String date(DateTime d) =>
      '${d.day} ${_months[d.month - 1]} ${d.year}';

  /// «до 28 февраля» / «осталось 2 дн.» / «доступ закончился»
  String get periodText {
    final left = expiresAt.difference(DateTime.now());
    if (left.isNegative || !active) return 'доступ закончился';
    if (left.inHours < 24) return 'осталось ${left.inHours} ч';
    if (left.inDays < 7) return 'осталось ${(left.inHours / 24).round()} дн.';
    final year = expiresAt.year == DateTime.now().year
        ? ''
        : ' ${expiresAt.year}';
    return 'до ${expiresAt.day} ${_months[expiresAt.month - 1]}$year';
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

  /// Первый запуск: создаёт аккаунт по бонусному коду.
  /// Без кода сервер вернёт только уже существующий аккаунт этого компьютера.
  static Future<Account> register([String code = '']) async {
    final data = await _call(
      'POST',
      '/api/v1/register',
      body: {
        'device_id': await deviceId(),
        'platform': Platform.operatingSystem,
        if (code.isNotEmpty) 'code': code,
      },
    );
    await _store(data);
    return Account(data);
  }

  /// Ввод нового кода в существующий аккаунт (продление).
  static Future<Account> redeem(String code) async {
    final t = await token();
    if (t == null) return register(code);
    try {
      final data = await _call(
        'POST',
        '/api/v1/redeem',
        token: t,
        body: {'code': code},
      );
      await _store(data);
      return Account(data);
    } on ApiException catch (e) {
      // Сервер не знает сохранённый токен (аккаунт удалён или база
      // пересоздана): забываем его и входим по коду как новый компьютер.
      if (e.code == 401 && e.error == 'unknown_token') {
        await forget();
        return register(code);
      }
      rethrow;
    }
  }

  /// Забывает сохранённый аккаунт (токен и кэш).
  static Future<void> forget() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);
    await prefs.remove(_kCache);
  }

  /// Обновляет срок подписки и список серверов.
  static Future<Account?> refresh() async {
    final t = await token();
    if (t == null) return null;
    try {
      final data = await _call('GET', '/api/v1/me', token: t);
      await _store(data);
      return Account(data);
    } on ApiException catch (e) {
      if (e.code == 401 && e.error == 'unknown_token') {
        await forget();
        return null;
      }
      rethrow;
    }
  }

  /// Одноразовый код, чтобы войти в этот же аккаунт на другом устройстве.
  /// Возвращает код и сколько минут он действует.
  static Future<(String, int)> loginCode() async {
    final t = await token();
    if (t == null) throw ApiException(0, 'Сначала нужен аккаунт');
    final data = await _call('POST', '/api/v1/login-code', token: t);
    return (data['code'] as String, (data['minutes'] as num?)?.toInt() ?? 30);
  }

  /// Индекс адреса из [apiBases], который ответил последним.
  static int _apiIndex = 0;

  static Future<Map<String, dynamic>> _call(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    ApiException? last;
    // Два круга по всем адресам: после сна или смены Wi-Fi сеть
    // поднимается не сразу, и первый запрос часто падает.
    for (var i = 0; i < apiBases.length * 2; i++) {
      if (i == apiBases.length) {
        await Future.delayed(const Duration(milliseconds: 1500));
      }
      final idx = (_apiIndex + i) % apiBases.length;
      try {
        final data = await _callOnce(
          apiBases[idx],
          method,
          path,
          body: body,
          token: token,
        );
        _apiIndex = idx;
        return data;
      } on ApiException catch (e) {
        // 4xx — ответ самого бэкенда (неверный токен и т. п.), другой адрес не поможет
        if (e.code >= 400 && e.code < 500) rethrow;
        last = e;
      }
    }
    throw last ?? ApiException(0, 'Нет связи с сервером БатонVPN');
  }

  static Future<Map<String, dynamic>> _callOnce(
    String base,
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = 'BatonVPN/1.0 (${Platform.operatingSystem})';
    // Запросы к своему бэкенду идут напрямую, мимо системного прокси.
    client.findProxy = (_) => 'DIRECT';
    try {
      final req = await client.openUrl(method, Uri.parse('$base$path'));
      if (token != null) req.headers.set('Authorization', 'Bearer $token');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close().timeout(const Duration(seconds: 15));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        // Ответ самого бэкенда всегда JSON с полем error. Всё остальное
        // (страница Cloudflare, прокси провайдера) — это «адрес не работает»,
        // тогда пробуем следующий.
        var fromBackend = false;
        try {
          final j = jsonDecode(text);
          fromBackend = j is Map && j.containsKey('error');
        } catch (_) {}
        throw ApiException(fromBackend ? res.statusCode : 0, text);
      }
      final data = jsonDecode(text);
      if (data is! Map<String, dynamic>)
        throw ApiException(502, 'bad response');
      return data;
    } on SocketException {
      throw ApiException(0, 'Нет связи с сервером БатонVPN');
    } on HandshakeException {
      throw ApiException(0, 'Нет связи с сервером БатонVPN');
    } on TimeoutException {
      throw ApiException(0, 'Нет связи с сервером БатонVPN');
    } on FormatException {
      throw ApiException(502, 'bad response');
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
      } else if (Platform.isAndroid) {
        raw = await AndroidVpn.deviceId() ?? '';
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

  /// Ответ сервера вида {"error": "code_invalid"}.
  String get error {
    try {
      return (jsonDecode(message) as Map)['error'] as String? ?? '';
    } catch (_) {
      return '';
    }
  }

  @override
  String toString() => switch (error) {
    'code_required' => 'Введите бонусный код',
    'code_invalid' => 'Такого кода нет. Проверьте, нет ли опечатки',
    'code_used' => 'Этот код уже использован',
    'bad_code' => 'Такого кода нет. Проверьте, нет ли опечатки',
    'code_expired' => 'Срок действия кода закончился',
    'device_limit' => 'В аккаунте уже максимум устройств',
    'unknown_token' => 'Аккаунт не найден. Введите код ещё раз',
    _ => code == 0 ? message : 'Ошибка сервера ($code)',
  };
}
