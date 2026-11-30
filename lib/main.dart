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
// Тема «Лаванда»: матовое стекло на мягком сиреневом градиенте.
const ink = Color(0xFF2B1F55); // основной текст
const violet = Color(0xFF7C5CFF);
const violetLight = Color(0xFF8E73FF);
const violetDark = Color(0xFF5B3FD1);
const muted = Color(0xFF6D6496);
const lilac = Color(0xFFEDE6FF);
const blush = Color(0xFFFFF1EA);
const ok = Color(0xFF3BB273);
const danger = Color(0xFFE5484D);
const card = Color(0xFFFBF8FF);
const bg = lilac;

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
          seedColor: violet,
          primary: violetDark,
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
    final connecting = state == VpnState.connecting;
    final isError = state == VpnState.error;
    final title = switch (state) {
      VpnState.connected => 'Всё под защитой',
      VpnState.connecting => 'Подключаемся…',
      VpnState.disconnected => 'Не подключено',
      VpnState.error => 'Не получилось',
    };
    final subtitle = on
        ? '$_timer · IP ${ip ?? '—'}'
        : (error ??
              (account == null && servers.isEmpty
                  ? 'Нажмите, чтобы попробовать бесплатно'
                  : 'Нажмите, чтобы подключиться'));
    return Scaffold(
      backgroundColor: lilac,
      body: Stack(
        children: [
          // Мягкий градиент с двумя цветными «облаками»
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
          // Цветные пятна под стеклом: размываются в мягкий «меш»-градиент
          const _Blob(x: -0.9, y: -0.85, size: 300, color: Color(0xFFC9B8FF)),
          const _Blob(x: 1.1, y: -0.15, size: 260, color: Color(0xFFFFCDB8)),
          const _Blob(x: -1.0, y: 0.55, size: 240, color: Color(0xFFE3D6FF)),
          const _Blob(x: 0.9, y: 1.05, size: 280, color: Color(0xFFFFE1D3)),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
              child: Column(
                children: [
                  // Шапка: логотип и меню
                  Row(
                    children: [
                      Image.asset('assets/logo_lav.png', height: 38),
                      const Spacer(),
                      _menu(),
                    ],
                  ),
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _StatusChip(on: on, connecting: connecting),
                            const SizedBox(height: 14),
                            _PowerButton(
                              on: on,
                              connecting: connecting,
                              pulse: pulse,
                              onTap: _toggle,
                            ),
                            const SizedBox(height: 18),
                            Text(
                              title,
                              style: const TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.8,
                                color: ink,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              child: Text(
                                subtitle,
                                textAlign: TextAlign.center,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: isError ? danger : muted,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Плитки
                  Row(
                    children: [
                      const Expanded(
                        child: _Tile(
                          icon: Icons.shield_outlined,
                          label: 'Шифрование',
                          value: 'Reality',
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _Tile(
                          icon: Icons.location_on_outlined,
                          label: 'Ваш IP',
                          value: on ? (ip ?? '—') : 'не скрыт',
                          small: !on,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _ServerCard(
                    labels: serverLabels,
                    trialHint: account == null && servers.isEmpty,
                    servers: servers,
                    selected: selected,
                    period: account?.periodText,
                    showBuy:
                        account != null &&
                        (account!.trial || !account!.isActiveNow),
                    onBuy: _openPay,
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
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _menu() => PopupMenuButton<String>(
    tooltip: 'Меню',
    color: card,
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
    child: const _Glass(
      radius: 21,
      child: SizedBox(
        width: 42,
        height: 42,
        child: Icon(Icons.tune_rounded, color: ink, size: 20),
      ),
    ),
  );
}

/// Мягкая тень, нарисованная размытием (одинаково выглядит на Mac и Windows).
/// Два слоя: плотная короткая у края и широкая еле заметная, как в iOS.
class _SoftShadow extends StatelessWidget {
  final double radius;
  final Widget child;
  const _SoftShadow({required this.radius, required this.child});

  Widget _layer(double sigma, double dy, double alpha, double inset) =>
      Positioned.fill(
        left: inset,
        right: inset,
        top: dy,
        bottom: -dy,
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.decal,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: ink.withValues(alpha: alpha),
              borderRadius: BorderRadius.circular(radius),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        _layer(2, 1, 0.05, 0),
        _layer(14, 10, 0.07, 6),
        child,
      ],
    );
  }
}

/// Матовое стекло: размытие фона, лёгкий белый налёт сверху вниз,
/// тонкая светлая кромка и мягкая тень.
class _Glass extends StatelessWidget {
  final double radius;
  final Widget child;
  final EdgeInsetsGeometry? padding;
  const _Glass({required this.radius, required this.child, this.padding});

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    return _SoftShadow(
      radius: radius,
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: r,
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xB3FFFFFF), Color(0x80FFFFFF)],
              ),
            ),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: r,
                border: Border.all(color: const Color(0xE6FFFFFF), width: 1),
              ),
              child: padding == null
                  ? child
                  : Padding(padding: padding!, child: child),
            ),
          ),
        ),
      ),
    );
  }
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

class _StatusChip extends StatelessWidget {
  final bool on;
  final bool connecting;
  const _StatusChip({required this.on, required this.connecting});

  @override
  Widget build(BuildContext context) {
    final color = on ? violet : (connecting ? violetLight : muted);
    final text = on ? 'Защищено' : (connecting ? 'Подключаемся' : 'Отключено');
    return _Glass(
      radius: 999,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(color: color.withValues(alpha: 0.22), spreadRadius: 3),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            text,
            style: const TextStyle(
              color: ink,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final bool small;
  const _Tile({
    required this.icon,
    required this.label,
    required this.value,
    this.small = false,
  });

  @override
  Widget build(BuildContext context) {
    return _Glass(
      radius: 22,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: muted),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: small ? 14 : 18,
              fontWeight: small ? FontWeight.w600 : FontWeight.w700,
              letterSpacing: -0.3,
              color: small ? muted : ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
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
      color: ink,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Text(
            'Купить',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}

/// Большая кнопка питания. Из-за неё выглядывают ушки кролика Батона:
/// когда VPN включён, ушки поднимаются.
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

  static const size = 210.0;

  @override
  Widget build(BuildContext context) {
    final earsUp = on || connecting;
    return AnimatedBuilder(
      animation: pulse,
      builder: (context, _) {
        final t = pulse.value;
        return GestureDetector(
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: SizedBox(
              width: size + 40,
              height: size + 70,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.bottomCenter,
                children: [
                  // Ушки за кнопкой
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 450),
                    curve: Curves.easeOutBack,
                    top: earsUp ? 0 : 22,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 300),
                      opacity: earsUp ? 1 : 0.75,
                      child: Image.asset(
                        'assets/bunny_ears.png',
                        width: 150,
                        color: on || connecting
                            ? violetDark
                            : const Color(0xFFA99BE0),
                        colorBlendMode: BlendMode.srcIn,
                      ),
                    ),
                  ),
                  // Бегущая дуга во время подключения
                  if (connecting)
                    Positioned(
                      bottom: 20 - 10,
                      child: Transform.rotate(
                        angle: t * 6.283,
                        child: const SizedBox(
                          width: size + 20,
                          height: size + 20,
                          child: CircularProgressIndicator(
                            value: 0.28,
                            strokeWidth: 4,
                            strokeCap: StrokeCap.round,
                            color: violet,
                          ),
                        ),
                      ),
                    ),
                  // Цветное свечение под кнопкой (вместо серой тени)
                  Positioned(
                    bottom: 2,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 350),
                      opacity: on ? 1 : 0.45,
                      child: ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(
                          sigmaX: 22,
                          sigmaY: 22,
                          tileMode: TileMode.decal,
                        ),
                        child: Container(
                          width: size * 0.72,
                          height: size * 0.5,
                          decoration: BoxDecoration(
                            color: violet.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(size),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Сама кнопка
                  Positioned(
                    bottom: 20,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 350),
                      width: size,
                      height: size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: on
                              ? const [Color(0xFF9479FF), Color(0xFF5B3FD1)]
                              : const [Color(0xFFCBC0F7), Color(0xFFA494E8)],
                        ),
                      ),
                      foregroundDecoration: BoxDecoration(
                        shape: BoxShape.circle,
                        // Блик сверху, как на стекле
                        gradient: RadialGradient(
                          center: const Alignment(0, -1.1),
                          radius: 0.9,
                          colors: [
                            Colors.white.withValues(alpha: 0.28),
                            Colors.white.withValues(alpha: 0),
                          ],
                        ),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                          width: 1,
                        ),
                      ),
                      child: const Icon(
                        Icons.power_settings_new_rounded,
                        size: 80,
                        color: Colors.white,
                      ),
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
  final String? period;
  final bool showBuy;
  final VoidCallback onBuy;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<int> onSelect;

  const _ServerCard({
    required this.servers,
    required this.labels,
    required this.trialHint,
    required this.selected,
    required this.period,
    required this.showBuy,
    required this.onBuy,
    required this.enabled,
    required this.onAdd,
    required this.onSelect,
  });

  /// «🇳🇱  Нидерланды» -> флаг и название отдельно.
  (String, String) _split(String label) {
    final i = label.indexOf('  ');
    if (i > 0 && i <= 4) return (label.substring(0, i), label.substring(i + 2));
    return ('', label);
  }

  @override
  Widget build(BuildContext context) {
    final has = servers.isNotEmpty;
    final (_, name) = has
        ? _split(labels[selected])
        : ('', trialHint ? '3 дня бесплатно' : 'Нет серверов');
    final canPick = has && enabled && servers.length > 1;
    final caption = period ?? (has ? 'Сервер' : 'Без регистрации');
    return _Glass(
      radius: 24,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: !has ? onAdd : (canPick ? () => _pick(context) : null),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: violet.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    has ? Icons.public : Icons.card_giftcard_rounded,
                    color: violetDark,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: ink,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showBuy)
                  _PillButton(label: 'Купить', onTap: onBuy)
                else if (canPick)
                  const Icon(Icons.chevron_right_rounded, color: ink),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _pick(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          for (var i = 0; i < servers.length; i++)
            ListTile(
              leading: Icon(
                Icons.public,
                color: i == selected ? violetDark : muted,
              ),
              title: Text(
                labels[i],
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              trailing: i == selected
                  ? const Icon(Icons.check_circle, color: violetDark)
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
