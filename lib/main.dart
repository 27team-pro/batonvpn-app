import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse, ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:url_launcher/url_launcher.dart';

import 'core/account.dart';
import 'core/system_proxy.dart';
import 'core/vless.dart';
import 'core/vpn_engine.dart';
import 'core/xray_config.dart';

const brandName = 'БатонVPN';
// Тема «Студия», как на сайте batonvpn.com: светлый тёплый фон,
// белые карточки с тонкой рамкой, оранжевый цвет худи Батона.
const bg = Color(0xFFF3F2F0);
const surface = Color(0xFFFFFFFF);
const line = Color(0xFFE1DFDB);
// Обводка плиток: тонкая и светлая, без теней.
const tileLine = Color(0xFFE6E3DE);
const ink = Color(0xFF141216);
const muted = Color(0xFF6F6A72);
const dim = Color(0xFF8C868F);
const btnDark = Color(0xFF141216);
const onDark = Color(0xFFF3F2F0);
const hood = Color(0xFFF97316);
const hoodHover = Color(0xFFFF8A33);
const onHood = Color(0xFF1B0D05);
const bad = Color(0xFFB42318);

const sans = 'Geist';
const mono = 'GeistMono';
const pixel = 'Tiny5';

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

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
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
      // Вариант плитки «Маршрут» для сравнения на скриншотах: ?rv=1…5.
      _rv = int.tryParse(Uri.base.queryParameters['rv'] ?? '') ?? 0;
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
    // Сначала пробуем аккаунт: сервер узнает компьютер и выдаст актуальные
    // ключи. Старый ключ, введённый вручную, мог перестать работать
    // (сменились SNI или ключи на сервере), и раньше он мешал получить
    // новые — приложение просто не подключалось.
    final raw = prefs.getString('servers') ?? '';
    try {
      final reg = await AccountApi.register();
      if (reg.isActiveNow || raw.trim().isEmpty) {
        _applyAccount(reg);
        return;
      }
    } catch (_) {}
    // Ручной режим: ключ введён вручную в настройках (если бэкенд недоступен
    // или аккаунт без доступа).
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

  /// Номер попытки подключения: растёт при каждом новом нажатии и отмене,
  /// чтобы старая попытка не перетёрла новое состояние.
  int _attempt = 0;

  Future<void> _toggle() async {
    if (state == VpnState.connecting) {
      // Повторное нажатие во время подключения отменяет его.
      _attempt++;
      await _disconnect();
      return;
    }
    if (state == VpnState.connected) {
      await _disconnect();
      return;
    }
    if (busyAccount) return;
    final my = ++_attempt;
    if (account == null && servers.isEmpty) {
      return; // сначала бонусный код
    } else if (account != null) {
      setState(() {
        state = VpnState.connecting;
        error = null;
      });
      // Свежие ключи, но не дольше нескольких секунд: если бэкенд
      // недоступен, подключаемся по сохранённым.
      await _refreshAccount(silent: true)
          .timeout(const Duration(seconds: 6), onTimeout: () {});
      if (my != _attempt) return;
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
    try {
      final myIp = await _connectWithRetry(my);
      if (my != _attempt) return;
      setState(() {
        state = VpnState.connected;
        ip = myIp;
        connectedAt = DateTime.now();
      });
      ticker?.cancel();
      ticker = Timer.periodic(
        const Duration(seconds: 1),
        (_) => mounted ? setState(() {}) : null,
      );
    } catch (e) {
      if (my != _attempt) return;
      await engine.stop();
      setState(() {
        state = VpnState.error;
        error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  /// Запускает Xray, если попытку за это время не отменили.
  Future<void> _startEngine(VlessServer server, int my) async {
    await engine.start(server);
    if (my != _attempt) {
      // Пока Xray поднимался, подключение отменили: не оставляем его работать,
      // если новая попытка не началась (она сама перезапустит Xray).
      if (state != VpnState.connecting) await engine.stop();
      throw Exception('Отменено');
    }
  }

  /// Запускает Xray и ждёт, пока через туннель откроется интернет.
  /// Новый ключ доходит до серверов не сразу (бывает до 20 секунд),
  /// а сеть после сна или смены Wi-Fi поднимается с задержкой, поэтому
  /// проверяем несколько раз, а по пути берём свежие ключи с сервера.
  Future<String> _connectWithRetry(int my) async {
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    var server = servers[selected];
    var refreshed = false;
    await _startEngine(server, my);
    for (var n = 0; ; n++) {
      final myIp = await VpnEngine.checkIp(attempt: n);
      if (myIp != null) return myIp;
      if (my != _attempt || !mounted) throw Exception('Отменено');
      if (DateTime.now().isAfter(deadline)) {
        throw Exception('Сервер не отвечает. Проверьте интернет.');
      }
      // После двух неудач спрашиваем бэкенд: вдруг ключи уже сменились.
      if (!refreshed && n >= 1 && account != null) {
        refreshed = true;
        await _refreshAccount(silent: true)
            .timeout(const Duration(seconds: 8), onTimeout: () {});
        if (my != _attempt) throw Exception('Отменено');
        final fresh = servers.elementAtOrNull(selected);
        if (fresh != null &&
            buildXrayConfig(fresh) != buildXrayConfig(server)) {
          server = fresh;
          await _startEngine(server, my);
          continue;
        }
      }
      await Future.delayed(Duration(seconds: math.min(1 + n, 4)));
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
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: line),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: line),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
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
                  borderRadius: BorderRadius.circular(14),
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
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: () {
                Navigator.pop(ctx);
                _addKey(ctrl.text);
              },
              child: const Text(
                'Сохранить',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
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

  /// Сколько дней доступа осталось (null, если ключ свой).
  int? get _daysLeft {
    final acc = account;
    if (acc == null) return null;
    return math.max(0, acc.expiresAt.difference(DateTime.now()).inHours ~/ 24);
  }

  @override
  Widget build(BuildContext context) {
    final code = needsCode;
    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 450),
                      switchInCurve: Curves.easeOutCubic,
                      transitionBuilder: (child, a) => FadeTransition(
                        opacity: a,
                        child: SlideTransition(
                          position: Tween(
                            begin: const Offset(0, 0.04),
                            end: Offset.zero,
                          ).animate(a),
                          child: child,
                        ),
                      ),
                      child: KeyedSubtree(
                        key: ValueKey(code),
                        child: code ? _codeView() : _mainView(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Бенто: главная плитка с Батоном, маршрут, время в сети и доступ.
  Widget _mainView() {
    final has = servers.isNotEmpty;
    final canPick =
        has &&
        servers.length > 1 &&
        (state == VpnState.disconnected || state == VpnState.error);
    final server = has ? _splitLabel(serverLabels[selected]).$2 : '';
    final on = state == VpnState.connected;
    final days = _daysLeft;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 5,
          child: _StatusTile(
            state: state,
            error: error,
            onTap: _toggle,
            mark: _menu,
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          flex: 4,
          child: _RouteTile(
            on: on,
            busy: state == VpnState.connecting,
            server: server,
            country:
                account?.servers
                    .where((s) => s.server != null)
                    .elementAtOrNull(selected)
                    ?.country ??
                '',
            ip: on ? ip : null,
            onTap: canPick ? () => _pickServer(context) : null,
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 100,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _OnlineTile(on: on, time: on ? _timer : '00:00:00'),
              ),
              const SizedBox(width: 12),
              Expanded(child: _AccessTile(days: days)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _codeView() {
    final expired = account != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _StatusTile(
            state: VpnState.disconnected,
            word: expired ? 'Пауза' : 'Спит',
            art: 'assets/baton_lock.webp',
            onTap: null,
            mark: _menu,
          ),
        ),
        const SizedBox(height: 20),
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
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: _activate,
          cursorColor: hood,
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
            isDense: true,
            contentPadding: const EdgeInsets.fromLTRB(0, 20, 22, 20),
            prefixIcon: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
              child: Container(
                width: 46,
                height: 46,
                decoration: const BoxDecoration(
                  color: Color(0xFFFFF1E6),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: const CustomPaint(
                  size: Size(20, 20),
                  painter: _KeyPainter(),
                ),
              ),
            ),
            prefixIconConstraints: const BoxConstraints(minHeight: 58),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(29),
              borderSide: BorderSide(color: codeError != null ? bad : tileLine),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(29),
              borderSide: BorderSide(
                color: codeError != null ? bad : hood,
                width: 1.5,
              ),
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
        _PillButton(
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
      ],
    );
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

  /// Меню прячется за круглым логотипом на главной плитке. Своя круглая
  /// кнопка вместо PopupMenuButton: у того подсветка при нажатии и наведении
  /// квадратная и вылезает за круг.
  Widget _menu(Widget child) => Builder(
    builder: (ctx) => Tooltip(
      message: 'Меню',
      child: Material(
        type: MaterialType.transparency,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => _showMenu(ctx),
          child: child,
        ),
      ),
    ),
  );

  Future<void> _showMenu(BuildContext anchor) async {
    final box = anchor.findRenderObject()! as RenderBox;
    final overlay = Overlay.of(anchor).context.findRenderObject()! as RenderBox;
    final topLeft = box.localToGlobal(
      Offset(0, box.size.height + 6),
      ancestor: overlay,
    );
    final v = await showMenu<String>(
      context: anchor,
      color: surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: line),
      ),
      position: RelativeRect.fromRect(
        topLeft & Size(box.size.width, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        if (account != null)
          const PopupMenuItem(
            value: 'refresh',
            child: Text('Обновить подписку'),
          ),
        if ((account?.supportUrl ?? '').isNotEmpty)
          const PopupMenuItem(value: 'support', child: Text('Поддержка')),
        const PopupMenuItem(value: 'key', child: Text('Ввести ключ вручную')),
      ],
    );
    if (!mounted) return;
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
  }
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

/// Оранжевая кнопка-пилюля с белым кружком и стрелкой.
class _PillButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  const _PillButton({required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    final busy = onTap == null;
    return Material(
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFFF9A4D), hood, Color(0xFFE2560B)],
            stops: [0, 0.55, 1],
          ),
        ),
        child: InkWell(
          onTap: onTap,
          hoverColor: Colors.white.withValues(alpha: 0.08),
          child: SizedBox(
            height: 58,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(26, 6, 6, 6),
              child: Row(
                children: [
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      layoutBuilder: (cur, prev) => Stack(
                        alignment: Alignment.centerLeft,
                        children: [...prev, ?cur],
                      ),
                      child: Text(
                        label,
                        key: ValueKey(label),
                        style: const TextStyle(
                          fontFamily: sans,
                          fontSize: 16,
                          height: 1,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  Container(
                    width: 46,
                    height: 46,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: hood,
                            ),
                          )
                        : const CustomPaint(
                            size: Size(20, 20),
                            painter: _ArrowPainter(),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Стрелка «вперёд» для кнопки-пилюли.
class _ArrowPainter extends CustomPainter {
  const _ArrowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 20;
    final p = Paint()
      ..color = hood
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4 * k
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(4 * k, 10 * k)
        ..lineTo(15.5 * k, 10 * k)
        ..moveTo(11 * k, 5 * k)
        ..lineTo(16 * k, 10 * k)
        ..lineTo(11 * k, 15 * k),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

/// Ключ для поля бонусного кода.
class _KeyPainter extends CustomPainter {
  const _KeyPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 20;
    final p = Paint()
      ..color = hood
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2 * k
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(Offset(6.5 * k, 10 * k), 3.6 * k, p);
    canvas.drawPath(
      Path()
        ..moveTo(10.1 * k, 10 * k)
        ..lineTo(17 * k, 10 * k)
        ..moveTo(14.5 * k, 10 * k)
        ..lineTo(14.5 * k, 13 * k)
        ..moveTo(17 * k, 10 * k)
        ..lineTo(17 * k, 12.5 * k),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

/// Белая плашка под подписью поверх карты.
class _Chip extends StatelessWidget {
  final Widget child;
  const _Chip({required this.child});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: surface,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: child,
    ),
  );
}

class _Label extends StatelessWidget {
  final String text;
  final Color color;
  final Widget? lead;
  const _Label(this.text, {this.color = muted, this.lead});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (lead != null) ...[lead!, const SizedBox(width: 7)],
      Text(
        text,
        style: TextStyle(
          fontSize: 14,
          height: 20 / 14,
          fontWeight: FontWeight.w500,
          color: color,
        ),
      ),
    ],
  );
}

/// Главная плитка: статус пиксельным шрифтом, Батон целиком и тумблер.
/// Выключено: белая, Батон серый и «спит». Включено: оранжевая, Батон в цвете.
class _StatusTile extends StatefulWidget {
  final VpnState state;
  final String? error;
  final String? word;
  final VoidCallback? onTap;

  /// Другой арт Батона в цвете вместо серого «спящего».
  final String? art;

  /// Оборачивает надпись BATON VPN (меню приложения).
  final Widget Function(Widget child)? mark;
  const _StatusTile({
    required this.state,
    this.error,
    this.word,
    required this.onTap,
    this.art,
    this.mark,
  });

  @override
  State<_StatusTile> createState() => _StatusTileState();
}

class _StatusTileState extends State<_StatusTile>
    with TickerProviderStateMixin {
  late final idle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
  )..repeat();
  late final hop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
  );

  @override
  void didUpdateWidget(_StatusTile old) {
    super.didUpdateWidget(old);
    if (widget.state == VpnState.connected && old.state != VpnState.connected) {
      hop.forward(from: 0);
    }
  }

  @override
  void dispose() {
    idle.dispose();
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
    final s = widget.state;
    final on = s == VpnState.connected;
    final busy = s == VpnState.connecting;
    final word =
        widget.word ??
        switch (s) {
          VpnState.connected => 'Защищён',
          VpnState.connecting => 'Просыпается',
          VpnState.error => 'Не вышло',
          VpnState.disconnected => 'Спит',
        };
    return TweenAnimationBuilder<double>(
      tween: Tween(end: on ? 1.0 : (busy ? 0.4 : 0.0)),
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeInOutCubic,
      builder: (context, w, _) {
        final fg = Color.lerp(ink, Colors.white, w)!;
        // Слово статуса с лёгким градиентом сверху вниз.
        final wordColors = switch (s) {
          VpnState.error => const [Color(0xFFE0483A), Color(0xFF8E1B12)],
          VpnState.disconnected => const [Color(0xFFC2BDB7), Color(0xFF6F6A72)],
          VpnState.connecting => const [Color(0xFF3A2A22), Color(0xFF9A3412)],
          VpnState.connected => [
            fg,
            Color.lerp(fg, const Color(0xFFFFD2A8), w)!,
          ],
        };
        return Material(
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: Color.lerp(
                tileLine,
                Colors.white.withValues(alpha: 0.5),
                w,
              )!,
            ),
          ),
          color: surface,
          child: Ink(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(surface, const Color(0xFFFF9A4D), w)!,
                  Color.lerp(surface, hood, w)!,
                  Color.lerp(surface, const Color(0xFFE2560B), w)!,
                ],
                stops: const [0, 0.55, 1],
              ),
            ),
            child: InkWell(
              // Во время подключения нажатие отменяет его.
              onTap: widget.onTap,
              child: LayoutBuilder(
                builder: (context, c) {
                  final bunny = math.min(c.maxHeight * 0.74, c.maxWidth * 0.6);
                  return Stack(
                    children: [
                      // Тёплый засвет из-под Батона у нижнего края.
                      Positioned(
                        left: -bunny * 0.2,
                        bottom: -bunny * 0.5,
                        width: bunny * 1.4,
                        height: bunny,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              colors: [
                                const Color(0xFFFFE6CC)
                                    .withValues(alpha: 0.75 * w),
                                const Color(0xFFFFE6CC).withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                      // Низ Батона мягко растворяется у края плитки.
                      Positioned.fill(
                        child: ShaderMask(
                          blendMode: BlendMode.dstIn,
                          shaderCallback: (r) => LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: const [
                              Colors.white,
                              Colors.white,
                              Color(0x00FFFFFF),
                            ],
                            stops: [0, 1 - 26 / r.height, 1 - 2 / r.height],
                          ).createShader(r),
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned(
                                left: 4,
                                // Батон стоит на нижнем краю плитки, без зазора.
                                bottom: -bunny * 0.08,
                                child: AnimatedBuilder(
                                  animation: Listenable.merge([idle, hop]),
                                  builder: (context, child) {
                                    final a = idle.value * 2 * math.pi;
                                    final jump = math.sin(hop.value * math.pi);
                                    return Transform.translate(
                                      offset: Offset(
                                        0,
                                        math.sin(a) * (1.5 + 3 * w) - jump * 14,
                                      ),
                                      child: child,
                                    );
                                  },
                                  child: widget.art != null
                                      ? Image.asset(
                                          widget.art!,
                                          width: bunny,
                                          height: bunny,
                                          filterQuality: FilterQuality.medium,
                                        )
                                      : Opacity(
                                          opacity: 0.5 + 0.5 * w,
                                          child: ColorFiltered(
                                            colorFilter: ColorFilter.matrix(
                                              _matrix(w, 1.02 - 0.02 * w),
                                            ),
                                            child: Image.asset(
                                              'assets/bunny_hoodie.webp',
                                              width: bunny,
                                              height: bunny,
                                              filterQuality:
                                                  FilterQuality.medium,
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Label(
                                'Статус',
                                color: Color.lerp(
                                  muted,
                                  Colors.white.withValues(alpha: 0.85),
                                  w,
                                )!,
                                lead: _StatusDot(state: s),
                              ),
                              const SizedBox(height: 12),
                              // Слова статуса сменяются плавно, а не скачком.
                              AnimatedSwitcher(
                                duration: const Duration(milliseconds: 260),
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                layoutBuilder: (cur, prev) => Stack(
                                  alignment: Alignment.centerLeft,
                                  children: [...prev, ?cur],
                                ),
                                child: FittedBox(
                                  key: ValueKey(word),
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: ShaderMask(
                                    blendMode: BlendMode.srcIn,
                                    shaderCallback: (r) => LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: wordColors,
                                    ).createShader(r),
                                    child: Text(
                                      word.toUpperCase(),
                                      maxLines: 1,
                                      style: const TextStyle(
                                        fontFamily: pixel,
                                        fontSize: 48,
                                        height: 1,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (s == VpnState.error && widget.error != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: SizedBox(
                                    width: c.maxWidth * 0.5,
                                    child: Text(
                                      widget.error!,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        height: 18 / 13,
                                        color: muted,
                                      ),
                                    ),
                                  ),
                                ),
                              const Spacer(),
                              if (widget.onTap != null)
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: _BentoSwitch(on: on, busy: busy, w: w),
                                ),
                            ],
                          ),
                        ),
                      ),
                      // Надпись BATON VPN вместо аватарки: тёмная на белой
                      // плитке, кремовая на оранжевой. За ней меню приложения.
                      Positioned(
                        top: 14,
                        right: 16,
                        // Белая надпись в кружке с закатным градиентом и кольцом.
                        child: (widget.mark ?? (Widget c) => c)(
                          Container(
                            width: 66,
                            height: 66,
                            padding: const EdgeInsets.all(4),
                            // Полупрозрачное кольцо вокруг круга, как у аватарки.
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white.withValues(alpha: 0.35),
                            ),
                            child: Container(
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                // Закат: сливочный, персиковый, розовый.
                                gradient: const LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Color(0xFFFFC27A),
                                    Color(0xFFFF9466),
                                    Color(0xFFF7679A),
                                  ],
                                ),
                              ),
                              // Белая надпись: картинка уже белая.
                              child: Image.asset(
                                'assets/wordmark.png',
                                width: 44,
                                semanticLabel: 'Батон VPN',
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _StatusDot extends StatelessWidget {
  final VpnState state;
  const _StatusDot({required this.state});

  @override
  Widget build(BuildContext context) {
    final c = switch (state) {
      VpnState.connected => const Color(0xFF7CF0A9),
      VpnState.connecting => const Color(0xFFFFE0C2),
      VpnState.error => bad,
      VpnState.disconnected => const Color(0xFFC9C5BF),
    };
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: c, shape: BoxShape.circle),
    );
  }
}

/// Большой тумблер внизу главной плитки.
class _BentoSwitch extends StatelessWidget {
  final bool on;
  final bool busy;
  final double w;
  const _BentoSwitch({required this.on, required this.busy, required this.w});

  @override
  Widget build(BuildContext context) {
    const width = 112.0, height = 58.0, knob = 48.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: BackdropFilter(
        // Матовое стекло на оранжевой плитке.
        filter: ImageFilter.blur(sigmaX: 12 * w, sigmaY: 12 * w),
        child: _switchBody(width, height, knob),
      ),
    );
  }

  Widget _switchBody(double width, double height, double knob) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(99),
        color: Color.lerp(
          const Color(0xFFECEAE6),
          Colors.white.withValues(alpha: 0.18),
          w,
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.6 * w)),
      ),
      child: Stack(
        children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutBack,
            // Внутри рамки по 4 px с обеих сторон.
            left: on ? width - knob - 6 : (busy ? (width - knob) / 2 - 1 : 4),
            top: (height - knob) / 2 - 1,
            child: Container(
              width: knob,
              height: knob,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.fromBorderSide(BorderSide(color: tileLine)),
              ),
              child: Center(
                child: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: hood,
                        ),
                      )
                    : AnimatedOpacity(
                        opacity: on ? 1 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: const PixelIcon(
                          PixelIcons.check,
                          size: 16,
                          color: hood,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Вариант подписей плитки «Маршрут» (0 — как сейчас), только для демо.
int _rv = 0;

/// Флаг полосами в прямоугольнике или круге.
void _paintFlag(Canvas canvas, Rect fr, String country, {bool round = false}) {
  final stripes = _RoutePainter._flags[country.toUpperCase()];
  if (stripes == null) return;
  final shape = round
      ? RRect.fromRectAndRadius(fr, Radius.circular(fr.height / 2))
      : RRect.fromRectAndRadius(fr, const Radius.circular(3));
  canvas.save();
  canvas.clipRRect(shape);
  final (vertical, colors) = stripes;
  for (var i = 0; i < colors.length; i++) {
    final r = vertical
        ? Rect.fromLTWH(
            fr.left + fr.width * i / colors.length,
            fr.top,
            fr.width / colors.length + 0.5,
            fr.height,
          )
        : Rect.fromLTWH(
            fr.left,
            fr.top + fr.height * i / colors.length,
            fr.width,
            fr.height / colors.length + 0.5,
          );
    canvas.drawRect(r, Paint()..color = Color(colors[i]));
  }
  canvas.restore();
  canvas.drawRRect(
    shape,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..color = ink.withValues(alpha: 0.14),
  );
}

class _Flag extends StatelessWidget {
  final String country;
  final double w, h;
  const _Flag(this.country, {this.w = 24, this.h = 16});
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size(w, h),
    painter: _FlagPainter(country),
  );
}

class _FlagPainter extends CustomPainter {
  final String country;
  _FlagPainter(this.country);
  @override
  void paint(Canvas canvas, Size size) =>
      _paintFlag(canvas, Offset.zero & size, country);
  @override
  bool shouldRepaint(_FlagPainter o) => o.country != country;
}

/// Крупная белая плашка верхнего ряда (варианты 1–5).
class _BigChip extends StatelessWidget {
  final Widget child;
  final bool pill;
  const _BigChip({required this.child, this.pill = false});
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: surface,
      borderRadius: BorderRadius.circular(pill ? 999 : 10),
    ),
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: pill ? 14 : 12, vertical: 6),
      child: child,
    ),
  );
}

const _big = TextStyle(
  fontSize: 16,
  height: 22 / 16,
  fontWeight: FontWeight.w500,
  color: ink,
);
const _bigIp = TextStyle(
  fontSize: 16,
  height: 22 / 16,
  color: muted,
  fontFeatures: [FontFeature.tabularFigures()],
);

/// Плитка «Маршрут»: карта точками и дуга от вас до сервера.
class _RouteTile extends StatefulWidget {
  final bool on;
  final bool busy;
  final String server;
  final String country;
  final String? ip;
  final VoidCallback? onTap;
  const _RouteTile({
    this.country = '',
    required this.on,
    required this.busy,
    required this.server,
    required this.ip,
    required this.onTap,
  });

  @override
  State<_RouteTile> createState() => _RouteTileState();
}

class _RouteTileState extends State<_RouteTile>
    with SingleTickerProviderStateMixin {
  late final flow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_RouteTile old) {
    super.didUpdateWidget(old);
    _sync();
  }

  /// Огонёк и пульс бегут только при подключении, иначе плитка стоит
  /// и не перерисовывается каждый кадр.
  void _sync() {
    if (widget.on || widget.busy) {
      if (!flow.isAnimating) flow.repeat();
    } else {
      flow.stop();
    }
  }

  @override
  void dispose() {
    flow.dispose();
    super.dispose();
  }

  Widget get _chevron => widget.onTap == null
      ? const SizedBox.shrink()
      : const Padding(
          padding: EdgeInsets.only(left: 8),
          child: PixelIcon(PixelIcons.chevron, size: 14, color: muted),
        );

  /// Верхний ряд и плашки поверх карты в вариантах 1–5.
  List<Widget> _overlay() {
    final ip = widget.ip;
    switch (_rv) {
      case 2:
        // Пилюли: «Маршрут» и IP с точкой «в сети».
        return [
          Positioned(
            left: 16,
            top: 14,
            right: 16,
            child: Row(
              children: [
                const _BigChip(pill: true, child: Text('Маршрут', style: _big)),
                const Spacer(),
                if (ip != null)
                  _BigChip(
                    pill: true,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            color: Color(0xFF22A35A),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(ip, style: _bigIp),
                      ],
                    ),
                  ),
                _chevron,
              ],
            ),
          ),
        ];
      case 3:
        // Одна широкая плашка-шапка: «Маршрут» слева, IP справа.
        return [
          Positioned(
            left: 14,
            top: 14,
            right: 14,
            child: Container(
              height: 46,
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Text(
                    'Маршрут',
                    style: TextStyle(
                      fontSize: 17,
                      height: 22 / 17,
                      fontWeight: FontWeight.w600,
                      color: ink,
                    ),
                  ),
                  const Spacer(),
                  if (ip != null) Text(ip, style: _bigIp),
                  _chevron,
                ],
              ),
            ),
          ),
        ];
      case 4:
        // Карточка назначения внизу: флаг, страна и IP.
        return [
          const Positioned(
            left: 16,
            top: 14,
            child: _BigChip(child: Text('Маршрут', style: _big)),
          ),
          if (widget.server.isNotEmpty)
            Positioned(
              left: 16,
              bottom: 14,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _Flag(widget.country, w: 30, h: 20),
                      const SizedBox(width: 12),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.server,
                            style: const TextStyle(
                              fontSize: 17,
                              height: 22 / 17,
                              fontWeight: FontWeight.w600,
                              color: ink,
                            ),
                          ),
                          Text(
                            ip ?? 'Не подключено',
                            style: const TextStyle(
                              fontSize: 14,
                              height: 18 / 14,
                              color: muted,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                      _chevron,
                    ],
                  ),
                ),
              ),
            ),
        ];
      default:
        // 1 и 5: те же места, плашки крупнее. В 5-м IP уходит к серверу.
        return [
          Positioned(
            left: 16,
            top: 14,
            right: 16,
            child: Row(
              children: [
                const _BigChip(child: Text('Маршрут', style: _big)),
                const Spacer(),
                if (ip != null && _rv == 1)
                  _BigChip(child: Text(ip, style: _bigIp)),
                // 6 и 7: вариант 1, IP выделен зелёным или оранжевым.
                if (ip != null && _rv == 6)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xFFDDF3E5),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: Color(0xFF1F9D55),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            ip,
                            style: _bigIp.copyWith(
                              color: const Color(0xFF14653A),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (ip != null && _rv == 7)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: hood,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Text(
                        ip,
                        style: _bigIp.copyWith(
                          color: surface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                _chevron,
              ],
            ),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    // Ровная светлая плитка, карта пикселями на всю её площадь.
    return Material(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Ink(
        color: bg,
        child: InkWell(
          onTap: widget.onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Карта рисуется один раз и не перерисовывается вместе с дугой.
              RepaintBoundary(
                child: CustomPaint(
                  size: Size.infinite,
                  isComplex: true,
                  painter: _RoutePainter(
                    w: 0,
                    t: 0,
                    server: widget.server,
                    country: widget.country,
                    mapOnly: true,
                  ),
                ),
              ),
              TweenAnimationBuilder<double>(
                tween: Tween(end: widget.on ? 1.0 : (widget.busy ? 0.5 : 0.0)),
                duration: const Duration(milliseconds: 700),
                builder: (context, w, _) => AnimatedBuilder(
                  animation: flow,
                  builder: (context, _) => CustomPaint(
                    size: Size.infinite,
                    painter: _RoutePainter(
                      w: w,
                      t: flow.value,
                      server: widget.server,
                      country: widget.country,
                      ip: widget.ip,
                    ),
                  ),
                ),
              ),
              if (_rv == 0) ...[
              Positioned(
                left: 18,
                top: 16,
                right: 18,
                child: Row(
                  children: [
                    // Подписи на белых плашках, чтобы не путались с пикселями.
                    const _Chip(child: _Label('Маршрут')),
                    const Spacer(),
                    if (widget.ip != null)
                      _Chip(
                        child: Text(
                          widget.ip!,
                          style: const TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            color: muted,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    if (widget.onTap != null)
                      const PixelIcon(
                        PixelIcons.chevron,
                        size: 12,
                        color: muted,
                      ),
                  ],
                ),
              ),
              ] else
                ..._overlay(),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoutePainter extends CustomPainter {
  final double w; // 0 выключено, 1 включено
  final double t; // бег штрихов по дуге
  final String server;
  final String country;
  final String? ip;

  /// true — только карта точками, false — только дуга, точки и подписи.
  final bool mapOnly;
  _RoutePainter({
    required this.w,
    required this.t,
    required this.server,
    required this.country,
    this.ip,
    this.mapOnly = false,
  });

  /// Европа сеткой 39×28 по настоящим контурам стран
  /// (долгота −12…46, широта 35…62): «#» суша.
  static const _eu = [
    '...........#########..#################',
    '...........#########...################',
    '...........##########...###############',
    '.....#......##.#####....###############',
    '....###.........###.#...###############',
    '....###......##.###...#################',
    '....###......#####....#################',
    '..##.###......#....####################',
    '..##..##.....##########################',
    '..##.####..############################',
    '..#..####..############################',
    '.....##################################',
    '........###############################',
    '......#################################',
    '.....##################################',
    '......#################################',
    '.......######################.##.######',
    '.......#####################..##.######',
    '.......##########.##########......#####',
    '..###########..###.########........####',
    '..########....#.##...######.........###',
    '..########.......##..############..####',
    '..######......#...##.###..#############',
    '..######......#....#..##..#############',
    '..######..........#...##..#############',
    '..#####..........##...##..#############',
    '....#....######............####.#######',
    '....##.#########........#.....#.#######',
  ];

  /// Где на сетке столица страны сервера и вы (Киев).
  static const _places = {
    'NL': (11, 9),
    'DE': (17, 9),
    'FR': (9, 13),
    'GB': (7, 10),
    'FI': (24, 1),
    'SE': (20, 2),
    'PL': (22, 10),
    'AT': (19, 14),
    'CH': (13, 15),
    'ES': (5, 22),
    'IT': (16, 20),
    'CZ': (17, 12),
    'LV': (24, 5),
    'LT': (25, 7),
    'EE': (24, 2),
    'RO': (25, 18),
    'TR': (27, 21),
  };
  static const _me = (28, 11);

  @override
  void paint(Canvas canvas, Size size) {
    const cols = 39, rows = 28;
    // Квадратные клетки на всю плитку, от края до края; лишнее обрезается.
    final cell0 = math.max(size.width / cols, size.height / rows);
    // По горизонтали маршрут посередине плитки.
    final from = _me, to = _places[country.toUpperCase()] ?? _places['NL']!;
    final midX = (from.$1 + to.$1) / 2 + 0.5;
    final area = Rect.fromLTWH(
      size.width / 2 - midX * cell0,
      // Опущена: сверху место под подписи, низ уходит за край.
      (size.height - cell0 * rows) / 2 + size.height * 0.16,
      cell0 * cols,
      cell0 * rows,
    );
    final cw = area.width / cols, ch = area.height / rows;
    Offset at((int, int) p) =>
        Offset(area.left + (p.$1 + .5) * cw, area.top + (p.$2 + .5) * ch);

    final me = at(_me);
    final srv = at(_places[country.toUpperCase()] ?? _places['NL']!);
    final ctrl = Offset(
      (me.dx + srv.dx) / 2,
      math.min(me.dy, srv.dy) - area.height * 0.45,
    );
    final arc = Path()
      ..moveTo(me.dx, me.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, srv.dx, srv.dy);
    final metric = arc.computeMetrics().first;
    // К краям плитки клетки тают и размываются.
    double edge(Offset c) {
      double ease(double v) {
        final x = v.clamp(0.0, 1.0);
        return x * x * (3 - 2 * x);
      }

      return ease(c.dx / (size.width * 0.2)) *
          ease((size.width - c.dx) / (size.width * 0.2)) *
          ease((c.dy - size.height * 0.12) / (size.height * 0.3)) *
          ease((size.height - c.dy) / (size.height * 0.28));
    }

    final cell = math.min(cw, ch);
    if (mapOnly) {
      _paintMap(canvas, cell, at, edge);
      return;
    }

    // Сплошная дуга на белой подложке, как в навигаторе.
    final arcColor = Color.lerp(const Color(0xFFB9B4AE), hood, w)!;
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..color = surface,
    );
    canvas.drawPath(
      arc,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = arcColor,
    );
    // Бегущий огонёк по дуге, когда VPN включён.
    final headPos = metric.getTangentForOffset(metric.length * t)!.position;
    canvas.drawCircle(
      headPos,
      5,
      Paint()..color = surface.withValues(alpha: w),
    );
    canvas.drawCircle(headPos, 3, Paint()..color = hood.withValues(alpha: w));

    void dot(Offset c, Color color) {
      canvas.drawCircle(c, 8.5, Paint()..color = surface);
      canvas.drawCircle(c, 5.5, Paint()..color = color);
    }

    dot(me, ink);
    // Пульс вокруг сервера, когда VPN включён.
    final pr = (t * 2) % 1;
    canvas.drawCircle(
      srv,
      9 + 12 * pr,
      Paint()..color = hood.withValues(alpha: 0.25 * w * (1 - pr)),
    );
    dot(srv, arcColor);

    void label(String text, Offset at, Color color, {String flag = ''}) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final stripes = _flags[flag.toUpperCase()];
      final fw = stripes == null ? 0.0 : 16.0, fh = 11.0, fg = fw > 0 ? 6.0 : 0;
      final full = fw + fg + tp.width;
      final box = Rect.fromLTWH(
        at.dx - full / 2 - 6,
        at.dy - 3,
        full + 12,
        tp.height + 6,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(6)),
        Paint()..color = surface,
      );
      if (stripes != null) {
        final fr = Rect.fromLTWH(box.left + 6, box.center.dy - fh / 2, fw, fh);
        canvas.save();
        canvas.clipRRect(RRect.fromRectAndRadius(fr, const Radius.circular(2)));
        final (vertical, colors) = stripes;
        for (var i = 0; i < colors.length; i++) {
          final r = vertical
              ? Rect.fromLTWH(
                  fr.left + fr.width * i / colors.length,
                  fr.top,
                  fr.width / colors.length + 0.5,
                  fr.height,
                )
              : Rect.fromLTWH(
                  fr.left,
                  fr.top + fr.height * i / colors.length,
                  fr.width,
                  fr.height / colors.length + 0.5,
                );
          canvas.drawRect(r, Paint()..color = Color(colors[i]));
        }
        canvas.restore();
        canvas.drawRRect(
          RRect.fromRectAndRadius(fr, const Radius.circular(2)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.5
            ..color = ink.withValues(alpha: 0.12),
        );
      }
      tp.paint(canvas, Offset(box.left + 6 + fw + fg, at.dy));
    }

    if (_rv != 0) {
      _bigLabels(canvas, me, srv);
      return;
    }
    label('Вы', me + const Offset(0, 12), muted);
    if (server.isNotEmpty) {
      label(server, srv + const Offset(0, 14), ink, flag: country);
    }
  }

  /// Крупные плашки «Вы» и страны с флагом (варианты 1–5).
  void _bigLabels(Canvas canvas, Offset me, Offset srv) {
    final pill = _rv == 2;
    final tail = _rv == 3;
    TextPainter tp(String t, double fs, FontWeight fw, Color c) => TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(
          fontSize: fs,
          height: 1.25,
          fontWeight: fw,
          color: c,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    void plate(
      Offset anchor, {
      required TextPainter main,
      TextPainter? sub,
      String flag = '',
    }) {
      final hasFlag = _flags.containsKey(flag.toUpperCase());
      final fw = !hasFlag ? 0.0 : (pill ? 18.0 : 22.0);
      final fh = pill ? 18.0 : 15.0;
      final gap = hasFlag ? 8.0 : 0.0;
      final px = pill ? 12.0 : 10.0, py = 6.0;
      final textW = math.max(main.width, sub?.width ?? 0);
      final w = px * 2 + fw + gap + textW;
      final h = py * 2 + main.height + (sub?.height ?? 0);
      final box = Rect.fromLTWH(anchor.dx - w / 2, anchor.dy, w, h);
      final r = pill ? h / 2 : (sub != null ? 12.0 : 9.0);
      final paint = Paint()..color = surface;
      if (tail) {
        // Уголок к точке.
        final cx = anchor.dx;
        canvas.drawPath(
          Path()
            ..moveTo(cx - 7, box.top + 1)
            ..lineTo(cx, box.top - 6)
            ..lineTo(cx + 7, box.top + 1)
            ..close(),
          paint,
        );
      }
      canvas.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(r)), paint);
      if (hasFlag) {
        final fy = sub == null
            ? box.center.dy - fh / 2
            : box.top + py + (main.height - fh) / 2;
        _paintFlag(
          canvas,
          Rect.fromLTWH(box.left + px, fy, fw, fh),
          flag,
          round: pill,
        );
      }
      final tx = box.left + px + fw + gap;
      main.paint(canvas, Offset(tx, box.top + py));
      sub?.paint(canvas, Offset(tx, box.top + py + main.height));
    }

    final drop = tail ? 16.0 : 13.0;
    plate(
      me + Offset(0, drop),
      main: tp('Вы', 15, FontWeight.w500, muted),
    );
    if (server.isEmpty || _rv == 4) return;
    plate(
      srv + Offset(0, drop + 2),
      main: tp(server, 16, FontWeight.w600, ink),
      sub: _rv == 5 && ip != null
          ? tp(ip!, 13, FontWeight.w400, muted)
          : null,
      flag: country,
    );
  }

  /// Европа точками: к краям плитки клетки тают и размываются.
  void _paintMap(
    Canvas canvas,
    double cell,
    Offset Function((int, int)) at,
    double Function(Offset) edge,
  ) {
    for (var y = 0; y < _eu.length; y++) {
      for (var x = 0; x < _eu[y].length; x++) {
        if (_eu[y].codeUnitAt(x) != 35) continue;
        final c = at((x, y));
        final e = edge(c);
        if (e <= 0.01) continue;
        final side = cell * 0.62;
        final paint = Paint()
          ..color = const Color(0xFFE0DCD6).withValues(alpha: e);
        if (e < 0.9) {
          paint.maskFilter = MaskFilter.blur(BlurStyle.normal, (1 - e) * 2.5);
        }
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: c, width: side, height: side),
            Radius.circular(side * 0.16),
          ),
          paint,
        );
      }
    }
  }

  /// Флаги из полос: (вертикальные ли, цвета).
  static const _flags = <String, (bool, List<int>)>{
    'NL': (false, [0xFFAE1C28, 0xFFFFFFFF, 0xFF21468B]),
    'DE': (false, [0xFF000000, 0xFFDD0000, 0xFFFFCE00]),
    'FR': (true, [0xFF0055A4, 0xFFFFFFFF, 0xFFEF4135]),
    'IT': (true, [0xFF009246, 0xFFFFFFFF, 0xFFCE2B37]),
    'AT': (false, [0xFFED2939, 0xFFFFFFFF, 0xFFED2939]),
    'PL': (false, [0xFFFFFFFF, 0xFFDC143C]),
    'EE': (false, [0xFF0072CE, 0xFF000000, 0xFFFFFFFF]),
    'LT': (false, [0xFFFDB913, 0xFF006A44, 0xFFC1272D]),
    'LV': (false, [0xFF9E3039, 0xFFFFFFFF, 0xFF9E3039]),
    'RO': (true, [0xFF002B7F, 0xFFFCD116, 0xFFCE1126]),
  };

  @override
  bool shouldRepaint(_RoutePainter o) =>
      o.w != w ||
      o.t != t ||
      o.server != server ||
      o.country != country ||
      o.ip != ip ||
      o.mapOnly != mapOnly;
}

/// Маленькая плитка: подпись и одно значение.
/// Плитка «В сети»: живая зелёная точка и время подключения.
class _OnlineTile extends StatelessWidget {
  final bool on;
  final String time;
  const _OnlineTile({required this.on, required this.time});

  @override
  Widget build(BuildContext context) => _FlatTile(
    color: bg,
    label: on ? 'В сети' : 'Не в сети',
    labelColor: muted,
    child: Text(
      time,
      maxLines: 1,
      style: TextStyle(
        fontSize: 30,
        height: 36 / 30,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.5,
        color: on ? ink : const Color(0xFFB9B4AE),
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}

/// Плитка «Доступ»: персиковая, сколько дней осталось и Батон в углу.
class _AccessTile extends StatelessWidget {
  final int? days;
  const _AccessTile({required this.days});

  @override
  Widget build(BuildContext context) {
    const brown = Color(0xFF9A3412);
    final d = days;
    return _FlatTile(
      color: const Color(0xFFFFE7D4),
      label: 'Доступ',
      labelColor: brown,
      art: 'assets/hourglass.webp',
      child: Text.rich(
        d == null
            ? const TextSpan(text: 'Свой ключ')
            : TextSpan(
                text: '$d ',
                children: [
                  TextSpan(
                    text: _daysWord(d),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0,
                      color: brown,
                    ),
                  ),
                ],
              ),
        maxLines: 1,
        style: const TextStyle(
          fontSize: 30,
          height: 36 / 30,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.8,
          color: brown,
        ),
      ),
    );
  }
}

/// Нижние плитки: ровная заливка без обводки и стекла, подпись, число и
/// строка под ним.
class _FlatTile extends StatelessWidget {
  final Color color;

  final String label;
  final Color labelColor;
  final String? art;
  final Widget child;
  const _FlatTile({
    required this.color,
    required this.label,
    required this.labelColor,
    this.art,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(20),
    child: DecoratedBox(
      decoration: BoxDecoration(color: color),
      child: Stack(
        children: [
          if (art != null)
            // Мягкий светлый засвет у нижнего края, за часами.
            const Positioned(
              right: -40,
              bottom: -70,
              width: 190,
              height: 140,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    colors: [Color(0xE6FFFFFF), Color(0x00FFFFFF)],
                  ),
                ),
              ),
            ),
          if (art != null)
            // Воксельные песочные часы в стиле Батона: стоят ниже края,
            // низ растворяется в засвете.
            Positioned(
              right: 14,
              top: 26,
              bottom: -26,
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (r) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: const [Colors.white, Colors.white, Color(0x00FFFFFF)],
                  stops: [0, 1 - 40 / r.height, 1 - 10 / r.height],
                ).createShader(r),
                child: Image.asset(art!, filterQuality: FilterQuality.medium),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w500,
                    color: labelColor,
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: child,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

String _daysWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  return m10 == 1 && m100 != 11
      ? 'день'
      : m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)
      ? 'дня'
      : 'дней';
}
