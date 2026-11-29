import 'dart:convert';

/// Один сервер, разобранный из ссылки vless://
class VlessServer {
  final String uuid;
  final String host;
  final int port;
  final String name;
  final Map<String, String> params;

  VlessServer({
    required this.uuid,
    required this.host,
    required this.port,
    required this.name,
    required this.params,
  });

  String get flow => params['flow'] ?? '';
  String get security => params['security'] ?? 'none';
  String get network => params['type'] ?? 'tcp';

  static VlessServer? tryParse(String link) {
    final s = link.trim();
    if (!s.toLowerCase().startsWith('vless://')) return null;
    final Uri uri;
    try {
      uri = Uri.parse(s);
    } catch (_) {
      return null;
    }
    if (uri.userInfo.isEmpty || uri.host.isEmpty) return null;
    final name = uri.fragment.isEmpty
        ? uri.host
        : Uri.decodeComponent(uri.fragment);
    return VlessServer(
      uuid: Uri.decodeComponent(uri.userInfo),
      host: uri.host,
      port: uri.hasPort ? uri.port : 443,
      name: name,
      params: uri.queryParameters,
    );
  }
}

/// Достаёт все vless-ссылки из текста: из одной ссылки, списка
/// или ответа подписки (обычно это base64 со ссылками по строкам).
List<VlessServer> parseServers(String text) {
  var body = text.trim();
  if (!body.contains('://')) {
    try {
      final cleaned = body.replaceAll(RegExp(r'\s'), '');
      body = utf8.decode(base64.decode(base64.normalize(cleaned)));
    } catch (_) {
      // не base64, разбираем как есть
    }
  }
  return body
      .split(RegExp(r'[\r\n\s]+'))
      .map(VlessServer.tryParse)
      .whereType<VlessServer>()
      .toList();
}

bool looksLikeSubscriptionUrl(String text) {
  final t = text.trim().toLowerCase();
  return (t.startsWith('https://') || t.startsWith('http://')) &&
      !t.contains('\n');
}
