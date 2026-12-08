import 'dart:io';

import 'package:batonvpn/core/ping.dart';
import 'package:batonvpn/core/vless.dart';
import 'package:flutter_test/flutter_test.dart';

VlessServer _s(String host, int port) => VlessServer(
  uuid: 'u',
  host: host,
  port: port,
  name: host,
  params: const {},
);

void main() {
  test('пинг открытого порта — число, закрытого — null', () async {
    final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((c) => c.destroy());
    final open = await tcpPing('127.0.0.1', srv.port);
    final port = srv.port;
    await srv.close();
    final closed = await tcpPing(
      '127.0.0.1',
      port,
      timeout: const Duration(milliseconds: 300),
    );
    expect(open, isNotNull);
    expect(closed, isNull);
  });

  test('самый быстрый пропускает недоступные и незамеренные', () {
    final list = [_s('a', 443), _s('b', 443), _s('c', 443), _s('d', 443)];
    final pings = {'a:443': 120, 'b:443': null, 'c:443': 45};
    expect(fastestIndex(list, pings), 2);
    expect(fastestIndex(list, {'b:443': null}), isNull);
  });

  test('TCP и XHTTP на одном адресе меряются один раз', () async {
    final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((c) => c.destroy());
    final res = await pingAll([
      _s('127.0.0.1', srv.port),
      _s('127.0.0.1', srv.port),
    ]);
    await srv.close();
    expect(res.length, 1);
  });
}
