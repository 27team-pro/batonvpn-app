import 'dart:convert';

import 'package:batonvpn/core/vless.dart';
import 'package:batonvpn/core/xray_config.dart';
import 'package:flutter_test/flutter_test.dart';

const link =
    'vless://11111111-2222-3333-4444-555555555555@203.0.113.10:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.example.com&fp=chrome&pbk=PUBKEY&sid=8b5c&type=tcp#BatonVPN-Amsterdam';

void main() {
  test('разбирает vless-ссылку', () {
    final s = VlessServer.tryParse(link)!;
    expect(s.uuid, '11111111-2222-3333-4444-555555555555');
    expect(s.host, '203.0.113.10');
    expect(s.port, 443);
    expect(s.name, 'BatonVPN-Amsterdam');
    expect(s.flow, 'xtls-rprx-vision');
    expect(s.params['pbk'], 'PUBKEY');
  });

  test('разбирает подписку в base64', () {
    final sub = base64.encode(utf8.encode('$link\n$link'));
    expect(parseServers(sub).length, 2);
    expect(parseServers('мусор'), isEmpty);
  });

  test('собирает конфиг Xray с Reality', () {
    final cfg = jsonDecode(buildXrayConfig(VlessServer.tryParse(link)!));
    final out = cfg['outbounds'][0];
    expect(out['protocol'], 'vless');
    expect(out['settings']['vnext'][0]['users'][0]['flow'], 'xtls-rprx-vision');
    expect(out['streamSettings']['realitySettings']['publicKey'], 'PUBKEY');
    expect(out['streamSettings']['realitySettings']['serverName'], 'www.example.com');
    expect(cfg['inbounds'][1]['port'], httpPort);
  });

  test('российские сайты идут напрямую, остальное через сервер', () {
    final cfg = jsonDecode(buildXrayConfig(VlessServer.tryParse(link)!));
    final rules = cfg['routing']['rules'] as List;
    final direct = rules.where((r) => r['outboundTag'] == 'direct').toList();
    expect(direct.any((r) => (r['domain'] as List?)?.contains('geosite:category-ru') ?? false), isTrue);
    expect(direct.any((r) => (r['ip'] as List?)?.contains('geoip:ru') ?? false), isTrue);
    expect(direct.any((r) => (r['domain'] as List?)?.contains('domain:playerok.com') ?? false), isTrue);
    // ChatGPT всегда через сервер, и это правило стоит раньше прямых.
    final gpt = rules.indexWhere((r) => (r['domain'] as List?)?.contains('domain:chatgpt.com') ?? false);
    expect(rules[gpt]['outboundTag'], 'proxy');
    expect(gpt, lessThan(rules.indexOf(direct[1])));
    // Сайты на российских IP тоже напрямую, даже без домена в списке.
    expect(cfg['routing']['domainStrategy'], 'IPIfNonMatch');
    expect(cfg['outbounds'][0]['tag'], 'proxy');

    final all = jsonDecode(buildXrayConfig(VlessServer.tryParse(link)!, splitRu: false));
    expect((all['routing']['rules'] as List).length, 1);
  });
}
