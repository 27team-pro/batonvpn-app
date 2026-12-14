import 'dart:async';

/// Пока VPN подключён, раз в несколько секунд проверяет, что системный прокси
/// всё ещё наш. Его могут сбросить другая программа или второй запуск
/// приложения, и тогда браузер идёт мимо VPN, а здесь написано «подключено».
class ProxyGuard {
  ProxyGuard({
    required this.isIntact,
    required this.restore,
    this.period = const Duration(seconds: 3),
  });

  final Future<bool> Function() isIntact;
  final Future<void> Function() restore;
  final Duration period;

  Timer? _timer;
  Future<void>? _check;

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(period, (_) {
      // Прошлая проверка ещё идёт — вторую не запускаем.
      _check ??= _run().whenComplete(() => _check = null);
    });
  }

  /// Останавливает проверки и дожидается начатой. После этого прокси можно
  /// выключать: обратно его никто не включит.
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _check;
  }

  Future<void> _run() async {
    try {
      if (await isIntact()) return;
      // Пока проверяли, VPN могли отключить.
      if (_timer == null) return;
      await restore();
    } catch (_) {
      // Не вышло — попробуем в следующий раз.
    }
  }
}
