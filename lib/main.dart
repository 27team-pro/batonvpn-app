import 'dart:async';
import 'dart:ui' as ui;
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
// Палитра: мягкий сиреневый фон, белые карточки, один акцентный цвет.
const lilac = Color(0xFFEDE6FF); // фон сверху
const blush = Color(0xFFFFF1EA); // фон снизу
const paper = lilac;
const surface = Color(0xFFFFFFFF); // карточки
const line = Color(0xFFE6E3EC); // тонкие линии и рамки
const ink = Color(0xFF1E1833); // основной текст
const muted = Color(0xFF6B6680); // второстепенный текст
const accent = Color(0xFF5B3FD1); // единственный акцент
const accentSoft = Color(0xFFEEEAFD);
const danger = Color(0xFFD93C3C);
const card = surface;
const bg = paper;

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
          seedColor: accent,
          primary: accent,
          surface: card,
          brightness: Brightness.light,
        ),
        textTheme: ThemeData.light().textTheme.apply(
          fontFamily: 'Inter',
          bodyColor: ink,
          displayColor: ink,
        ),
        snackBarTheme: const SnackBarThemeData(backgroundColor: ink),
        fontFamily: 'Inter',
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
  List<String> serverCountries = [];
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
      serverLabels = list.map((s) => s.name).toList();
      serverCountries = list.map((s) => s.country.toUpperCase()).toList();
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
                backgroundColor: ink,
                foregroundColor: Colors.white,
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
    final connecting = state == VpnState.connecting || busyAccount;
    final isError = state == VpnState.error;
    final firstRun = account == null && servers.isEmpty;
    final title = on
        ? 'Подключено'
        : connecting
        ? 'Подключаемся…'
        : isError
        ? 'Не получилось'
        : 'Не подключено';
    final subtitle = on
        ? 'IP ${ip ?? '—'}  ·  $_timer'
        : connecting
        ? 'Обычно это занимает пару секунд'
        : (error ??
              (firstRun
                  ? 'Первые 3 дня бесплатно, без регистрации'
                  : 'Трафик идёт напрямую, без защиты'));
    final hasServer = servers.isNotEmpty;
    final country = hasServer && selected < serverCountries.length
        ? serverCountries[selected]
        : '';
    final place = hasServer ? serverLabels[selected] : 'Сервер';
    return Scaffold(
      backgroundColor: lilac,
      body: Stack(
        children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [lilac, blush],
                ),
              ),
            ),
          ),
          const _Blob(x: -0.9, y: -0.85, size: 300, color: Color(0xFFC9B8FF)),
          const _Blob(x: 1.1, y: -0.15, size: 260, color: Color(0xFFFFCDB8)),
          const _Blob(x: -1.0, y: 0.55, size: 240, color: Color(0xFFE3D6FF)),
          const _Blob(x: 0.9, y: 1.05, size: 280, color: Color(0xFFFFE1D3)),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Image.asset('assets/logo_lav.png', height: 32),
                      const Spacer(),
                      _menu(),
                    ],
                  ),
                  const Spacer(flex: 2),
                  // Статус: одно место, без повторов
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    layoutBuilder: (cur, prev) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [...prev, ?cur],
                    ),
                    child: Text(
                      title,
                      key: ValueKey(title),
                      style: const TextStyle(
                        fontSize: 30,
                        height: 1.15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.6,
                        color: ink,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      color: isError ? danger : muted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(height: 36),
                  _Route(
                    on: on,
                    connecting: connecting,
                    pulse: pulse,
                    country: country,
                    place: place,
                  ),
                  const Spacer(flex: 3),
                  _InfoCard(
                    hasServer: hasServer,
                    country: country,
                    place: hasServer ? place : 'Выберется сам при подключении',
                    canPick:
                        hasServer &&
                        servers.length > 1 &&
                        (state == VpnState.disconnected || isError),
                    onPick: () => _pickServer(context),
                    period: account?.periodText.replaceFirst(
                      'Пробный период: осталось ',
                      'Пробный, ещё ',
                    ),
                    firstRun: firstRun,
                    showBuy:
                        account != null &&
                        (account!.trial || !account!.isActiveNow),
                    onBuy: _openPay,
                  ),
                  const SizedBox(height: 12),
                  _MainButton(on: on, connecting: connecting, onTap: _toggle),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _pickServer(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          for (var i = 0; i < servers.length; i++)
            ListTile(
              leading: _Flag(
                code: i < serverCountries.length ? serverCountries[i] : '',
              ),
              title: Text(
                serverLabels[i],
                style: const TextStyle(fontWeight: FontWeight.w600, color: ink),
              ),
              trailing: i == selected ? const _Check(color: accent) : null,
              onTap: () async {
                Navigator.pop(ctx);
                setState(() => selected = i);
                final prefs = await SharedPreferences.getInstance();
                await prefs.setInt('selected', i);
              },
            ),
        ],
      ),
    );
  }

  Widget _menu() => PopupMenuButton<String>(
    tooltip: 'Меню',
    color: surface,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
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
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: surface.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: line),
      ),
      child: const CustomPaint(painter: _DotsPainter()),
    ),
  );
}

/// Размытое цветное пятно для фона.
class _Blob extends StatelessWidget {
  final double x, y, size;
  final Color color;
  const _Blob({
    required this.x,
    required this.y,
    required this.size,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Align(
        alignment: Alignment(x, y),
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: 60,
            sigmaY: 60,
            tileMode: TileMode.decal,
          ),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }
}

/// Схема соединения: «Это устройство» —— линия —— страна сервера.
class _Route extends StatelessWidget {
  final bool on;
  final bool connecting;
  final AnimationController pulse;
  final String country;
  final String place;
  const _Route({
    required this.on,
    required this.connecting,
    required this.pulse,
    required this.country,
    required this.place,
  });

  @override
  Widget build(BuildContext context) {
    const label = TextStyle(fontSize: 12, color: muted);
    return Column(
      children: [
        Row(
          children: [
            _Node(active: on || connecting, child: const _DevicePainterBox()),
            Expanded(
              child: AnimatedBuilder(
                animation: pulse,
                builder: (_, _) => CustomPaint(
                  size: const Size.fromHeight(28),
                  painter: _LinePainter(
                    on: on,
                    connecting: connecting,
                    t: pulse.value,
                  ),
                ),
              ),
            ),
            _Node(
              active: on,
              child: country.isEmpty
                  ? const _GlobePainterBox()
                  : _Flag(code: country, width: 22),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            const SizedBox(
              width: 48,
              child: Center(child: Text('Вы', style: label)),
            ),
            const Spacer(),
            const SizedBox(
              width: 48,
              child: Center(child: Text('Сервер', style: label)),
            ),
          ],
        ),
      ],
    );
  }
}

class _Node extends StatelessWidget {
  final bool active;
  final Widget child;
  const _Node({required this.active, required this.child});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      width: 48,
      height: 48,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: active ? accent : line, width: 1.5),
      ),
      child: child,
    );
  }
}

class _LinePainter extends CustomPainter {
  final bool on;
  final bool connecting;
  final double t;
  const _LinePainter({
    required this.on,
    required this.connecting,
    required this.t,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    const pad = 8.0;
    final p = Paint()
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    if (on) {
      p.color = accent;
      canvas.drawLine(Offset(pad, y), Offset(size.width - pad, y), p);
      // Замок посередине: соединение зашифровано
      final c = Offset(size.width / 2, y);
      canvas.drawCircle(c, 13, Paint()..color = accent);
      final w = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: c + const Offset(0, 2.5),
            width: 11,
            height: 8,
          ),
          const Radius.circular(2),
        ),
        Paint()..color = Colors.white,
      );
      canvas.drawArc(
        Rect.fromCenter(center: c + const Offset(0, -2), width: 7, height: 8),
        3.1416,
        3.1416,
        false,
        w,
      );
      return;
    }
    // Пунктир; во время подключения он бежит к серверу
    p.color = connecting ? accent : line;
    const dash = 6.0, gap = 6.0;
    final shift = connecting ? t * (dash + gap) * 4 % (dash + gap) : 0.0;
    for (
      var x = pad - (dash + gap) + shift;
      x < size.width - pad;
      x += dash + gap
    ) {
      final a = x.clamp(pad, size.width - pad).toDouble();
      final b = (x + dash).clamp(pad, size.width - pad).toDouble();
      if (b > a) canvas.drawLine(Offset(a, y), Offset(b, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.on != on || old.connecting != connecting || old.t != t;
}

/// Ноутбук — «это устройство».
class _DevicePainterBox extends StatelessWidget {
  const _DevicePainterBox();
  @override
  Widget build(BuildContext context) =>
      const CustomPaint(size: Size(22, 22), painter: _DevicePainter());
}

class _DevicePainter extends CustomPainter {
  const _DevicePainter();
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawRRect(
      RRect.fromLTRBR(3.5, 4.5, s.width - 3.5, 15.5, const Radius.circular(2)),
      p,
    );
    canvas.drawLine(const Offset(1.5, 18.5), Offset(s.width - 1.5, 18.5), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _GlobePainterBox extends StatelessWidget {
  const _GlobePainterBox();
  @override
  Widget build(BuildContext context) =>
      const CustomPaint(size: Size(22, 22), painter: _GlobePainter());
}

class _GlobePainter extends CustomPainter {
  const _GlobePainter();
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = muted
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final c = Offset(s.width / 2, s.height / 2);
    canvas.drawCircle(c, 9, p);
    canvas.drawOval(Rect.fromCenter(center: c, width: 8, height: 18), p);
    canvas.drawLine(Offset(c.dx - 9, c.dy), Offset(c.dx + 9, c.dy), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Три точки для меню.
class _DotsPainter extends CustomPainter {
  const _DotsPainter();
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()..color = ink;
    for (final dx in [-6.0, 0.0, 6.0]) {
      canvas.drawCircle(Offset(s.width / 2 + dx, s.height / 2), 1.8, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _Check extends StatelessWidget {
  final Color color;
  const _Check({required this.color});
  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size(20, 20), painter: _CheckPainter(color));
}

class _CheckPainter extends CustomPainter {
  final Color color;
  const _CheckPainter(this.color);
  @override
  void paint(Canvas canvas, Size s) {
    canvas.drawPath(
      Path()
        ..moveTo(4, 10.5)
        ..lineTo(8.5, 15)
        ..lineTo(16.5, 5.5),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ChevronPainter extends CustomPainter {
  const _ChevronPainter();
  @override
  void paint(Canvas canvas, Size s) {
    canvas.drawPath(
      Path()
        ..moveTo(7, 4)
        ..lineTo(13, 10)
        ..lineTo(7, 16),
      Paint()
        ..color = muted
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Флаг страны, нарисованный полосами (эмодзи-флаги не работают в Windows).
class _Flag extends StatelessWidget {
  final String code;
  final double width;
  const _Flag({required this.code, this.width = 24});

  // Горизонтальные (h) или вертикальные (v) полосы.
  static const _flags = <String, (bool, List<Color>)>{
    'NL': (true, [Color(0xFFAE1C28), Color(0xFFFFFFFF), Color(0xFF21468B)]),
    'DE': (true, [Color(0xFF000000), Color(0xFFDD0000), Color(0xFFFFCE00)]),
    'EE': (true, [Color(0xFF0072CE), Color(0xFF000000), Color(0xFFFFFFFF)]),
    'LT': (true, [Color(0xFFFDB913), Color(0xFF006A44), Color(0xFFC1272D)]),
    'AT': (true, [Color(0xFFED2939), Color(0xFFFFFFFF), Color(0xFFED2939)]),
    'PL': (true, [Color(0xFFFFFFFF), Color(0xFFDC143C)]),
    'FR': (false, [Color(0xFF0055A4), Color(0xFFFFFFFF), Color(0xFFEF4135)]),
    'IT': (false, [Color(0xFF009246), Color(0xFFFFFFFF), Color(0xFFCE2B37)]),
    'BE': (false, [Color(0xFF000000), Color(0xFFFDDA24), Color(0xFFEF3340)]),
    'RO': (false, [Color(0xFF002B7F), Color(0xFFFCD116), Color(0xFFCE1126)]),
  };

  @override
  Widget build(BuildContext context) {
    final h = width * 0.7;
    final f = _flags[code];
    final r = BorderRadius.circular(4);
    if (f == null) {
      return Container(
        width: width,
        height: h,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: accentSoft, borderRadius: r),
        child: Text(
          code.isEmpty ? '?' : code,
          style: TextStyle(
            fontSize: width * 0.36,
            fontWeight: FontWeight.w700,
            color: accent,
          ),
        ),
      );
    }
    final (horizontal, colors) = f;
    final stripes = [
      for (final c in colors) Expanded(child: ColoredBox(color: c)),
    ];
    return Container(
      width: width,
      height: h,
      foregroundDecoration: BoxDecoration(
        borderRadius: r,
        border: Border.all(color: const Color(0x1F000000), width: 0.5),
      ),
      child: ClipRRect(
        borderRadius: r,
        child: horizontal
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: stripes,
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: stripes,
              ),
      ),
    );
  }
}

/// Карточка: страна и подписка. Одна белая карточка вместо плиток.
class _InfoCard extends StatelessWidget {
  final bool hasServer;
  final String country;
  final String place;
  final bool canPick;
  final VoidCallback onPick;
  final String? period;
  final bool firstRun;
  final bool showBuy;
  final VoidCallback onBuy;

  const _InfoCard({
    required this.hasServer,
    required this.country,
    required this.place,
    required this.canPick,
    required this.onPick,
    required this.period,
    required this.firstRun,
    required this.showBuy,
    required this.onBuy,
  });

  Widget _row({
    required Widget lead,
    required String label,
    required String value,
    Widget? trail,
    VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            SizedBox(width: 28, child: Center(child: lead)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(fontSize: 12, color: muted),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: ink,
                    ),
                  ),
                ],
              ),
            ),
            ?trail,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: line),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            _row(
              lead: hasServer ? _Flag(code: country) : const _GlobePainterBox(),
              label: 'Страна',
              value: place,
              onTap: canPick ? onPick : null,
              trail: canPick
                  ? const CustomPaint(
                      size: Size(20, 20),
                      painter: _ChevronPainter(),
                    )
                  : null,
            ),
            const Divider(height: 1, thickness: 1, indent: 56, color: line),
            _row(
              lead: const CustomPaint(
                size: Size(20, 20),
                painter: _CalendarPainter(),
              ),
              label: 'Подписка',
              value: period ?? (firstRun ? '3 дня бесплатно' : 'Свой ключ'),
              trail: showBuy
                  ? InkWell(
                      onTap: onBuy,
                      borderRadius: BorderRadius.circular(10),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        child: Text(
                          'Купить',
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                            color: accent,
                          ),
                        ),
                      ),
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _CalendarPainter extends CustomPainter {
  const _CalendarPainter();
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = muted
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawRRect(
      RRect.fromLTRBR(
        2.5,
        4,
        s.width - 2.5,
        s.height - 2,
        const Radius.circular(3),
      ),
      p,
    );
    canvas.drawLine(const Offset(2.5, 8.5), Offset(s.width - 2.5, 8.5), p);
    canvas.drawLine(const Offset(7, 2), const Offset(7, 5.5), p);
    canvas.drawLine(Offset(s.width - 7, 2), Offset(s.width - 7, 5.5), p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Главная кнопка: понятное действие словами, а не значок питания.
class _MainButton extends StatelessWidget {
  final bool on;
  final bool connecting;
  final VoidCallback onTap;
  const _MainButton({
    required this.on,
    required this.connecting,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final label = on
        ? 'Отключить'
        : connecting
        ? 'Подключаемся…'
        : 'Подключить';
    final filled = !on;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      height: 54,
      decoration: BoxDecoration(
        color: filled
            ? (connecting ? const Color(0xFF8C79E3) : accent)
            : surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: filled ? Colors.transparent : line),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: connecting ? null : onTap,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (connecting) ...[
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: filled ? Colors.white : ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
