import 'dart:async';

import 'package:batonvpn/core/proxy_guard.dart';
import 'package:batonvpn/core/system_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

const tick = Duration(milliseconds: 10);
Future<void> wait() => Future.delayed(const Duration(milliseconds: 80));

void main() {
  test('возвращает прокси, если его сбросили', () async {
    var intact = false;
    var restored = 0;
    final g = ProxyGuard(
      period: tick,
      isIntact: () async => intact,
      restore: () async {
        restored++;
        intact = true;
      },
    )..start();
    await wait();
    await g.stop();
    expect(restored, 1);
  });

  test('не трогает прокси, пока он на месте', () async {
    var restored = 0;
    final g = ProxyGuard(
      period: tick,
      isIntact: () async => true,
      restore: () async => restored++,
    )..start();
    await wait();
    await g.stop();
    expect(restored, 0);
  });

  test('после stop не проверяет и не включает прокси', () async {
    var checks = 0;
    final g = ProxyGuard(
      period: tick,
      isIntact: () async {
        checks++;
        return true;
      },
      restore: () async {},
    )..start();
    await wait();
    await g.stop();
    final before = checks;
    await wait();
    expect(checks, before);
  });

  test('отключение во время проверки: прокси не включается обратно', () async {
    final answer = Completer<bool>();
    var restored = 0;
    final g = ProxyGuard(
      period: tick,
      isIntact: () => answer.future,
      restore: () async => restored++,
    )..start();
    await wait();
    var stopped = false;
    final stopping = g.stop().then((_) => stopped = true);
    await wait();
    expect(stopped, isFalse, reason: 'stop ждёт начатую проверку');
    answer.complete(false);
    await stopping;
    expect(restored, 0);
  });

  test('stop дожидается начатого включения прокси', () async {
    final done = Completer<void>();
    final g = ProxyGuard(
      period: tick,
      isIntact: () async => false,
      restore: () => done.future,
    )..start();
    await wait();
    var stopped = false;
    final stopping = g.stop().then((_) => stopped = true);
    await wait();
    expect(stopped, isFalse);
    done.complete();
    await stopping;
    expect(stopped, isTrue);
  });

  test('сбой проверки не останавливает сторожа', () async {
    var checks = 0;
    var restored = 0;
    final g = ProxyGuard(
      period: tick,
      isIntact: () async {
        if (checks++ == 0) throw Exception('reg не запустился');
        return false;
      },
      restore: () async => restored++,
    )..start();
    await wait();
    await g.stop();
    expect(restored, greaterThan(0));
  });

  group('разбор ответа reg query', () {
    String reg(String enable, String server) =>
        '\r\nHKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion'
        '\\Internet Settings\r\n'
        '    ProxyEnable    REG_DWORD    $enable\r\n'
        '    ProxyServer    REG_SZ    $server\r\n';

    test('наш включённый прокси', () {
      expect(SystemProxy.winProxyIntact(reg('0x1', '127.0.0.1:10809')), isTrue);
    });

    test('прокси выключен', () {
      expect(
        SystemProxy.winProxyIntact(reg('0x0', '127.0.0.1:10809')),
        isFalse,
      );
    });

    test('стоит чужой прокси', () {
      expect(SystemProxy.winProxyIntact(reg('0x1', '127.0.0.1:8080')), isFalse);
      expect(
        SystemProxy.winProxyIntact(reg('0x1', '127.0.0.1:108090')),
        isFalse,
      );
    });

    test('адрес прокси удалён', () {
      expect(
        SystemProxy.winProxyIntact('    ProxyEnable    REG_DWORD    0x1\r\n'),
        isFalse,
      );
    });
  });
}
