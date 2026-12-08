import 'dart:async';
import 'dart:io';

import 'vless.dart';

/// Пинг сервера: время открытия TCP-соединения с его портом (обычно 443).
/// ICMP на Mac и Windows без прав администратора не отправить, а время
/// TCP-рукопожатия почти совпадает с пингом и заодно показывает, что
/// порт VPN открыт. Делаем несколько замеров и берём лучший: первый
/// часто дольше из-за DNS и прогрева сети.
/// Возвращает миллисекунды или null, если сервер не ответил.
Future<int?> tcpPing(
  String host,
  int port, {
  int tries = 3,
  Duration timeout = const Duration(seconds: 3),
}) async {
  int? best;
  for (var i = 0; i < tries; i++) {
    final sw = Stopwatch()..start();
    try {
      final s = await Socket.connect(host, port, timeout: timeout);
      sw.stop();
      s.destroy();
      final ms = sw.elapsedMilliseconds;
      if (best == null || ms < best) best = ms;
    } catch (_) {
      // Сервер не ответил: если все попытки так, он недоступен.
    }
  }
  return best;
}

/// Ключ для кеша замеров: у одного сервера бывает несколько ключей
/// (TCP и запасной XHTTP) на одном адресе, мерить их дважды незачем.
String pingKey(VlessServer s) => '${s.host}:${s.port}';

/// Пингует все серверы параллельно. В ответе по ключу [pingKey]:
/// миллисекунды или null (недоступен).
Future<Map<String, int?>> pingAll(Iterable<VlessServer> servers) async {
  final keys = {for (final s in servers) pingKey(s): s};
  final results = await Future.wait(
    keys.values.map((s) => tcpPing(s.host, s.port)),
  );
  return {for (final (i, k) in keys.keys.indexed) k: results[i]};
}

/// Индекс самого быстрого сервера из [servers] по замерам [pings].
/// null, если ни один не ответил или замеров ещё нет.
int? fastestIndex(List<VlessServer> servers, Map<String, int?> pings) {
  int? best;
  int? bestMs;
  for (var i = 0; i < servers.length; i++) {
    final ms = pings[pingKey(servers[i])];
    if (ms == null) continue;
    if (bestMs == null || ms < bestMs) {
      best = i;
      bestMs = ms;
    }
  }
  return best;
}
