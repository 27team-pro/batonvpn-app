import 'dart:async';
import 'dart:math' as math;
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
// Тема «Студия», как на сайте batonvpn.com: светлый тёплый фон,
// белые карточки с тонкой рамкой, оранжевый цвет худи Батона.
const bg = Color(0xFFF3F2F0);
const surface = Color(0xFFFFFFFF);
const line = Color(0xFFE1DFDB);
const ink = Color(0xFF141216);
const muted = Color(0xFF6F6A72);
const dim = Color(0xFF8C868F);
const btnDark = Color(0xFF141216);
const btnDarkHover = Color(0xFF2A262C);
const onDark = Color(0xFFF3F2F0);
const hood = Color(0xFFF97316);
const hoodHover = Color(0xFFFF8A33);
const onHood = Color(0xFF1B0D05);
const bad = Color(0xFFB42318);

const sans = 'Geist';
const mono = 'GeistMono';
const pixel = 'PressStart2P';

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
          seedColor: hood,
          primary: ink,
          surface: surface,
          brightness: Brightness.light,
        ),
        textTheme: ThemeData.light().textTheme.apply(
          fontFamily: sans,
          bodyColor: ink,
          displayColor: ink,
        ),
        snackBarTheme: const SnackBarThemeData(
          backgroundColor: btnDark,
          contentTextStyle: TextStyle(fontFamily: sans, color: onDark),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(8)),
          ),
        ),
        textSelectionTheme: const TextSelectionThemeData(cursorColor: hood),
        fontFamily: sans,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  /// Только для скриншотов дизайна: on, connecting, account, error.
  final String? demo;
  const HomePage({super.key, this.demo});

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
  final codeCtrl = TextEditingController();
  String? codeError;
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
    // Только для скриншотов дизайна: --dart-define=BATON_DEMO=on
    final demo =
        widget.demo ??
        (const bool.fromEnvironment('BATON_DEMO_ON')
            ? 'on'
            : const String.fromEnvironment('BATON_DEMO'));
    if (demo.isEmpty) {
      _load();
    } else {
      _demo(demo);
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
    codeCtrl.dispose();
    super.dispose();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await engine.stop();
    return AppExitResponse.exit;
  }

  /// Для записи анимации дизайна в тестах.
  void debugDemo(String mode) => setState(() => _demo(mode));

  void _demo(String mode) {
    if (mode == 'fresh') return;
    if (mode == 'code-error') {
      codeCtrl.text = 'BATON-7K2P-Q9XW';
      codeError = 'Такого кода нет. Проверьте, нет ли опечатки';
      return;
    }
    const link =
        'vless://00000000-0000-0000-0000-000000000000@95.179.151.68:443'
        '?security=reality#Amsterdam';
    final acc = Account({
      'token': 'demo',
      'active': true,
      'trial': true,
      'expires_at': DateTime.now()
          .add(const Duration(days: 89))
          .toIso8601String(),
      'servers': [
        {'id': 1, 'name': 'Нидерланды', 'country': 'NL', 'link': link},
      ],
    });
    account = acc;
    servers = [for (final s in acc.servers) s.server!];
    serverLabels = [for (final s in acc.servers) '${s.flag}  ${s.name}'];
    switch (mode) {
      case 'on':
        state = VpnState.connected;
        ip = '95.179.151.68';
        connectedAt = DateTime.now().subtract(const Duration(minutes: 12));
      case 'connecting':
        state = VpnState.connecting;
      case 'error':
        state = VpnState.error;
        error = 'Сервер не отвечает. Проверьте интернет.';
      default:
        state = VpnState.disconnected;
        ip = null;
        connectedAt = null;
    }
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
    // Переустановили приложение: сервер узнает компьютер и вернёт доступ.
    if (servers.isEmpty) {
      try {
        _applyAccount(await AccountApi.register());
      } catch (_) {}
    }
  }

  /// Нужен бонусный код: аккаунта нет или доступ закончился.
  bool get needsCode =>
      (account == null && servers.isEmpty) ||
      (account != null && !account!.isActiveNow);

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

  /// Ввод бонусного кода: создаём аккаунт (или продлеваем) и подключаемся.
  Future<void> _activate(String code) async {
    code = code.trim();
    if (code.isEmpty || busyAccount) return;
    setState(() {
      busyAccount = true;
      codeError = null;
    });
    try {
      final acc = account == null
          ? await AccountApi.register(code)
          : await AccountApi.redeem(code);
      _applyAccount(acc, 0);
      codeCtrl.clear();
    } catch (e) {
      setState(() => codeError = '$e');
      return;
    } finally {
      if (mounted) setState(() => busyAccount = false);
    }
    state = VpnState.disconnected;
    error = null;
    await _toggle();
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
      return; // сначала бонусный код
    } else if (account != null) {
      await _refreshAccount(silent: true);
      if (!account!.isActiveNow) {
        setState(() {
          state = VpnState.error;
          error = 'Доступ закончился. Введите новый код.';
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
      backgroundColor: surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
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
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w500,
                letterSpacing: -0.6,
              ),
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
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: line),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: line),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: ink),
                ),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: ink,
                side: const BorderSide(color: ink),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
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
                backgroundColor: hood,
                foregroundColor: onHood,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _addKey(ctrl.text);
              },
              child: const Text(
                'Сохранить',
                style: TextStyle(fontFamily: pixel, fontSize: 12),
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
    final code = needsCode;
    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Шапка как на сайте: иконка с кроликом, название, меню
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.asset(
                      'assets/baton_icon.png',
                      width: 32,
                      height: 32,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Text(
                    brandName,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: ink,
                    ),
                  ),
                  const Spacer(),
                  _menu(),
                ],
              ),
              const SizedBox(height: 8),
              // Как на сайте: огромное пиксельное BATON, кролик поверх.
              Expanded(
                child: _Hero(
                  on: on,
                  connecting: connecting || busyAccount,
                  onTap: code ? () {} : _toggle,
                ),
              ),
              // Плавная смена экрана «ввод кода» -> «кнопка».
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 450),
                switchInCurve: Curves.easeOutCubic,
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(
                      begin: const Offset(0, 0.08),
                      end: Offset.zero,
                    ).animate(a),
                    child: child,
                  ),
                ),
                child: Column(
                  key: ValueKey(code),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: code ? _codeView() : _mainView(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _mainView() {
    final has = servers.isNotEmpty;
    final canPick =
        has &&
        servers.length > 1 &&
        (state == VpnState.disconnected || state == VpnState.error);
    final server = has ? _splitLabel(serverLabels[selected]).$2 : '';
    final detail = switch (state) {
      VpnState.connected => 'IP ${ip ?? '—'}, $_timer',
      VpnState.connecting => 'Пара секунд',
      VpnState.error => error ?? 'Попробуйте ещё раз',
      VpnState.disconnected => 'Нажмите, чтобы разбудить Батона',
    };
    final info = [
      server,
      if (account != null) account!.periodText,
    ].where((s) => s.isNotEmpty).join(', ');
    return [
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 350),
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.15),
              end: Offset.zero,
            ).animate(a),
            child: child,
          ),
        ),
        child: KeyedSubtree(
          key: ValueKey(state),
          child: _StatusLine(state: state, detail: detail),
        ),
      ),
      const SizedBox(height: 28),
      _BigButton(state: state, onTap: _toggle),
      const SizedBox(height: 14),
      GestureDetector(
        onTap: canPick ? () => _pickServer(context) : null,
        child: MouseRegion(
          cursor: canPick ? SystemMouseCursors.click : MouseCursor.defer,
          child: Text(
            info,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, height: 18 / 13, color: dim),
          ),
        ),
      ),
    ];
  }

  List<Widget> _codeView() {
    final expired = account != null;
    return [
      Text(
        expired ? 'Доступ закончился' : 'Введите бонусный код',
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 24,
          height: 1.15,
          fontWeight: FontWeight.w500,
          letterSpacing: -0.7,
          color: ink,
        ),
      ),
      if (expired) ...[
        const SizedBox(height: 6),
        const Text(
          'Введите новый код, чтобы продолжить',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, height: 20 / 14, color: muted),
        ),
      ],
      const SizedBox(height: 20),
      TextField(
        controller: codeCtrl,
        textAlign: TextAlign.center,
        textCapitalization: TextCapitalization.characters,
        autocorrect: false,
        enableSuggestions: false,
        onSubmitted: _activate,
        style: const TextStyle(
          fontFamily: mono,
          fontSize: 17,
          fontWeight: FontWeight.w500,
          letterSpacing: 1.5,
          color: ink,
        ),
        decoration: InputDecoration(
          hintText: 'BATON-XXXX-XXXX',
          hintStyle: const TextStyle(color: dim),
          filled: true,
          fillColor: surface,
          contentPadding: const EdgeInsets.symmetric(vertical: 18),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: codeError != null ? bad : line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: codeError != null ? bad : ink),
          ),
        ),
      ),
      if (codeError != null) ...[
        const SizedBox(height: 8),
        Text(
          codeError!,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 14, height: 20 / 14, color: bad),
        ),
      ],
      const SizedBox(height: 12),
      _PixelBar(
        label: busyAccount ? 'Проверяем…' : 'Активировать',
        onTap: busyAccount ? null : () => _activate(codeCtrl.text),
      ),
      if (expired && account!.payUrl.isNotEmpty) ...[
        const SizedBox(height: 12),
        Center(
          child: TextButton(
            onPressed: _openPay,
            style: TextButton.styleFrom(foregroundColor: ink),
            child: const Text('Купить доступ'),
          ),
        ),
      ],
    ];
  }

  /// «🇳🇱  Нидерланды» -> флаг и название отдельно (флаги Windows не рисует).
  (String, String) _splitLabel(String label) {
    final i = label.indexOf('  ');
    if (i > 0 && i <= 4) return (label.substring(0, i), label.substring(i + 2));
    return ('', label);
  }

  void _pickServer(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          for (var i = 0; i < servers.length; i++)
            ListTile(
              title: Text(
                _splitLabel(serverLabels[i]).$2,
                style: const TextStyle(fontWeight: FontWeight.w500),
              ),
              trailing: i == selected
                  ? const PixelIcon(PixelIcons.check, size: 16, color: hood)
                  : null,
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
    elevation: 6,
    shadowColor: const Color(0x22141216),
    offset: const Offset(0, 48),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: const BorderSide(color: line),
    ),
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
    // Простая пиксельная иконка меню, без рамки
    child: const SizedBox(
      width: 40,
      height: 40,
      child: Center(child: PixelIcon(PixelIcons.menu, size: 20)),
    ),
  );
}

/// Пиксельные иконки с сайта (сетка 12×12, как SVG в hero-карточках).
class PixelIcons {
  /// Прямоугольники: x, y, ширина, высота. Отрицательная ширина = «дырка».
  static const power = [
    [5, 0, 2, 5],
    [2, 2, 2, 1],
    [8, 2, 2, 1],
    [1, 3, 2, 2],
    [9, 3, 2, 2],
    [0, 5, 2, 3],
    [10, 5, 2, 3],
    [1, 8, 2, 2],
    [9, 8, 2, 2],
    [3, 10, 6, 2],
  ];
  static const lock = [
    [3, 0, 6, 1],
    [2, 1, 2, 4],
    [8, 1, 2, 4],
    [0, 5, 12, 7],
    [5, 7, -2, 3],
  ];
  static const gift = [
    [0, 4, 12, 2],
    [1, 6, 10, 6],
    [5, 4, -2, 8],
    [2, 1, 3, 1],
    [1, 2, 1, 2],
    [5, 2, 1, 2],
    [7, 1, 3, 1],
    [6, 2, 1, 2],
    [10, 2, 1, 2],
  ];
  static const globe = [
    [4, 0, 4, 1],
    [2, 1, 2, 1],
    [8, 1, 2, 1],
    [1, 2, 1, 2],
    [10, 2, 1, 2],
    [0, 4, 1, 4],
    [11, 4, 1, 4],
    [1, 8, 1, 2],
    [10, 8, 1, 2],
    [2, 10, 2, 1],
    [8, 10, 2, 1],
    [4, 11, 4, 1],
    [1, 5, 10, 2],
    [5, 1, 2, 10],
  ];
  static const eye = [
    [3, 3, 6, 1],
    [1, 4, 2, 1],
    [9, 4, 2, 1],
    [0, 5, 1, 2],
    [11, 5, 1, 2],
    [1, 7, 2, 1],
    [9, 7, 2, 1],
    [3, 8, 6, 1],
    [5, 4, 2, 4],
  ];
  static const check = [
    [10, 2, 2, 2],
    [8, 4, 2, 2],
    [6, 6, 2, 2],
    [4, 8, 2, 2],
    [2, 6, 2, 2],
    [0, 4, 2, 2],
  ];
  static const menu = [
    [1, 2, 10, 2],
    [1, 5, 10, 2],
    [1, 8, 10, 2],
  ];
  static const chevron = [
    [3, 1, 2, 2],
    [5, 3, 2, 2],
    [7, 5, 2, 2],
    [5, 7, 2, 2],
    [3, 9, 2, 2],
  ];
}

class PixelIcon extends StatelessWidget {
  final List<List<int>> rects;
  final double size;
  final Color color;
  const PixelIcon(this.rects, {super.key, this.size = 24, this.color = ink});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _PixelPainter(rects, color),
  );
}

class _PixelPainter extends CustomPainter {
  final List<List<int>> rects;
  final Color color;
  _PixelPainter(this.rects, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 12;
    final fill = Paint()
      ..color = color
      ..isAntiAlias = false;
    final hole = Paint()
      ..blendMode = BlendMode.clear
      ..isAntiAlias = false;
    canvas.saveLayer(Offset.zero & size, Paint());
    for (final r in rects) {
      final w = r[2].abs();
      canvas.drawRect(
        Rect.fromLTWH(r[0] * u, r[1] * u, w * u, r[3] * u),
        r[2] < 0 ? hole : fill,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PixelPainter old) =>
      old.color != color || old.rects != rects;
}

/// Батон спит (бледный и бесцветный), а при включении
/// просыпается: подпрыгивает, загорается цветом, за ним дышит тёплый свет.
class _Hero extends StatefulWidget {
  final bool on;
  final bool connecting;
  final VoidCallback onTap;
  const _Hero({
    required this.on,
    required this.connecting,
    required this.onTap,
  });

  @override
  State<_Hero> createState() => _HeroState();
}

class _HeroState extends State<_Hero> with TickerProviderStateMixin {
  late final idle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
  )..repeat();
  late final intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..forward();
  late final hop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
  );

  @override
  void didUpdateWidget(_Hero old) {
    super.didUpdateWidget(old);
    if (widget.on && !old.on) hop.forward(from: 0);
  }

  @override
  void dispose() {
    idle.dispose();
    intro.dispose();
    hop.dispose();
    super.dispose();
  }

  /// Насыщенность s и яркость v одной матрицей.
  static List<double> _matrix(double s, double v) {
    const r = 0.2126, g = 0.7152, b = 0.0722;
    final i = 1 - s;
    return [
      (r * i + s) * v, g * i * v, b * i * v, 0, 0, //
      r * i * v, (g * i + s) * v, b * i * v, 0, 0,
      r * i * v, g * i * v, (b * i + s) * v, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final awake = widget.on ? 1.0 : (widget.connecting ? 0.45 : 0.0);
    return LayoutBuilder(
      builder: (context, c) {
        final size = math
            .min(c.maxHeight, c.maxWidth * 1.05)
            .clamp(140.0, 420.0);
        return Center(
          child: GestureDetector(
            onTap: widget.onTap,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: awake),
                duration: const Duration(milliseconds: 900),
                curve: Curves.easeInOutCubic,
                builder: (context, w, _) => AnimatedBuilder(
                  animation: Listenable.merge([idle, intro, hop]),
                  builder: (context, _) {
                    final a = idle.value * 2 * math.pi;
                    final rise = Curves.easeOutCubic.transform(intro.value);
                    final jump = math.sin(hop.value * math.pi);
                    // Спящий дышит медленно и низко, проснувшийся парит.
                    final float = math.sin(a) * (2 + 4 * w);
                    return Opacity(
                      opacity: rise,
                      child: Transform.translate(
                        offset: Offset(0, float + (1 - rise) * 24 - jump * 16),
                        child: SizedBox(
                          width: size,
                          height: size,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Opacity(
                                opacity: w * (0.8 + 0.2 * math.sin(a)),
                                child: Container(
                                  decoration: const BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: RadialGradient(
                                      colors: [
                                        Color(0x40F97316),
                                        Color(0x00F97316),
                                      ],
                                      stops: [0, 0.72],
                                    ),
                                  ),
                                ),
                              ),
                              ShaderMask(
                                blendMode: BlendMode.dstIn,
                                shaderCallback: (r) => const LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.white,
                                    Colors.white,
                                    Color(0x00FFFFFF),
                                  ],
                                  stops: [0, 0.76, 0.97],
                                ).createShader(r),
                                child: Opacity(
                                  opacity: 0.45 + 0.55 * w,
                                  child: ColorFiltered(
                                    colorFilter: ColorFilter.matrix(
                                      _matrix(w, 0.95 + 0.05 * w),
                                    ),
                                    child: Image.asset(
                                      'assets/bunny_hoodie.webp',
                                      width: size * 0.82,
                                      height: size * 0.82,
                                      filterQuality: FilterQuality.medium,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Крупный пиксельный статус и строка под ним.
class _StatusLine extends StatelessWidget {
  final VpnState state;
  final String detail;
  const _StatusLine({required this.state, required this.detail});

  @override
  Widget build(BuildContext context) {
    final (word, color) = switch (state) {
      VpnState.connected => ('Защищён', hood),
      VpnState.connecting => ('Просыпается', ink),
      VpnState.error => ('Не вышло', bad),
      VpnState.disconnected => ('Спит', muted),
    };
    return Column(
      children: [
        Text(
          word.toUpperCase(),
          style: TextStyle(
            fontFamily: pixel,
            fontSize: 24,
            height: 1.2,
            color: color,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          detail,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 14,
            height: 20 / 14,
            color: muted,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

/// Большая кнопка как .btn.primary на сайте.
class _PixelBar extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool dark;
  const _PixelBar({required this.label, this.onTap, this.dark = false});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: dark ? btnDark : hood,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: dark ? btnDarkHover : hoodHover,
          onTap: onTap,
          child: SizedBox(
            height: 56,
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: ScaleTransition(
                    scale: Tween(begin: 0.92, end: 1.0).animate(a),
                    child: child,
                  ),
                ),
                child: Text(
                  label,
                  key: ValueKey(label),
                  style: TextStyle(
                    fontFamily: pixel,
                    fontSize: 13,
                    height: 1.2,
                    color: dark ? onDark : onHood,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BigButton extends StatelessWidget {
  final VpnState state;
  final VoidCallback onTap;
  const _BigButton({required this.state, required this.onTap});

  @override
  Widget build(BuildContext context) => _PixelBar(
    label: switch (state) {
      VpnState.connected => 'Выключить',
      VpnState.connecting => 'Подключаем…',
      VpnState.error => 'Ещё раз',
      VpnState.disconnected => 'Включить',
    },
    dark: state == VpnState.connected,
    onTap: state == VpnState.connecting ? null : onTap,
  );
}
