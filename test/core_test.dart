import 'dart:convert';

import 'package:batonvpn/core/vless.dart';
import 'package:batonvpn/core/xray_config.dart';
import 'package:flutter_test/flutter_test.dart';

const link =
    'vless://11111111-2222-4443-86b3-577057d5d7bb@95.179.151.68:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=PUBKEY&sid=8b5c&type=tcp#BatonVPN-Amsterdam';

void main() {
  test('разбирает vless-ссылку', () {
    final s = VlessServer.tryParse(link)!;
    expect(s.uuid, '11111111-2222-4443-86b3-577057d5d7bb');
    expect(s.host, '95.179.151.68');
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
    expect(out['streamSettings']['realitySettings']['serverName'], 'www.microsoft.com');
    expect(cfg['inbounds'][1]['port'], httpPort);
  });
}
