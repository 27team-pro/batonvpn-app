import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:url_launcher/url_launcher.dart';

import 'core/account.dart';
import 'core/system_proxy.dart';
import 'core/vless.dart';
import 'core/vpn_engine.dart';

const brandName = 'БатонVPN';
// Фирменные цвета: шоколад и крем, как на логотипе.
const brown = Color(0xFF69300C);
const brownLight = Color(0xFF8A4A1E);
const bg = Color(0xFFFCEEE0);
const card = Color(0xFFFFF8F1);
const muted = Color(0xFF9C7A62);
// Палитра сайта batonvpn.com
const peach = Color(0xFFE8B48C);
const peachLight = Color(0xFFF6CBA6);
const accent = Color(0xFFF3A977);
const dark = Color(0xFF3B1A08);
const panel = Color(0xFFFFF6EE);
const ok = Color(0xFF3BB273);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Если прошлый раз приложение закрыли без отключения, чистим прокси.
  await SystemProxy.disable();
  runApp(const BatonApp());
}

class BatonApp extends StatelessWidget {
  const BatonApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: brandName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.light,
        scaffoldBackgroundColor: bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: brown,
          primary: brown,
          surface: card,
          brightness: Brightness.light,
        ),
        textTheme: ThemeData.light().textTheme.apply(
          fontFamily: 'Onest',
          bodyColor: brown,
          displayColor: brown,
        ),
        snackBarTheme: const SnackBarThemeData(backgroundColor: brown),
        fontFamily: 'Onest',
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final engine = VpnEngine();
  VpnState state = VpnState.disconnected;
  List<VlessServer> servers = [];
  List<String> serverLabels = [];
  int selected = 0;
  Account? account;
  bool busyAccount = false;
  Timer? refresher;
  String? subscriptionUrl;
  String? ip;
  String? error;
  DateTime? connectedAt;
  Timer? ticker;
  late final AnimationController pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    // Только для скриншотов дизайна: --dart-define=BATON_DEMO_ON=true
    if (const bool.fromEnvironment('BATON_DEMO_ON')) {
      state = VpnState.connected;
      ip = '95.179.151.68';
      connectedAt = DateTime.now().subtract(const Duration(minutes: 12));
    }
    refresher = Timer.periodic(
      const Duration(minutes: 10),
      (_) => _refreshAccount(silent: true),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    engine.stop();
    ticker?.cancel();
    refresher?.cancel();
    pulse.dispose();
    super.dispose();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await engine.stop();
    return AppExitResponse.exit;
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final acc = await AccountApi.cached();
    if (acc != null) {
      _applyAccount(acc, prefs.getInt('selected') ?? 0);
      unawaited(_refreshAccount(silent: true));
      return;
    }
    // Ручной режим: ключ введён вручную в настройках.
    final raw = prefs.getString('servers') ?? '';
    subscriptionUrl = prefs.getString('subscription');
    setState(() {
      servers = parseServers(raw);
      serverLabels = servers.map((s) => s.name).toList();
      selected = (prefs.getInt('selected') ?? 0).clamp(
        0,
        servers.isEmpty ? 0 : servers.length - 1,
      );
    });
    if (subscriptionUrl != null) unawaited(_refreshSubscription(silent: true));
  }

  void _applyAccount(Account acc, [int? sel]) {
    final list = acc.servers.where((s) => s.server != null).toList();
    setState(() {
      account = acc;
      servers = list.map((s) => s.server!).toList();
      serverLabels = list.map((s) => '${s.flag}  ${s.name}').toList();
      selected = (sel ?? selected).clamp(
        0,
        servers.isEmpty ? 0 : servers.length - 1,
      );
    });
  }

  Future<void> _refreshAccount({bool silent = false}) async {
    if (account == null) return;
    try {
      final acc = await AccountApi.refresh();
      if (acc != null) _applyAccount(acc);
      // Подписка закончилась во время работы: отключаем.
      if (acc != null && !acc.isActiveNow && state == VpnState.connected) {
        await _disconnect();
      }
    } catch (e) {
      if (!silent) _toast('$e');
    }
  }

  /// Кнопка «Попробовать бесплатно»: создаём аккаунт и сразу подключаемся.
  Future<bool> _startTrial() async {
    setState(() => busyAccount = true);
    try {
      final acc = await AccountApi.register();
      _applyAccount(acc, 0);
      return true;
    } catch (e) {
      setState(() {
        state = VpnState.error;
        error = '$e';
      });
      return false;
    } finally {
      if (mounted) setState(() => busyAccount = false);
    }
  }

  Future<void> _openPay() async {
    final url = account?.payUrl ?? '';
    if (url.isEmpty) {
      _toast('Оплата скоро появится. Напишите нам, и мы продлим доступ.');
      return;
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Future<void> _disconnect() async {
    await engine.stop();
    ticker?.cancel();
    setState(() {
      state = VpnState.disconnected;
      ip = null;
      connectedAt = null;
    });
  }

  Future<void> _save(String raw) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('servers', raw);
    await prefs.setInt('selected', selected);
    if (subscriptionUrl != null) {
      await prefs.setString('subscription', subscriptionUrl!);
    } else {
      await prefs.remove('subscription');
    }
  }

  Future<void> _refreshSubscription({bool silent = false}) async {
    final url = subscriptionUrl;
    if (url == null) return;
    try {
      final body = await VpnEngine.fetchSubscription(url);
      final list = parseServers(body);
      if (list.isEmpty) throw Exception('В подписке нет серверов');
      setState(() {
        servers = list;
        serverLabels = list.map((s) => s.name).toList();
        if (selected >= list.length) selected = 0;
      });
      await _save(body);
    } catch (e) {
      if (!silent) _toast('Не удалось обновить подписку: $e');
    }
  }

  Future<void> _addKey(String text) async {
    text = text.trim();
    if (text.isEmpty) return;
    if (looksLikeSubscriptionUrl(text)) {
      subscriptionUrl = text;
      await _refreshSubscription();
      return;
    }
    final list = parseServers(text);
    if (list.isEmpty) {
      _toast('Это не похоже на ключ БатонVPN');
      return;
    }
    subscriptionUrl = null;
    setState(() {
      servers = list;
      serverLabels = list.map((s) => s.name).toList();
      selected = 0;
    });
    await _save(text);
    _toast('Ключ добавлен');
  }

  Future<void> _toggle() async {
    if (state == VpnState.connecting) return;
    if (state == VpnState.connected) {
      await _disconnect();
      return;
    }
    if (busyAccount) return;
    if (account == null && servers.isEmpty) {
      // Первый запуск: выдаём пробный период без регистрации.
      if (!await _startTrial()) return;
    } else if (account != null) {
      await _refreshAccount(silent: true);
      if (!account!.isActiveNow) {
        setState(() {
          state = VpnState.error;
          error = 'Подписка закончилась. Продлите её, чтобы подключиться.';
        });
        return;
      }
    }
    if (servers.isEmpty) {
      setState(() {
        state = VpnState.error;
        error = 'Нет доступных серверов. Попробуйте позже.';
      });
      return;
    }
    setState(() {
      state = VpnState.connecting;
      error = null;
    });
    pulse.repeat();
    try {
      await engine.start(servers[selected]);
      final myIp = await VpnEngine.checkIp();
      if (myIp == null) {
        throw Exception('Сервер не отвечает. Проверьте ключ и интернет.');
      }
      setState(() {
        state = VpnState.connected;
        ip = myIp;
        connectedAt = DateTime.now();
      });
      ticker = Timer.periodic(
        const Duration(seconds: 1),
        (_) => mounted ? setState(() {}) : null,
      );
    } catch (e) {
      await engine.stop();
      setState(() {
        state = VpnState.error;
        error = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      pulse.stop();
      pulse.reset();
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _openKeySheet() {
    final ctrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      backgroundColor: card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Ваш ключ доступа',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            const Text(
              'Вставьте ключ или ссылку на подписку, которую вы получили '
              'после оплаты.',
              style: TextStyle(color: muted),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: ctrl,
              minLines: 2,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'vless://…  или  https://…',
                filled: true,
                fillColor: bg,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () async {
                final data = await Clipboard.getData('text/plain');
                ctrl.text = data?.text ?? '';
              },
              icon: const Icon(Icons.content_paste),
              label: const Text('Вставить из буфера'),
            ),
            const SizedBox(height: 8),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: brown,
                foregroundColor: bg,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _addKey(ctrl.text);
              },
              child: const Text(
                'Сохранить',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String get _statusText => switch (state) {
    VpnState.disconnected => 'Не подключено',
    VpnState.connecting => 'Подключаемся…',
    VpnState.connected => 'Защищено',
    VpnState.error => 'Ошибка подключения',
  };

  String get _timer {
    final t = connectedAt;
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    final on = state == VpnState.connected;
    final connecting = state == VpnState.connecting;
    final subtitle = on
        ? 'Нажмите, чтобы отключить'
        : (error ??
              (account == null && servers.isEmpty
                  ? 'Нажмите, чтобы попробовать бесплатно'
                  : 'Нажмите, чтобы подключиться'));
    return Scaffold(
      backgroundColor: peach,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [peachLight, peach],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: [
                // Шапка: логотип и меню
                Container(
                  padding: const EdgeInsets.fromLTRB(18, 10, 8, 10),
                  decoration: BoxDecoration(
                    color: panel,
                    borderRadius: BorderRadius.circular(26),
                  ),
                  child: Row(
                    children: [
                      Image.asset('assets/logo_square.png', height: 40),
                      const Spacer(),
                      _menu(),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // Главная шоколадная карточка
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(32),
                    child: Container(
                      color: dark,
                      child: Stack(
                        children: [
                          const Positioned.fill(
                            child: CustomPaint(painter: _LoopPainter()),
                          ),
                          Center(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 16,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _StatusChip(on: on, connecting: connecting),
                                  const SizedBox(height: 26),
                                  _PowerButton(
                                    on: on,
                                    connecting: connecting,
                                    pulse: pulse,
                                    onTap: _toggle,
                                  ),
                                  const SizedBox(height: 26),
                                  Text(
                                    _statusText,
                                    style: const TextStyle(
                                      fontSize: 30,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.6,
                                      color: bg,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    subtitle,
                                    textAlign: TextAlign.center,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: state == VpnState.error
                                          ? accent
                                          : const Color(0xFFD9B79C),
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  AnimatedOpacity(
                                    duration: const Duration(milliseconds: 300),
                                    opacity: on ? 1 : 0,
                                    child: Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        _Stat(
                                          value: on ? _timer : '00:00:00',
                                          label: 'в сети',
                                        ),
                                        _Stat(
                                          value: ip ?? '—',
                                          label: 'ваш IP',
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                // Нижняя панель: сервер и подписка
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: panel,
                    borderRadius: BorderRadius.circular(26),
                  ),
                  child: Column(
                    children: [
                      _ServerCard(
                        labels: serverLabels,
                        trialHint: account == null && servers.isEmpty,
                        servers: servers,
                        selected: selected,
                        enabled:
                            state == VpnState.disconnected ||
                            state == VpnState.error,
                        onAdd: _toggle,
                        onSelect: (i) async {
                          setState(() => selected = i);
                          final prefs = await SharedPreferences.getInstance();
                          await prefs.setInt('selected', i);
                        },
                      ),
                      if (account != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                          decoration: BoxDecoration(
                            color: peachLight,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  account!.periodText,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: dark,
                                  ),
                                ),
                              ),
                              if (account!.trial || !account!.isActiveNow)
                                _PillButton(label: 'Купить', onTap: _openPay),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _menu() => PopupMenuButton<String>(
    tooltip: 'Меню',
    color: panel,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    onSelected: (v) {
      switch (v) {
        case 'refresh':
          _refreshAccount();
        case 'support':
          launchUrl(
            Uri.parse(account!.supportUrl),
            mode: LaunchMode.externalApplication,
          );
        case 'key':
          _openKeySheet();
      }
    },
    itemBuilder: (_) => [
      if (account != null)
        const PopupMenuItem(value: 'refresh', child: Text('Обновить подписку')),
      if ((account?.supportUrl ?? '').isNotEmpty)
        const PopupMenuItem(value: 'support', child: Text('Поддержка')),
      const PopupMenuItem(value: 'key', child: Text('Ввести ключ вручную')),
    ],
    child: Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: dark, width: 1.5),
      ),
      child: const Icon(Icons.more_horiz_rounded, color: dark),
    ),
  );
}

/// Волнистая линия-петля, как на сайте.
class _LoopPainter extends CustomPainter {
  const _LoopPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final p = Path()
      ..moveTo(-10, h * 0.10)
      ..cubicTo(w * 0.12, h * 0.02, w * 0.30, h * 0.10, w * 0.24, h * 0.03)
      ..cubicTo(w * 0.19, h * -0.03, w * 0.08, h * 0.05, w * 0.26, h * 0.06)
      ..cubicTo(w * 0.50, h * 0.07, w * 0.78, h * 0.0, w + 10, h * -0.02);
    canvas.drawPath(
      p,
      Paint()
        ..color = accent.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
    final p2 = Path()
      ..moveTo(-10, h * 0.92)
      ..cubicTo(w * 0.30, h * 0.80, w * 0.60, h * 1.02, w + 10, h * 0.84);
    canvas.drawPath(
      p2,
      Paint()
        ..color = accent.withValues(alpha: 0.18)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 14
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _StatusChip extends StatelessWidget {
  final bool on;
  final bool connecting;
  const _StatusChip({required this.on, required this.connecting});

  @override
  Widget build(BuildContext context) {
    final color = on ? ok : (connecting ? accent : const Color(0xFF9C7A62));
    final text = on
        ? 'Подключено'
        : (connecting ? 'Подключаемся' : 'Отключено');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(
              color: bg,
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String value;
  final String label;
  const _Stat({required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: const TextStyle(
              color: bg,
              fontWeight: FontWeight.w700,
              fontSize: 16,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          Text(
            label,
            style: const TextStyle(color: Color(0xFFD9B79C), fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _PillButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: dark,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
          child: Text(
            label,
            style: const TextStyle(
              color: bg,
              fontWeight: FontWeight.w700,
              fontSize: 14,
            ),
          ),
        ),
      ),
    );
  }
}

class _PowerButton extends StatelessWidget {
  final bool on;
  final bool connecting;
  final AnimationController pulse;
  final VoidCallback onTap;

  const _PowerButton({
    required this.on,
    required this.connecting,
    required this.pulse,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: pulse,
      builder: (context, _) {
        final t = pulse.value;
        return GestureDetector(
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: SizedBox(
              width: 220,
              height: 220,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // Мягкие кольца-свечение
                  for (final k in [1.0, 0.86])
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 400),
                      width: 220 * k,
                      height: 220 * k,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accent.withValues(
                          alpha: on
                              ? (k == 1 ? 0.12 : 0.22)
                              : (k == 1 ? 0.05 : 0.09),
                        ),
                      ),
                    ),
                  // Бегущая дуга во время подключения
                  if (connecting)
                    Transform.rotate(
                      angle: t * 6.283,
                      child: const SizedBox(
                        width: 196,
                        height: 196,
                        child: CircularProgressIndicator(
                          value: 0.28,
                          strokeWidth: 4,
                          strokeCap: StrokeCap.round,
                          color: accent,
                        ),
                      ),
                    ),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    width: 160,
                    height: 160,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: bg,
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(alpha: on ? 0.55 : 0.0),
                          blurRadius: 40,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: on
                        ? Padding(
                            padding: const EdgeInsets.all(8),
                            child: Image.asset('assets/bunny.png'),
                          )
                        : const Icon(
                            Icons.power_settings_new_rounded,
                            size: 68,
                            color: dark,
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ServerCard extends StatelessWidget {
  final List<VlessServer> servers;
  final List<String> labels;
  final bool trialHint;
  final int selected;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<int> onSelect;

  const _ServerCard({
    required this.servers,
    required this.labels,
    required this.trialHint,
    required this.selected,
    required this.enabled,
    required this.onAdd,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final has = servers.isNotEmpty;
    final name = has
        ? labels[selected]
        : (trialHint ? '3 дня бесплатно, без регистрации' : 'Нет серверов');
    final canPick = has && enabled && servers.length > 1;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: !has ? onAdd : (canPick ? () => _pick(context) : null),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: const BoxDecoration(
                  color: peachLight,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  has ? Icons.public : Icons.card_giftcard,
                  color: dark,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      has ? 'Сервер' : 'Попробуйте',
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: dark,
                      ),
                    ),
                  ],
                ),
              ),
              if (canPick)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: dark, width: 1.5),
                  ),
                  child: const Text(
                    'Сменить',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                      color: dark,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _pick(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          for (var i = 0; i < servers.length; i++)
            ListTile(
              leading: Icon(Icons.public, color: i == selected ? dark : muted),
              title: Text(
                labels[i],
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              trailing: i == selected
                  ? const Icon(Icons.check_circle, color: dark)
                  : null,
              onTap: () {
                Navigator.pop(ctx);
                onSelect(i);
              },
            ),
        ],
      ),
    );
  }
}
