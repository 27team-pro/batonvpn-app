import 'dart:async';
import 'dart:io' show exit;
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse, ImageFilter;

import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:url_launcher/url_launcher.dart';

import 'core/account.dart';
import 'core/android_vpn.dart';
import 'core/ping.dart';
import 'core/system_proxy.dart';
import 'core/updater.dart';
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
// Фон экрана под плитками и плашки подписей на белой карте.
const page = Color(0xFFFAFAFA);
const plate = Color(0xFFFFFFFF);
// Плитки чуть темнее фона, чтобы не сливались с ним.
const tileFill = Color(0xCCFFFFFF);
const pageGradient = RadialGradient(
  center: Alignment.topLeft,
  radius: 1.3,
  colors: [Color(0xFFFFE3DC), Color(0xFFF7F7F8)],
);

// Системный шрифт: SF Pro на Mac, Segoe UI на Windows.
const String? sans = null;
const mono = 'GeistMono';
const pixel = 'Tiny5';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (_isAndroid) {
    // Окно рисуется под строкой состояния и жестовой панелью: значки тёмные.
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarContrastEnforced: false,
      ),
    );
  }
  // Если прошлый раз приложение закрыли без отключения, чистим прокси.
  await SystemProxy.disable();
  runApp(const BatonApp());
}

/// Android: VPN живёт в системной службе и продолжает работать,
/// когда окно приложения закрыто.
final bool _isAndroid =
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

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
        // Как в iOS/macOS: без «волн» Material при нажатии, только лёгкое
        // затемнение.
        splashFactory: NoSplash.splashFactory,
        splashColor: Colors.transparent,
        highlightColor: const Color(0x0F000000),
        hoverColor: const Color(0x08000000),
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
  // Промокод на главном экране (подарочные коды, например от Klinch): виден всегда.
  final promoCtrl = TextEditingController();
  bool busyPromo = false;
  String? promoError;
  // Запрос кода для входа на другом устройстве.
  bool busyLogin = false;
  String? codeError;
  Timer? refresher;
  String? subscriptionUrl;
  String? ip;
  String? error;

  /// Вкладка нижнего меню: 0 главная, 1 серверы, 2 режимы, 3 настройки.
  int tab = 0;
  bool get settings => tab == 3;

  /// Режим маршрута: умный (российские сайты напрямую из РФ) или всё
  /// через VPN.
  bool allThroughVpn = false;
  // Текущий и прошлый экран: от них зависит направление перехода.
  String _view = '';
  String _lastView = '';
  // Плитки главного экрана появляются лесенкой один раз за запуск, а не
  // при каждом возврате из настроек.
  bool _mainEntered = false;
  bool _precached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Картинки декодируются заранее, чтобы при первом показе экрана они
    // не «впрыгивали» через кадр после остального.
    if (_precached) return;
    _precached = true;
    for (final a in const [
      'assets/bunny_hoodie.webp',
      'assets/baton_paws.webp',
      'assets/baton_thumbs.webp',
      'assets/wordmark_flat.webp',
    ]) {
      precacheImage(AssetImage(a), context);
    }
  }

  bool welcome = false;
  DateTime? connectedAt;
  Timer? ticker;

  /// Номер новой сборки, если она вышла. Плашка «Есть новая версия».
  int? updateBuild;
  // Скрыта крестиком до следующего запуска.
  bool updateHidden = false;
  // Доля скачанного, пока идёт обновление.
  double? updateProgress;
  bool updateFailed = false;
  Timer? updateTimer;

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
      _load().then((_) => _adoptRunning());
      _checkUpdate();
      updateTimer = Timer.periodic(
        const Duration(hours: 3),
        (_) => _checkUpdate(),
      );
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
    if (!_isAndroid) engine.stop();
    ticker?.cancel();
    refresher?.cancel();
    updateTimer?.cancel();
    codeCtrl.dispose();
    promoCtrl.dispose();
    super.dispose();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    if (!_isAndroid) await engine.stop();
    return AppExitResponse.exit;
  }

  /// Для записи анимации дизайна в тестах.
  void debugDemo(String mode) => setState(() => _demo(mode));

  void _demo(String mode) {
    if (mode == 'welcome') {
      welcome = true;
      return;
    }
    if (mode == 'fresh') return;
    if (mode.startsWith('update')) {
      updateBuild = 999;
      if (mode == 'update-progress') updateProgress = 0.42;
      if (mode == 'update-failed') updateFailed = true;
      mode = 'off';
    }
    if (mode == 'account' || mode == 'promo-error') {
      tab = 3;
      if (mode == 'promo-error') {
        promoCtrl.text = 'BATON-7K2P';
        promoError = 'Такого кода нет. Проверьте, нет ли опечатки';
      }
    }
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
      'id': 1042,
      'devices': 1,
      'max_devices': 3,
      'support_url': 'https://t.me/vpnbaton_bot',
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
    allThroughVpn = prefs.getBool('all_through_vpn') ?? false;
    VpnEngine.allThroughVpn = allThroughVpn;
    final acc = await AccountApi.cached();
    // Без промокода приложение не пускает: приветствие с полем кода
    // показываем, пока у компьютера нет аккаунта.
    if (acc == null && mounted) setState(() => welcome = true);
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
      // Без кода сервер отдаёт только уже существующий аккаунт этого
      // компьютера (переустановили приложение). Нового не создаёт.
      final reg = await AccountApi.register();
      if (reg.isActiveNow || raw.trim().isEmpty) {
        if (welcome) unawaited(_finishWelcome());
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
    unawaited(_measure());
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
    unawaited(_measure());
  }

  Future<void> _refreshAccount({bool silent = false}) async {
    if (account == null) return;
    try {
      final acc = await AccountApi.refresh();
      if (acc == null) {
        // Сервер не знает аккаунт: показываем экран ввода кода.
        if (state == VpnState.connected) await _disconnect();
        if (mounted) {
          setState(() {
            account = null;
            servers = [];
            serverLabels = [];
          });
        }
        return;
      }
      _applyAccount(acc);
      // Подписка закончилась во время работы: отключаем.
      if (!acc.isActiveNow && state == VpnState.connected) {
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

  /// Промокод с главного экрана: добавляет дни к текущему аккаунту, VPN не трогает.
  Future<void> _redeemPromo(String code) async {
    code = code.trim();
    if (code.isEmpty || busyPromo) return;
    final before = account?.expiresAt;
    setState(() {
      busyPromo = true;
      promoError = null;
    });
    try {
      final acc = account == null
          ? await AccountApi.register(code)
          : await AccountApi.redeem(code);
      _applyAccount(acc, selected);
      promoCtrl.clear();
      FocusManager.instance.primaryFocus?.unfocus();
      if (welcome) unawaited(_finishWelcome());
      final now = DateTime.now();
      final from = before != null && before.isAfter(now) ? before : now;
      final added = (acc.expiresAt.difference(from).inHours / 24).round();
      _toast(
        added > 0
            ? 'Промокод принят: +$added дн. Доступ до ${_dateRu(acc.expiresAt)}'
            : 'Промокод принят',
      );
    } catch (e) {
      if (mounted) setState(() => promoError = '$e');
    } finally {
      if (mounted) setState(() => busyPromo = false);
    }
  }

  static String _dateRu(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

  Future<void> _openPay() async {
    final url = account?.payUrl ?? '';
    if (url.isEmpty) {
      _toast('Оплата скоро появится. Напишите нам, и мы продлим доступ.');
      return;
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  /// Android: окно открыли заново, а VPN всё это время работал в службе.
  Future<void> _adoptRunning() async {
    if (!_isAndroid || state == VpnState.connecting) return;
    if (!await engine.adoptRunning() || !mounted) return;
    if (state == VpnState.connected) return;
    setState(() {
      state = VpnState.connected;
      connectedAt = DateTime.now();
    });
    _startTicker();
    final myIp = await VpnEngine.checkIp();
    if (mounted && state == VpnState.connected) setState(() => ip = myIp);
  }

  void _startTicker() {
    ticker?.cancel();
    var n = 0;
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (_isAndroid && ++n % 5 == 0 && state == VpnState.connected) {
        _checkAndroidAlive();
      }
    });
  }

  /// Служба VPN могла остановиться сама (упал Xray, VPN выключили в системе).
  Future<void> _checkAndroidAlive() async {
    if (await AndroidVpn.isRunning() || !mounted) return;
    if (state != VpnState.connected) return;
    await _disconnect();
    if (!mounted) return;
    setState(() {
      state = VpnState.error;
      error = 'VPN отключился. Подключитесь снова.';
    });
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
      if (list.isEmpty) {
        if (!silent) _toast('В подписке пока нет серверов. Попробуйте позже.');
        return;
      }
      setState(() {
        servers = list;
        serverLabels = list.map((s) => s.name).toList();
        if (selected >= list.length) selected = 0;
      });
      await _save(body);
    } catch (_) {
      if (!silent) _toast('Не удалось обновить подписку. Проверьте интернет.');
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
    // «Самый быстрый»: если замеры устарели, меряем заново (недолго)
    // и подключаемся к тому, кто ответил быстрее.
    if (autoServer && servers.length > 1) {
      final at = _pingedAt;
      if (at == null || DateTime.now().difference(at).inSeconds > 60) {
        await _measure(force: true)
            .timeout(const Duration(seconds: 4), onTimeout: () {});
        if (my != _attempt) return;
      }
      _pickFastest();
    }
    try {
      final myIp = await _connectWithRetry(my);
      if (my != _attempt) return;
      setState(() {
        state = VpnState.connected;
        ip = myIp;
        connectedAt = DateTime.now();
      });
      _startTicker();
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

  Future<void> _checkUpdate() async {
    final b = await Updater.check();
    if (b != null && mounted && b != updateBuild) {
      setState(() {
        updateBuild = b;
        updateHidden = false;
      });
    }
  }

  /// Скачать и поставить новую версию. VPN выключается, приложение
  /// закрывается и открывается уже новым.
  Future<void> _update() async {
    if (updateProgress != null) return;
    if (_isAndroid) {
      // Android ставит APK сам: открываем скачивание, дальше — системное окно.
      await launchUrl(
        Uri.parse(Updater.downloadPage),
        mode: LaunchMode.externalApplication,
      );
      return;
    }
    setState(() {
      updateProgress = 0;
      updateFailed = false;
    });
    try {
      final file = await Updater.download((v) {
        if (mounted) setState(() => updateProgress = v);
      });
      await Updater.install(file);
      await engine.stop();
      await SystemProxy.disable();
      exit(0);
    } catch (_) {
      if (mounted) {
        setState(() {
          updateProgress = null;
          updateFailed = true;
        });
      }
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
              icon: const _SymIcon(CupertinoIcons.doc_on_clipboard),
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
    const tabViews = ['main', 'srv', 'mode', 'set'];
    final view = welcome ? 'welcome' : (code ? 'code' : tabViews[tab]);
    final tabs = !welcome && !code;
    if (view != _view) {
      _lastView = _view;
      _view = view;
    }
    return Scaffold(
      backgroundColor: _isMacGlass ? Colors.transparent : page,
      body: Stack(
        children: [
          const Positioned.fill(child: _Backdrop()),
          SafeArea(
            child: Padding(
              // На Маке заголовок окна прозрачный и лежит поверх: отступ под него.
              padding: EdgeInsets.fromLTRB(20, _isMacGlass ? 40 : 20, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AnimatedSize(
                    duration: const Duration(milliseconds: 420),
                    curve: _easeOut,
                    alignment: Alignment.topCenter,
                    child:
                        view == 'main' && updateBuild != null && !updateHidden
                        ? Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _UpdateBar(
                              progress: updateProgress,
                              failed: updateFailed,
                              onUpdate: _update,
                              onManual: () => launchUrl(
                                Uri.parse(Updater.downloadPage),
                                mode: LaunchMode.externalApplication,
                              ),
                              onClose: () =>
                                  setState(() => updateHidden = true),
                            ),
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          // Низ контента плавно тает: у скруглённых углов
                          // меню не торчит обрезанный край списка.
                          child: ShaderMask(
                            blendMode: BlendMode.dstIn,
                            shaderCallback: (r) => LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: const [
                                Color(0xFF000000),
                                Color(0xFF000000),
                                Color(0x00000000),
                              ],
                              stops: [
                                0,
                                tabs ? (1 - 46 / r.height).clamp(0.0, 1.0) : 1,
                                1,
                              ],
                            ).createShader(r),
                            child: _ViewSwitcher(
                              viewKey: view,
                              // Вкладки правее — сдвиг вправо, левее — влево;
                              // остальные смены экрана (приветствие, код) — мягкая.
                              dir: () {
                                final a = tabViews.indexOf(view);
                                final b = tabViews.indexOf(_lastView);
                                if (a < 0 || b < 0 || a == b) return 0;
                                return a > b ? 1 : -1;
                              }(),
                              child: welcome
                                  ? _welcomeView()
                                  : code
                                  ? _codeView()
                                  : switch (tab) {
                                      1 => _serversView(),
                                      2 => _modesView(),
                                      3 => _settingsView(),
                                      _ => _mainView(),
                                    },
                            ),
                          ),
                        ),
                        // Меню-капсула из стекла плавает над содержимым:
                        // списки прокручиваются под ним.
                        if (tabs)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: _TabBar(index: tab, onTap: _openTab),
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
    );
  }

  /// Главный экран в стиле Apple: плитка статуса, тёмная карта, два виджета.
  Widget _mainView() {
    final has = servers.isNotEmpty;
    final server = has ? _splitLabel(serverLabels[selected]).$2 : '';
    final on = state == VpnState.connected;
    final days = _daysLeft;
    final total = account == null
        ? 0
        : (account!.trial ? 90 : (days != null && days > 31 ? 365 : 30));
    // Окно можно сжимать: плитки уменьшаются по высоте, а если места совсем
    // мало, карта прячется, чтобы статус и виджеты не наезжали друг на друга.
    return Padding(
      padding: const EdgeInsets.only(bottom: _tabClear),
      child: LayoutBuilder(
        builder: (context, box) {
          final h = box.maxHeight;
          final heroH = (h * 0.36).clamp(176.0, 224.0);
          final tilesH = (h * 0.2).clamp(96.0, 112.0);
          final mapH = h - heroH - tilesH - 32;
          final showMap = mapH >= 120;
          final play = !_mainEntered;
          _mainEntered = true;
          final content = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: showMap ? heroH : math.max(heroH, h - tilesH - 16),
                child: _Rise(
                  play: play,
                  child: _HeroTile(state: state, error: error, onTap: _toggle),
                ),
              ),
              if (showMap) ...[
                const SizedBox(height: 16),
                Expanded(
                  child: _Rise(
                    play: play,
                    delay: 90,
                    child: _MapTile(
                      on: on,
                      busy: state == VpnState.connecting,
                      server: server,
                      country: _country,
                      pings: pings,
                      pingKey: has ? pingKey(servers[selected]) : '',
                      onPick: has ? () => _openTab(1) : null,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              SizedBox(
                height: tilesH,
                child: _Rise(
                  play: play,
                  delay: 180,
                  child: _StatsCard(
                    time: on ? _timer : '00:00:00',
                    timeOn: on,
                    days: days == null
                        ? 'Свой ключ'
                        : '$days ${_daysWord(days)}',
                    progress: days == null || total == 0
                        ? null
                        : (days / total).clamp(0.0, 1.0),
                  ),
                ),
              ),
            ],
          );
          // Совсем низкое окно: прокрутка вместо переполнения.
          final minH = heroH + tilesH + 16;
          if (h >= minH) return content;
          return SingleChildScrollView(
            child: SizedBox(height: minH, child: content),
          );
        },
      ),
    );
  }

  String get _country =>
      account?.servers
          .where((s) => s.server != null)
          .elementAtOrNull(selected)
          ?.country ??
      '';

  /// Настройки в стиле macOS: заголовок, карточка статуса, группы строк.
  Future<void> _finishWelcome() async {
    setState(() => welcome = false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('welcomed_v2', true);
  }

  /// Первый запуск: оранжевая плитка с наклонной надписью BATON VPN,
  /// Батон справа держится лапками за край белой карточки. В карточке
  /// заголовок, промокод за ссылкой со стрелкой и кнопка.
  Widget _welcomeView() {
    const accent = Color(0xFFF2600C);
    const radius = 28.0;
    // Белая карточка снизу. Под её верхними скруглениями видна плитка.
    final card = Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: radius,
          child: const ColoredBox(color: accent),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'VPN, который\nне видно',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: sans,
                  fontSize: 26,
                  height: 31 / 26,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Чтобы начать, введите промокод',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: sans,
                  fontSize: 15,
                  color: _sysSec,
                ),
              ),
              const SizedBox(height: 16),
              _welcomePromoField(),
              const SizedBox(height: 12),
              SizedBox(
                height: 52,
                child: FilledButton(
                  onPressed: busyPromo || promoCtrl.text.trim().isEmpty
                      ? null
                      : () => _redeemPromo(promoCtrl.text),
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: accent.withValues(alpha: 0.35),
                    disabledForegroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26),
                    ),
                  ),
                  child: busyPromo
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          'Начать пользоваться',
                          style: TextStyle(
                            fontFamily: sans,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const Positioned(
          left: -16,
          right: -16,
          top: -16,
          bottom: -16,
          child: ColoredBox(color: _welcomeBg),
        ),
        // Снизу вверх: карточка рисуется первой, плитка с Батоном поверх,
        // чтобы лапки лежали на карточке.
        Column(
          verticalDirection: VerticalDirection.up,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Rise(dy: 18, child: card),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final w = c.maxWidth;
                  final h = c.maxHeight;
                  // baton_paws.webp 700×777; ровный низ туловища на 95,8 %
                  // высоты, ниже него только лапки.
                  // Батон крупный, но уши не заходят на надпись (её низ
                  // примерно на 22 + 0,3·w от верха плитки).
                  final free = h - (22 + w * 0.3);
                  final bw = math.max(
                    w * 0.42,
                    math.min(w * 0.72, free * 700 / 777),
                  );
                  final bh = bw * 777 / 700;
                  final hang = bh * (1 - 0.958);
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(radius),
                            ),
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFFFF8A3D), accent],
                            ),
                          ),
                        ),
                      ),
                      // Надпись по центру плитки.
                      Positioned(
                        left: w * 0.18,
                        top: 22,
                        width: w * 0.64,
                        child: _Rise(
                          delay: 140,
                          dy: 14,
                          child: Transform.rotate(
                            angle: -0.12,
                            child: Image.asset(
                              'assets/wordmark_flat.webp',
                              semanticLabel: 'Батон VPN',
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 10,
                        bottom: -hang,
                        width: bw,
                        height: bh,
                        // Батон выглядывает из-за карточки последним.
                        child: _Rise(
                          delay: 260,
                          dy: 22,
                          ms: 900,
                          child: Image.asset('assets/baton_paws.webp'),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Поле промокода на приветствии: код и «Применить» в одной строке.
  Widget _welcomePromoField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
          decoration: BoxDecoration(
            color: const Color(0xFFFAF7F4),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: promoError != null ? bad : const Color(0xFFEDE7E1),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: promoCtrl,
                  textCapitalization: TextCapitalization.characters,
                  autocorrect: false,
                  enableSuggestions: false,
                  enabled: !busyPromo,
                  onSubmitted: _redeemPromo,
                  // Кнопка «Начать» включается, как только код введён.
                  onChanged: (_) => setState(() => promoError = null),
                  cursorColor: hood,
                  style: TextStyle(
                    fontFamily: sans,
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    color: ink,
                  ),
                  decoration: InputDecoration(
                    hintText: 'BATON-XXXX',
                    hintStyle: TextStyle(fontFamily: sans, color: _sysTer),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (promoError != null) ...[
          const SizedBox(height: 6),
          Text(
            promoError!,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, height: 18 / 13, color: bad),
          ),
        ],
      ],
    );
  }

  Widget _settingsView() {
    final on = state == VpnState.connected;
    final busy = state == VpnState.connecting;
    final has = servers.isNotEmpty;
    final server = has ? _splitLabel(serverLabels[selected]).$2 : '';
    final days = _daysLeft;
    final support = account?.supportUrl ?? '';
    return ListView(
      padding: const EdgeInsets.only(bottom: _tabClear + 8),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 4, 4, 14),
          child: Text(
            'Настройки',
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.8,
              color: ink,
            ),
          ),
        ),
        Material(
          color: Colors.white.withValues(alpha: 0.66),
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xCCFFFFFF), width: 1.2),
          ),
          child: InkWell(
            onTap: _toggle,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    clipBehavior: Clip.antiAlias,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFFF9A4D), hood],
                      ),
                    ),
                    // Батон целиком, с ушами, чуть опущен к низу круга.
                    child: Transform.translate(
                      offset: const Offset(0, 5),
                      child: Transform.scale(
                        scale: 0.94,
                        child: Image.asset(
                          'assets/bunny_hoodie.webp',
                          filterQuality: FilterQuality.medium,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          switch (state) {
                            VpnState.connected => 'Защищён',
                            VpnState.connecting => 'Просыпается',
                            VpnState.error => 'Не вышло',
                            VpnState.disconnected => 'Спит',
                          },
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          on ? 'Ваш адрес скрыт' : 'Ваш адрес виден сайтам',
                          style: const TextStyle(fontSize: 13, color: _sysSec),
                        ),
                      ],
                    ),
                  ),
                  _SysSwitch(on: on, busy: busy),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
        _SetGroup(
          caption: 'Подключение',
          rows: [
            _SetRow(
              icon: CupertinoIcons.globe,
              tint: hood,
              title: 'Страна',
              value: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _FlagChip(_country),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      server,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              onTap: has && servers.length > 1 && !on && !busy
                  ? () => _pickServer(context)
                  : null,
            ),
            _SetRow(
              icon: CupertinoIcons.arrow_right,
              tint: const Color(0xFF5E5CE6),
              title: 'Ваш IP',
              value: Text(
                on ? (ip ?? '—') : '—',
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            _SetRow(
              icon: CupertinoIcons.clock_fill,
              tint: _sysGreen,
              title: 'В сети',
              value: Text(
                on ? _timer : '00:00:00',
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        _SetGroup(
          caption: 'Подписка',
          rows: [
            _SetRow(
              icon: CupertinoIcons.star_fill,
              tint: const Color(0xFFFF9F0A),
              title: 'Тариф',
              value: Text(_planText),
            ),
            _SetRow(
              icon: CupertinoIcons.hourglass,
              tint: hood,
              title: 'Осталось',
              value: Text(
                days == null
                    ? 'Свой ключ'
                    : days <= 0
                    ? 'Доступ закончился'
                    : '$days ${_daysWord(days)}',
              ),
            ),
            if (account != null)
              _SetRow(
                icon: CupertinoIcons.calendar,
                tint: const Color(0xFFFF6482),
                title: 'Действует до',
                value: Text(Account.date(account!.expiresAt)),
              ),
            if (account != null)
              _SetRow(
                icon: CupertinoIcons.plus,
                tint: _sysGreen,
                title: 'Продлить',
                value: const Text('199 ₽ в месяц'),
                onTap: _openPay,
              ),
          ],
        ),
        const SizedBox(height: 22),
        _SetGroup(
          caption: 'Промокод',
          footnote: promoError == null
              ? 'Промокод добавит дни к доступу.'
              : null,
          footnoteError: promoError,
          rows: [_promoRow()],
        ),
        if (account != null) ...[
          const SizedBox(height: 22),
          _SetGroup(
            caption: 'Устройства',
            rows: [
              _SetRow(
                icon: CupertinoIcons.device_laptop,
                tint: const Color(0xFF0A84FF),
                title: 'В аккаунте',
                value: Text(
                  account!.devices == null
                      ? 'до ${account!.maxDevices}'
                      : '${account!.devices} из ${account!.maxDevices}',
                ),
              ),
              _SetRow(
                icon: CupertinoIcons.device_phone_portrait,
                tint: const Color(0xFF5E5CE6),
                title: 'Подключить ещё одно',
                onTap: busyLogin ? null : _showLoginCode,
                value: busyLogin
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: _sysSec,
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ],
        const SizedBox(height: 22),
        _SetGroup(
          caption: 'Помощь',
          rows: [
            if (support.isNotEmpty)
              _SetRow(
                icon: CupertinoIcons.chat_bubble_fill,
                tint: const Color(0xFF30B0C7),
                title: 'Написать в поддержку',
                onTap: () => launchUrl(
                  Uri.parse(support),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            if (account?.id != null)
              _SetRow(
                icon: CupertinoIcons.number,
                tint: const Color(0xFF8E8E93),
                title: 'Номер аккаунта',
                value: Text('${account!.id}'),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: '${account!.id}'));
                  _toast('Номер скопирован. Назовите его поддержке.');
                },
              ),
            if (account != null)
              _SetRow(
                icon: CupertinoIcons.arrow_clockwise,
                tint: const Color(0xFF8E8E93),
                title: 'Обновить подписку',
                onTap: () => _refreshAccount(),
              ),
            if (_isAndroid)
              _SetRow(
                icon: CupertinoIcons.doc_on_clipboard,
                tint: const Color(0xFF8E8E93),
                title: 'Скопировать журнал VPN',
                onTap: () async {
                  final text = await AndroidVpn.log();
                  await Clipboard.setData(ClipboardData(text: text));
                  _toast('Журнал скопирован. Отправьте его в поддержку.');
                },
              ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  /// «Пробный период» / «Месяц или год» / «Закончился».
  String get _planText {
    final a = account;
    if (a == null) return 'Свой ключ';
    if (!a.isActiveNow) return 'Закончился';
    return a.trial ? 'Пробный период' : 'Платный';
  }

  /// Поле промокода внутри группы настроек: ввод и «Применить».
  Widget _promoRow() => SizedBox(
    height: 46,
    child: Padding(
      padding: const EdgeInsets.only(left: 14, right: 6),
      child: Row(
        children: [
          Container(
            width: 29,
            height: 29,
            decoration: BoxDecoration(
              color: const Color(0xFFAF52DE),
              borderRadius: BorderRadius.circular(7),
            ),
            child: const _SymIcon(
              CupertinoIcons.ticket_fill,
              size: 17,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: promoCtrl,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              enableSuggestions: false,
              enabled: !busyPromo,
              onSubmitted: _redeemPromo,
              onChanged: (_) {
                if (promoError != null) setState(() => promoError = null);
              },
              cursorColor: hood,
              style: const TextStyle(fontSize: 15, color: ink),
              decoration: const InputDecoration(
                hintText: 'Введите код',
                hintStyle: TextStyle(color: _sysTer),
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: promoCtrl,
            builder: (context, v, _) {
              final ready = v.text.trim().isNotEmpty && !busyPromo;
              return busyPromo
                  ? const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 18),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: hood,
                        ),
                      ),
                    )
                  : TextButton(
                      onPressed: ready
                          ? () => _redeemPromo(promoCtrl.text)
                          : null,
                      style: TextButton.styleFrom(
                        foregroundColor: hood,
                        disabledForegroundColor: _sysTer,
                        textStyle: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Text('Применить'),
                    );
            },
          ),
        ],
      ),
    ),
  );

  /// Код для входа в этот аккаунт на другом компьютере.
  Future<void> _showLoginCode() async {
    setState(() => busyLogin = true);
    final String code;
    final int minutes;
    try {
      (code, minutes) = await AccountApi.loginCode();
    } catch (e) {
      if (mounted) _toast('$e');
      return;
    } finally {
      if (mounted) setState(() => busyLogin = false);
    }
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Код для другого устройства',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                color: ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Установите Батон на другом компьютере и введите этот код '
              'в поле промокода. Код работает $minutes минут.',
              style: const TextStyle(fontSize: 14, height: 1.4, color: _sysSec),
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 18),
              decoration: BoxDecoration(
                color: page,
                borderRadius: BorderRadius.circular(14),
              ),
              child: SelectableText(
                code,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 2,
                  color: ink,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                Navigator.pop(ctx);
                _toast('Код скопирован');
              },
              style: FilledButton.styleFrom(
                backgroundColor: hood,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
                textStyle: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('Скопировать'),
            ),
          ],
        ),
      ),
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

  // Пинг серверов: по адресу сервера — миллисекунды или null, если он не
  // ответил. Нет ключа — ещё не меряли.
  final pings = ValueNotifier<Map<String, int?>>({});
  DateTime? _pingedAt;
  Future<void>? _pinging;
  Timer? _pingTimer;

  /// Сам выбирает сервер с наименьшим пингом («Самый быстрый»). Включено,
  /// пока человек не выбрал страну руками.
  bool autoServer = true;
  bool _autoLoaded = false;

  /// Меряет пинг всех серверов. Без [force] не чаще раза в 30 секунд.
  /// Раз в две минуты замер повторяется сам, чтобы цифры не устаревали.
  Future<void> _measure({bool force = false}) {
    final at = _pingedAt;
    if (!force && at != null && DateTime.now().difference(at).inSeconds < 30) {
      return Future.value();
    }
    final running = _pinging;
    if (running != null) return running;
    final f = _doMeasure();
    _pinging = f;
    f.whenComplete(() {
      if (identical(_pinging, f)) _pinging = null;
    });
    return f;
  }

  Future<void> _doMeasure() async {
    if (!_autoLoaded) {
      final prefs = await SharedPreferences.getInstance();
      autoServer = prefs.getBool('auto_server') ?? true;
      _autoLoaded = true;
    }
    final list = [...servers];
    if (list.isEmpty) return;
    final res = await pingAll(list);
    if (!mounted) return;
    _pingedAt = DateTime.now();
    pings.value = res;
    _pickFastest();
    _pingTimer ??= Timer.periodic(const Duration(minutes: 2), (t) {
      if (!mounted) {
        t.cancel();
      } else if (state != VpnState.connecting) {
        _measure();
      }
    });
  }

  /// В режиме «Самый быстрый» переключает выбор на сервер с лучшим пингом.
  /// Во время подключения и в сети сервер не меняем.
  void _pickFastest() {
    if (!autoServer || servers.length < 2) return;
    if (state == VpnState.connected) return;
    final best = fastestIndex(servers, pings.value);
    if (best == null || best == selected) return;
    setState(() => selected = best);
    SharedPreferences.getInstance().then((p) => p.setInt('selected', best));
  }

  String _countryAt(int i) =>
      account?.servers
          .where((s) => s.server != null)
          .elementAtOrNull(i)
          ?.country ??
      '';

  void _openTab(int i) {
    if (i == 1) unawaited(_measure(force: true));
    setState(() => tab = i);
  }

  Future<void> _chooseServer(int? i) async {
    final auto = i == null;
    setState(() {
      autoServer = auto;
      if (!auto) selected = i;
    });
    _pickFastest();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_server', auto);
    await prefs.setInt('selected', selected);
  }

  Widget _pageTitle(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 14),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        color: ink,
      ),
    ),
  );

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
    child: Text(
      text,
      style: const TextStyle(fontSize: 13, height: 18 / 13, color: _sysSec),
    ),
  );

  /// Вкладка «Серверы»: «Самый быстрый» и страны с пингом. Пока VPN
  /// включён, страну не меняем: сначала выключить.
  Widget _serversView() {
    final locked = state == VpnState.connected || state == VpnState.connecting;
    return ListView(
      padding: const EdgeInsets.only(bottom: _tabClear + 8),
      children: [
        _pageTitle('Серверы'),
        _Card(
          child: ValueListenableBuilder(
            valueListenable: pings,
            builder: (ctx, map, _) {
              final best = fastestIndex(servers, map);
              return Column(
                children: [
                  _ServerRow(
                    leading: const _SymIcon(
                      CupertinoIcons.bolt_fill,
                      size: 20,
                      color: hood,
                    ),
                    title: 'Самый быстрый',
                    subtitle: best == null
                        ? 'Проверяем серверы'
                        : _splitLabel(serverLabels[best]).$2,
                    checked: autoServer,
                    dim: locked && !autoServer,
                    onTap: locked ? null : () => _chooseServer(null),
                  ),
                  for (var i = 0; i < servers.length; i++)
                    () {
                      final key = pingKey(servers[i]);
                      final known = map.containsKey(key);
                      final ms = map[key];
                      final down = known && ms == null;
                      final mine = !autoServer && i == selected;
                      return _ServerRow(
                        leading: _FlagChip(_countryAt(i)),
                        title: _splitLabel(serverLabels[i]).$2,
                        ping: _PingText(known: known, ms: ms),
                        dim: down || (locked && !mine),
                        checked: mine,
                        onTap: down || locked ? null : () => _chooseServer(i),
                      );
                    }(),
                ],
              );
            },
          ),
        ),
        if (locked) _note('Чтобы сменить страну, сначала выключите VPN.'),
      ],
    );
  }

  /// Вкладка «Режимы»: какие сайты идут через VPN.
  Widget _modesView() {
    final on = state == VpnState.connected || state == VpnState.connecting;
    Future<void> set(bool all) async {
      if (all == allThroughVpn) return;
      setState(() => allThroughVpn = all);
      VpnEngine.allThroughVpn = all;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('all_through_vpn', all);
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: _tabClear + 8),
      children: [
        _pageTitle('Режимы'),
        _Card(
          child: Column(
            children: [
              _ModeRow(
                icon: CupertinoIcons.sparkles,
                title: 'Умный',
                text:
                    'Банки, Госуслуги и российские сайты открываются '
                    'напрямую, если вы в России. Остальное через VPN.',
                checked: !allThroughVpn,
                onTap: () => set(false),
              ),
              _ModeRow(
                icon: CupertinoIcons.globe,
                title: 'Всё через VPN',
                text: 'Весь интернет идёт через сервер.',
                checked: allThroughVpn,
                onTap: () => set(true),
              ),
            ],
          ),
        ),
        if (on) _note('Новый режим включится при следующем подключении.'),
      ],
    );
  }

  void _pickServer(BuildContext context) {
    unawaited(_measure(force: true));
    Future<void> choose(BuildContext ctx, int? i) async {
      Navigator.pop(ctx);
      final auto = i == null;
      setState(() {
        autoServer = auto;
        if (!auto) selected = i;
      });
      _pickFastest();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_server', auto);
      await prefs.setInt('selected', selected);
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => ValueListenableBuilder(
        valueListenable: pings,
        builder: (ctx, map, _) {
          final best = fastestIndex(servers, map);
          return ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 12),
            children: [
              _ServerRow(
                leading: const _SymIcon(
                  CupertinoIcons.bolt_fill,
                  size: 20,
                  color: hood,
                ),
                title: 'Самый быстрый',
                subtitle: best == null
                    ? 'Проверяем серверы'
                    : _splitLabel(serverLabels[best]).$2,
                checked: autoServer,
                onTap: () => choose(ctx, null),
              ),
              for (var i = 0; i < servers.length; i++)
                () {
                  final key = pingKey(servers[i]);
                  final known = map.containsKey(key);
                  final ms = map[key];
                  final down = known && ms == null;
                  return _ServerRow(
                    leading: _FlagChip(_countryAt(i)),
                    title: _splitLabel(serverLabels[i]).$2,
                    ping: _PingText(known: known, ms: ms),
                    dim: down,
                    checked: !autoServer && i == selected,
                    onTap: down ? null : () => choose(ctx, i),
                  );
                }(),
            ],
          );
        },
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
            borderRadius: BorderRadius.circular(16),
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
                                // Справа место под кнопку меню, чтобы длинное
                                // слово («Просыпается») не залезало под него.
                                child: Padding(
                                  key: ValueKey(word),
                                  padding: const EdgeInsets.only(right: 40),
                                  child: FittedBox(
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
                      // Меню приложения: небольшая кнопка «⋯» вместо круга с лого.
                      Positioned(
                        top: 10,
                        right: 10,
                        child: (widget.mark ?? (Widget c) => c)(
                          SizedBox(
                            width: 40,
                            height: 40,
                            child: _SymIcon(
                              CupertinoIcons.ellipsis,
                              size: 24,
                              color: Color.lerp(muted, Colors.white, w),
                              semanticLabel: 'Меню',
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

class _RoutePainter extends CustomPainter {
  final double w; // 0 выключено, 1 включено
  final double t; // бег штрихов по дуге
  final String server;
  final String country;
  final ImageInfo? pin;

  /// true — только карта точками, false — только дуга, точки и подписи.
  final bool mapOnly;
  _RoutePainter({
    required this.w,
    required this.t,
    required this.server,
    required this.country,
    this.pin,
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
      (size.height - cell0 * rows) / 2 + size.height * 0.23,
      cell0 * cols,
      cell0 * rows,
    );
    final cw = area.width / cols, ch = area.height / rows;
    Offset at((int, int) p) =>
        Offset(area.left + (p.$1 + .5) * cw, area.top + (p.$2 + .5) * ch);

    // Вы всегда слева, сервер справа: линия читается слева направо.
    // Карта при этом условная, точки просто меняются местами.
    final a = at(_me);
    final b = at(_places[country.toUpperCase()] ?? _places['NL']!);
    final me = a.dx <= b.dx ? a : b;
    final srv = a.dx <= b.dx ? b : a;
    // Волна: вверх от вас, вниз и мягко вверх к серверу.
    final half = (srv.dx - me.dx) * 0.5;
    final arc = Path()
      ..moveTo(me.dx, me.dy)
      ..cubicTo(
        me.dx + half,
        me.dy - area.height * 0.35,
        srv.dx - half,
        srv.dy + area.height * 0.2,
        srv.dx,
        srv.dy,
      );
    final metric = arc.computeMetrics().first;
    final shown = arc;
    // К краям плитки клетки плавно тают.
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
      shown,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..color = surface,
    );
    canvas.drawPath(
      shown,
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

    _paintPin(canvas, me);
    // Пульс вокруг сервера, когда VPN включён.
    final pr = (t * 2) % 1;
    canvas.drawCircle(
      srv,
      9 + 12 * pr,
      Paint()..color = hood.withValues(alpha: 0.25 * w * (1 - pr)),
    );
    dot(srv, arcColor);

    final tileW = size.width;
    void label(
      String text,
      Offset at,
      Color color, {
      String flag = '',
      double size = 15,
      FontWeight weight = FontWeight.w500,
    }) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: size,
            height: 1.25,
            fontWeight: weight,
            color: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final stripes = _flags[flag.toUpperCase()];
      final fw = stripes == null ? 0.0 : 22.0,
          fh = 15.0,
          fg = fw > 0 ? 8.0 : 0.0;
      const px = 10.0, py = 6.0;
      final full = fw + fg + tp.width;
      // Плашка не вылезает за края плитки.
      final bw = full + px * 2;
      final left = (at.dx - bw / 2)
          .clamp(12.0, math.max(12.0, tileW - 12 - bw))
          .toDouble();
      final box = Rect.fromLTWH(left, at.dy - py, bw, tp.height + py * 2);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(9)),
        Paint()..color = plate,
      );
      if (stripes != null) {
        final fr = Rect.fromLTWH(box.left + px, box.center.dy - fh / 2, fw, fh);
        canvas.save();
        canvas.clipRRect(RRect.fromRectAndRadius(fr, const Radius.circular(3)));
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
          RRect.fromRectAndRadius(fr, const Radius.circular(3)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.75
            ..color = ink.withValues(alpha: 0.12),
        );
      }
      tp.paint(canvas, Offset(box.left + px + fw + fg, at.dy));
    }

    if (server.isNotEmpty) {
      label(
        server,
        srv - const Offset(0, 50),
        ink,
        flag: country,
        size: 16,
        weight: FontWeight.w600,
      );
    }
  }

  /// Точка «Вы»: оранжевая мишень с белым центром и мягким кругом,
  /// слева от неё стоит пиксельный Батон с айфоном.
  void _paintPin(Canvas canvas, Offset at) {
    canvas.drawCircle(at, 16, Paint()..color = hood.withValues(alpha: 0.14));
    canvas.drawCircle(at, 10.5, Paint()..color = surface);
    canvas.drawCircle(at, 7.5, Paint()..color = hood);
    canvas.drawCircle(at, 2.8, Paint()..color = surface);
    final img = pin?.image;
    if (img == null) return;
    const h = 46.0;
    final w = h * img.width / img.height;
    canvas.drawImageRect(
      img,
      Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      Rect.fromLTWH(at.dx - 14 - w, at.dy + 10 - h, w, h),
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  /// Европа точками: к краям плитки клетки плавно тают.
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
          ..color = const Color(0xFFEBEBEB).withValues(alpha: e);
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
      o.pin != pin ||
      o.mapOnly != mapOnly;
}

const _green = Color(0xFF1F9D55);

const _statLabel = TextStyle(
  fontSize: 14,
  height: 20 / 14,
  fontWeight: FontWeight.w500,
  color: muted,
);

Widget _statValue(String text, {Color color = ink, double size = 22}) => Text(
  text,
  maxLines: 1,
  style: TextStyle(
    // Системный шрифт (SF Pro на Маке), моноширинные цифры, как в
    // виджетах iOS.
    fontSize: size,
    height: 1.15,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.6,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  ),
);

String _daysWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  return m10 == 1 && m100 != 11
      ? 'день'
      : m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)
      ? 'дня'
      : 'дней';
}

// ---------------------------------------------------------------------------
// Экран в стиле Apple (7 дек 2026): оранжевая плитка с кнопкой питания,
// тёмная карта со стеклянными пилюлями, две плитки-виджета, настройки по «⋯».

const _welcomeBg = Color(0xFFFBF7F3);
const _sysSec = Color(0xFF6E6E73);
const _sysTer = Color(0xFFAEAEB2);
const _sysSep = Color(0x1F3C3C43);
const _sysFill = Color(0x1F787880);
const _sysGreen = Color(0xFF34C759);
const _brown = Color(0xFF9A3412);

/// Насыщенность s и яркость v одной матрицей.
List<double> _satMatrix(double s, double v) {
  const r = 0.2126, g = 0.7152, b = 0.0722;
  final i = 1 - s;
  return [
    (r * i + s) * v, g * i * v, b * i * v, 0, 0, //
    r * i * v, (g * i + s) * v, b * i * v, 0, 0,
    r * i * v, g * i * v, (b * i + s) * v, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

/// Флаг из полос, 20×14, со скруглением.
class _FlagChip extends StatelessWidget {
  final String country;
  const _FlagChip(this.country);
  // Скандинавские флаги: фон и крест, смещённый к древку.
  static const _crosses = {
    'SE': (0xFF006AA7, 0xFFFECC02),
    'FI': (0xFFFFFFFF, 0xFF002F6C),
    'DK': (0xFFC8102E, 0xFFFFFFFF),
    'NO': (0xFFBA0C2F, 0xFF00205B),
  };

  Widget _frame(Widget child) => Container(
    width: 20,
    height: 14,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(3),
      border: Border.all(color: const Color(0x1F000000), width: 0.5),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final cross = _crosses[country.toUpperCase()];
    if (cross != null) {
      final (bg, fg) = cross;
      return _frame(
        ColoredBox(
          color: Color(bg),
          child: Stack(
            children: [
              Positioned(
                left: 6,
                width: 3,
                top: 0,
                bottom: 0,
                child: ColoredBox(color: Color(fg)),
              ),
              Positioned(
                top: 5.5,
                height: 3,
                left: 0,
                right: 0,
                child: ColoredBox(color: Color(fg)),
              ),
            ],
          ),
        ),
      );
    }
    final f = _RoutePainter._flags[country.toUpperCase()];
    if (f == null) return const SizedBox.shrink();
    final (vertical, colors) = f;
    final stripes = [
      for (final c in colors)
        Expanded(
          child: ColoredBox(color: Color(c), child: const SizedBox.expand()),
        ),
    ];
    return _frame(
      vertical ? Row(children: stripes) : Column(children: stripes),
    );
  }
}

/// Верхняя плитка: кнопка питания, статус крупно, Батон справа.
class _HeroTile extends StatefulWidget {
  final VpnState state;
  final String? error;
  final VoidCallback onTap;
  const _HeroTile({
    required this.state,
    required this.error,
    required this.onTap,
  });
  @override
  State<_HeroTile> createState() => _HeroTileState();
}

class _HeroTileState extends State<_HeroTile> with TickerProviderStateMixin {
  // Пока подключаемся, Батон мягко покачивается; подключились — подпрыгнул.
  late final bob = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );
  late final amp = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );
  late final hop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
  );
  bool pressed = false;

  static final _hopY = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 0.0,
        end: -10.0,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 38,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: -10.0,
        end: 1.5,
      ).chain(CurveTween(curve: Curves.easeInCubic)),
      weight: 34,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.5,
        end: 0.0,
      ).chain(CurveTween(curve: Curves.easeOut)),
      weight: 28,
    ),
  ]);

  @override
  void initState() {
    super.initState();
    if (widget.state == VpnState.connecting) _startBob();
  }

  void _startBob() {
    if (_calm(context)) return;
    bob.repeat();
    amp.forward();
  }

  @override
  void didUpdateWidget(_HeroTile o) {
    super.didUpdateWidget(o);
    final busy = widget.state == VpnState.connecting;
    if (busy && o.state != VpnState.connecting) _startBob();
    if (!busy && o.state == VpnState.connecting) {
      amp.reverse().whenComplete(() {
        if (mounted && widget.state != VpnState.connecting) bob.stop();
      });
    }
    if (widget.state == VpnState.connected &&
        o.state != VpnState.connected &&
        !_calm(context)) {
      hop.forward(from: 0);
    }
  }

  @override
  void dispose() {
    bob.dispose();
    amp.dispose();
    hop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final error = widget.error;
    final onTap = widget.onTap;
    final on = s == VpnState.connected;
    final busy = s == VpnState.connecting;
    final word = switch (s) {
      VpnState.connected => 'Защищён',
      VpnState.connecting => 'Просыпается',
      VpnState.error => 'Не вышло',
      VpnState.disconnected => 'Спит',
    };
    final pill = switch (s) {
      VpnState.connected => 'VPN подключён',
      VpnState.connecting => 'Подключаемся',
      VpnState.error => 'Не подключился',
      VpnState.disconnected => 'VPN выключен',
    };
    final dot = switch (s) {
      VpnState.connected => const Color(0xFF6EE7A0),
      VpnState.connecting => Colors.white,
      VpnState.error => bad,
      VpnState.disconnected => _sysTer,
    };
    return LayoutBuilder(
      builder: (context, box) {
        // Батон по пояс, крупно, упирается в низ плитки. Уменьшается
        // вместе с окном, текст слева уступает ему место.
        final bh = math.min(box.maxHeight * 0.96, box.maxWidth * 0.46 / 0.97);
        final bw = bh * 523 / 540;
        final btn = (box.maxHeight * 0.3).clamp(52.0, 72.0);
        return TweenAnimationBuilder<double>(
          tween: Tween(end: on ? 1.0 : (busy ? 0.55 : 0.0)),
          duration: const Duration(milliseconds: 700),
          curve: _easeInOut,
          builder: (context, w, _) {
            final fg = Color.lerp(ink, Colors.white, w)!;
            // Плитка — тонированное стекло: выключен — белое, включён —
            // оранжевое, сквозь него чуть проступает фон.
            final glass = Material(
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
              color: Colors.transparent,
              child: Ink(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color.lerp(
                        Colors.white.withValues(alpha: 0.7),
                        const Color(0xEDFF9A4D),
                        w,
                      )!,
                      Color.lerp(
                        Colors.white.withValues(alpha: 0.56),
                        const Color(0xF2F2600C),
                        w,
                      )!,
                    ],
                  ),
                ),
                child: InkWell(
                  onTap: onTap,
                  onHighlightChanged: (v) => setState(() => pressed = v),
                  splashFactory: NoSplash.splashFactory,
                  highlightColor: Colors.black.withValues(alpha: 0.03),
                  child: Stack(
                    children: [
                      // Мягкий засвет за головой Батона: оранжевое худи не
                      // сливается с оранжевой плиткой.
                      Positioned(
                        right: -bw * 0.2,
                        top: -bh * 0.15,
                        width: bw * 1.4,
                        height: bh * 1.3,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                colors: [
                                  Colors.white.withValues(
                                    alpha: 0.10 + 0.26 * w,
                                  ),
                                  Colors.white.withValues(alpha: 0),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: -bw * 0.02,
                        bottom: 0,
                        width: bw,
                        height: bh,
                        child: AnimatedBuilder(
                          animation: Listenable.merge([bob, amp, hop]),
                          builder: (context, child) {
                            final y =
                                -3.5 *
                                    math.sin(bob.value * 2 * math.pi) *
                                    Curves.easeInOut.transform(amp.value) +
                                (hop.isAnimating
                                    ? _hopY.transform(hop.value)
                                    : 0);
                            return Transform.translate(
                              offset: Offset(0, y),
                              child: child,
                            );
                          },
                          child: ColorFiltered(
                            colorFilter: ColorFilter.matrix(
                              _satMatrix(w, 1.02 - 0.02 * w),
                            ),
                            child: Opacity(
                              opacity: 0.6 + 0.4 * w,
                              child: Image.asset(
                                'assets/baton_thumbs.webp',
                                fit: BoxFit.contain,
                                alignment: Alignment.bottomRight,
                                filterQuality: FilterQuality.medium,
                                gaplessPlayback: true,
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Низ плитки мягко размыт, Батон уходит в стекло, а не
                      // обрезается краем. Три слоя блюра дают плавный переход.
                      for (final (f, sigma) in const [
                        (0.24, 0.2),
                        (0.20, 0.4),
                        (0.16, 0.6),
                        (0.12, 0.8),
                        (0.08, 1.0),
                        (0.04, 1.2),
                      ])
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: box.maxHeight * f,
                          child: IgnorePointer(
                            child: ClipRect(
                              child: BackdropFilter(
                                filter: ImageFilter.blur(
                                  sigmaX: sigma,
                                  sigmaY: sigma,
                                ),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: box.maxHeight * 0.24,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Color.lerp(
                                    Colors.white.withValues(alpha: 0),
                                    const Color(0x00F2600C),
                                    w,
                                  )!,
                                  Color.lerp(
                                    Colors.white.withValues(alpha: 0.22),
                                    const Color(0x33F2600C),
                                    w,
                                  )!,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 20, 16, 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _PowerButton(state: s, w: w, size: btn),
                            const Spacer(),
                            Padding(
                              padding: EdgeInsets.only(right: bw * 0.9 - 16),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: _swap(
                                  key: word,
                                  Text(
                                    word,
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: 28,
                                      height: 1.1,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.8,
                                      color: switch (s) {
                                        VpnState.error => bad,
                                        VpnState.connecting => _brown,
                                        _ => fg,
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Container(
                              height: 30,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(15),
                                color: Color.lerp(
                                  _sysFill,
                                  Colors.white.withValues(alpha: 0.22),
                                  w,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 400),
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: dot,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _swap(
                                    key: pill,
                                    Text(
                                      pill,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: busy
                                            ? _brown
                                            : Color.lerp(
                                                _sysSec,
                                                Colors.white,
                                                w,
                                              ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (s == VpnState.error && error != null)
                              Padding(
                                padding: EdgeInsets.only(
                                  top: 6,
                                  right: bw * 0.55,
                                ),
                                child: Text(
                                  error,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    height: 16 / 12,
                                    color: _sysSec,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
            final tile = DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x14000000),
                    blurRadius: 30,
                    offset: Offset(0, 10),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                  child: CustomPaint(
                    foregroundPainter: const _GlassEdge(18),
                    child: glass,
                  ),
                ),
              ),
            );
            // Плитка чуть проседает под пальцем и мягко отпружинивает.
            return AnimatedScale(
              scale: pressed ? 0.97 : 1,
              duration: Duration(milliseconds: pressed ? 140 : 520),
              curve: pressed ? Curves.easeOut : _spring,
              child: tile,
            );
          },
        );
      },
    );
  }
}

/// Кнопка питания: белая на оранжевом, оранжевая на белом, крутилка при
/// подключении.
class _PowerButton extends StatelessWidget {
  final VpnState state;
  final double w;
  final double size;
  const _PowerButton({required this.state, required this.w, this.size = 52});
  @override
  Widget build(BuildContext context) {
    final busy = state == VpnState.connecting;
    // Цвет кнопки следует за цветом плитки, без резкого переключения на
    // середине: к «Просыпается» (w = 0,55) она уже белая.
    final lit = ((w - 0.15) / 0.35).clamp(0.0, 1.0);
    return Semantics(
      button: true,
      label: switch (state) {
        VpnState.connected => 'Выключить VPN',
        VpnState.connecting => 'Отменить подключение',
        VpnState.error => 'Повторить подключение',
        VpnState.disconnected => 'Включить VPN',
      },
      // Вокруг кнопки на оранжевой плитке — мягкая размытая дымка без
      // чёткого края, как свечение стекла у Apple.
      child: SizedBox(
        width: size + 16,
        height: size + 16,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (lit > 0)
              ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                child: Container(
                  width: size + 6,
                  height: size + 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.38 * lit),
                  ),
                ),
              ),
            _powerCore(busy, lit),
          ],
        ),
      ),
    );
  }

  Widget _powerCore(bool busy, double lit) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: Color.lerp(hood, Colors.white, lit),
      boxShadow: const [
        BoxShadow(
          color: Color(0x14000000),
          blurRadius: 10,
          offset: Offset(0, 3),
        ),
      ],
    ),
    alignment: Alignment.center,
    child: AnimatedSwitcher(
      duration: const Duration(milliseconds: 320),
      switchInCurve: _easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween(begin: 0.6, end: 1.0).animate(a),
          child: child,
        ),
      ),
      child: busy
          ? const SizedBox(
              key: ValueKey('spin'),
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: hood,
                strokeCap: StrokeCap.round,
              ),
            )
          : _SymIcon(
              CupertinoIcons.power,
              key: const ValueKey('icon'),
              size: size * 0.5,
              color: Color.lerp(Colors.white, const Color(0xFFF2600C), lit),
            ),
    ),
  );
}

/// Тёмная карта в духе Карт Apple: пиксели суши, дуга маршрута, внизу
/// стеклянные пилюли со страной и IP.
class _MapTile extends StatefulWidget {
  final bool on;
  final bool busy;
  final String server;
  final String country;
  final ValueNotifier<Map<String, int?>> pings;
  final String pingKey;
  final VoidCallback? onPick;
  const _MapTile({
    required this.on,
    required this.busy,
    required this.server,
    required this.country,
    required this.pings,
    required this.pingKey,
    required this.onPick,
  });
  @override
  State<_MapTile> createState() => _MapTileState();
}

/// Карта рассказывает, что происходит: пока подключаемся, по маршруту
/// бежит огонёк; подключились — маршрут прорисовывается до сервера,
/// и от точки расходится круг.
class _MapTileState extends State<_MapTile> with TickerProviderStateMixin {
  late final draw = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: widget.on ? 1 : 0,
  );
  late final comet = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  late final cometAmp = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );
  late final ping = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.busy) {
      comet.repeat();
      cometAmp.value = 1;
    }
  }

  @override
  void didUpdateWidget(_MapTile o) {
    super.didUpdateWidget(o);
    final calm = _calm(context);
    if (widget.busy && !o.busy && !calm) {
      comet.repeat();
      cometAmp.forward();
    } else if (!widget.busy && o.busy) {
      cometAmp.reverse().whenComplete(() {
        if (mounted && !widget.busy) comet.stop();
      });
    }
    if (widget.on && !o.on) {
      if (calm) {
        draw.value = 1;
      } else {
        draw.duration = const Duration(milliseconds: 900);
        draw.animateTo(1, curve: _easeInOut).whenComplete(() {
          if (mounted && widget.on) ping.forward(from: 0);
        });
      }
    } else if (!widget.on && o.on) {
      draw.duration = const Duration(milliseconds: 450);
      draw.animateBack(0, curve: Curves.easeIn);
    }
  }

  @override
  void dispose() {
    draw.dispose();
    comet.dispose();
    cometAmp.dispose();
    ping.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final server = widget.server;
    final country = widget.country;
    final onPick = widget.onPick;
    // Суша не меняется: рисуется один раз и кешируется, а размытая копия
    // не пересчитывается на каждом кадре анимации маршрута.
    final land = RepaintBoundary(
      child: CustomPaint(painter: _MapPainter(country: country, land: true)),
    );
    Widget fade(Alignment from, Alignment to, Widget child) => ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (r) => LinearGradient(
        begin: from,
        end: to,
        stops: const [0, 0.22, 0.78, 1],
        colors: const [
          Colors.transparent,
          Colors.black,
          Colors.black,
          Colors.transparent,
        ],
      ).createShader(r),
      child: child,
    );
    return _Glass(
      radius: 18,
      child: SizedBox.expand(
        child: SizedBox.expand(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Края карты плавно тают в белую плитку.
              fade(
                Alignment.centerLeft,
                Alignment.centerRight,
                fade(
                  Alignment.topCenter,
                  Alignment.bottomCenter,
                  Stack(
                    fit: StackFit.expand,
                    children: [
                      land,
                      AnimatedBuilder(
                        animation: Listenable.merge([
                          draw,
                          comet,
                          cometAmp,
                          ping,
                        ]),
                        builder: (context, _) => CustomPaint(
                          painter: _MapPainter(
                            country: country,
                            draw: draw.value,
                            comet: comet.value,
                            cometAmp: cometAmp.value,
                            ping: ping.isAnimating ? ping.value : 0,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 14,
                right: 14,
                bottom: 14,
                child: Row(
                  children: [
                    if (server.isNotEmpty)
                      Flexible(
                        child: _LightPill(
                          onTap: onPick,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _FlagChip(country),
                              const SizedBox(width: 8),
                              Text(server, maxLines: 1),
                              ValueListenableBuilder(
                                valueListenable: widget.pings,
                                builder: (context, map, _) {
                                  if (!map.containsKey(widget.pingKey)) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: _PingText(
                                      known: true,
                                      ms: map[widget.pingKey],
                                    ),
                                  );
                                },
                              ),
                              if (onPick != null) ...[
                                const SizedBox(width: 6),
                                const _SymIcon(
                                  CupertinoIcons.chevron_down,
                                  size: 20,
                                  color: Color(0xFF8E8E93),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Пинг сервера в списке и на карте: «42 мс» серым, недоступный — красным.
class _PingText extends StatelessWidget {
  final bool known;
  final int? ms;
  final bool dark;
  const _PingText({required this.known, required this.ms, this.dark = false});
  @override
  Widget build(BuildContext context) {
    final down = known && ms == null;
    return Text(
      !known
          ? '…'
          : down
          ? 'Недоступен'
          : '$ms мс',
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: down
            ? (dark ? const Color(0xFFFF6961) : bad)
            : const Color(0xFF8E8E93),
      ),
    );
  }
}

/// Строка в списке стран: флаг, название, пинг и галочка у выбранной.
class _ServerRow extends StatelessWidget {
  final Widget leading;
  final String title;
  final String? subtitle;
  final Widget? ping;
  final bool checked;
  final bool dim;
  final VoidCallback? onTap;
  const _ServerRow({
    required this.leading,
    required this.title,
    this.subtitle,
    this.ping,
    this.checked = false,
    this.dim = false,
    this.onTap,
  });
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(
        children: [
          SizedBox(width: 28, child: Center(child: leading)),
          const SizedBox(width: 12),
          Expanded(
            child: Opacity(
              opacity: dim ? 0.45 : 1,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: ink,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Color(0xFF8E8E93),
                      ),
                    ),
                ],
              ),
            ),
          ),
          ?ping,
          SizedBox(
            width: 28,
            child: checked
                ? const Align(
                    alignment: Alignment.centerRight,
                    child: PixelIcon(PixelIcons.check, size: 16, color: hood),
                  )
                : null,
          ),
        ],
      ),
    ),
  );
}

class _MapPainter extends CustomPainter {
  final String country;

  /// true — только суша (статичный слой), false — только маршрут и точки.
  final bool land;

  /// Доля маршрута, прорисованная оранжевым (0…1).
  final double draw;

  /// Где на маршруте огонёк (0…1) и насколько он виден.
  final double comet;
  final double cometAmp;

  /// Круг, расходящийся от сервера после подключения (0 — нет).
  final double ping;
  _MapPainter({
    required this.country,
    this.land = false,
    this.draw = 0,
    this.comet = 0,
    this.cometAmp = 0,
    this.ping = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const eu = _RoutePainter._eu;
    const cols = 39, rows = 28;
    // Карта заполняет плитку целиком (cover), без пустых полос сверху.
    final cell = math.max(size.width / cols, size.height / rows);
    final ox = (size.width - cols * cell) / 2;
    // Карта по центру, но северные страны (Швеция, Финляндия, Эстония)
    // не должны уезжать за верхний край: тогда сдвигаем карту вниз.
    final from =
        _RoutePainter._places[country.toUpperCase()] ??
        _RoutePainter._places['NL']!;
    final topRow = math.min(from.$2, _RoutePainter._me.$2) + 0.5;
    final oy = math.min(
      0.0,
      math.max((size.height - rows * cell) / 2, (2.5 - topRow) * cell),
    );
    Offset at((int, int) p) =>
        Offset(ox + (p.$1 + 0.5) * cell, oy + (p.$2 + 0.5) * cell);
    if (land) {
      final paint = Paint()..color = const Color(0xFFCFCFD8);
      final side = cell * 0.62;
      for (var y = 0; y < rows; y++) {
        for (var x = 0; x < cols; x++) {
          if (eu[y].codeUnitAt(x) != 35) continue;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(center: at((x, y)), width: side, height: side),
              Radius.circular(side * 0.5),
            ),
            paint,
          );
        }
      }
      return;
    }
    // Точки поменяны местами: «Вы» слева, сервер справа.
    final a = at(
      _RoutePainter._places[country.toUpperCase()] ??
          _RoutePainter._places['NL']!,
    );
    final b = at(_RoutePainter._me);
    // Дуга не вылезает за верх плитки: чем выше точки, тем она площе.
    final top = math.min(a.dy, b.dy);
    final lift = math.max(0.0, math.min(cell * 4, (top - 12) * 2));
    final ctrl = Offset((a.dx + b.dx) / 2, top - lift);
    // Маршрут идёт от «Вы» к серверу: огонёк и прорисовка бегут оттуда.
    final path = Path()
      ..moveTo(a.dx, a.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, b.dx, b.dy);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    // Серый маршрут всегда; оранжевый прорисовывается поверх от «Вы».
    canvas.drawPath(path, stroke..color = const Color(0xFFD1D1D6));
    final metric = path.computeMetrics().first;
    final len = metric.length;
    if (draw > 0) {
      canvas.drawPath(metric.extractPath(0, len * draw), stroke..color = hood);
    }
    // Огонёк: короткий хвост, яркая голова.
    if (cometAmp > 0) {
      final head = len * Curves.easeInOut.transform(comet);
      final tail = math.max(0.0, head - len * 0.28);
      final seg = metric.extractPath(tail, head);
      final tA = metric.getTangentForOffset(tail)?.position ?? a;
      final tB = metric.getTangentForOffset(head)?.position ?? a;
      if (tA != tB) {
        canvas.drawPath(
          seg,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..strokeCap = StrokeCap.round
            ..shader = LinearGradient(
              colors: [
                hood.withValues(alpha: 0),
                hood.withValues(alpha: cometAmp),
              ],
            ).createShader(Rect.fromPoints(tA, tB)),
        );
      }
      canvas.drawCircle(
        tB,
        4,
        Paint()..color = const Color(0xFFFFB27A).withValues(alpha: cometAmp),
      );
    }
    final route = Color.lerp(const Color(0xFFAEAEB2), hood, draw)!;
    if (ping > 0) {
      final e = Curves.easeOut.transform(ping);
      canvas.drawCircle(
        b,
        8 + 18 * e,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = hood.withValues(alpha: 0.6 * (1 - ping)),
      );
    }
    // Точка: цветная середина в белом кольце и мягкий ореол того же цвета.
    void pin(Offset c, Color color, double r) {
      canvas.drawCircle(
        c,
        r + 6,
        Paint()..color = color.withValues(alpha: 0.14),
      );
      canvas.drawCircle(c, r + 2.5, Paint()..color = Colors.white);
      canvas.drawCircle(c, r - 1, Paint()..color = color);
    }

    pin(a, Color.lerp(const Color(0xFFAEAEB2), hood, draw)!, 6);
    pin(b, route, 9);
    final tp = TextPainter(
      text: const TextSpan(
        text: 'Вы',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: Color(0xFF8E8E93),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, a + Offset(-tp.width / 2, 13));
  }

  @override
  bool shouldRepaint(_MapPainter o) =>
      o.country != country ||
      o.land != land ||
      (!land &&
          (o.draw != draw ||
              o.comet != comet ||
              o.cometAmp != cometAmp ||
              o.ping != ping));
}

/// Плашка над главным экраном: вышла новая версия.
class _UpdateBar extends StatelessWidget {
  final double? progress;
  final bool failed;
  final VoidCallback onUpdate;
  final VoidCallback onManual;
  final VoidCallback onClose;
  const _UpdateBar({
    required this.progress,
    required this.failed,
    required this.onUpdate,
    required this.onManual,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFFF2600C);
    final busy = progress != null;
    final pct = ((progress ?? 0) * 100).round();
    final sub = busy
        ? (pct >= 100 ? 'Устанавливаем…' : 'Скачиваем… $pct %')
        : failed
        ? 'Не получилось обновить'
        : 'Займёт меньше минуты';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Есть новая версия',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 2),
                _swap(
                  key: busy ? 'busy' : (failed ? 'fail' : 'idle'),
                  Text(
                    sub,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: failed ? bad : _sysSec,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (busy) ...[
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: progress),
                      duration: const Duration(milliseconds: 250),
                      builder: (context, v, _) => LinearProgressIndicator(
                        value: v,
                        minHeight: 4,
                        backgroundColor: _sysFill,
                        color: accent,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            height: 36,
            child: FilledButton(
              onPressed: busy ? null : (failed ? onManual : onUpdate),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: Colors.white,
                disabledBackgroundColor: _sysFill,
                disabledForegroundColor: _sysSec,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                shape: const StadiumBorder(),
              ),
              child: Text(
                failed ? 'Скачать' : 'Обновить',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          IconButton(
            onPressed: busy ? null : onClose,
            tooltip: 'Позже',
            icon: const _SymIcon(CupertinoIcons.xmark, size: 18),
            color: _sysSec,
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          ),
        ],
      ),
    );
  }
}

/// Строка списка настроек: цветная иконка, подпись, значение, стрелка.
class _SetRow extends StatelessWidget {
  final IconData icon;
  final Color tint;
  final String title;
  final Widget? value;
  final VoidCallback? onTap;
  const _SetRow({
    required this.icon,
    required this.tint,
    required this.title,
    this.value,
    this.onTap,
  });
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: SizedBox(
      height: 46,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            Container(
              width: 29,
              height: 29,
              decoration: BoxDecoration(
                color: tint,
                borderRadius: BorderRadius.circular(7),
              ),
              child: _SymIcon(icon, size: 18, color: Colors.white),
            ),
            const SizedBox(width: 12),
            Text(title, style: const TextStyle(fontSize: 14, color: ink)),
            const SizedBox(width: 16),
            // Значение занимает остаток строки и прижато вправо; длинное
            // обрезается многоточием, а не наезжает на подпись.
            Expanded(
              child: value == null
                  ? const SizedBox()
                  : Align(
                      alignment: Alignment.centerRight,
                      child: DefaultTextStyle(
                        style: const TextStyle(fontSize: 14, color: _sysSec),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        child: value!,
                      ),
                    ),
            ),
            if (onTap != null)
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: _SymIcon(
                  CupertinoIcons.chevron_right,
                  size: 20,
                  color: _sysTer,
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// Белая группа строк с тонкими разделителями.
class _SetGroup extends StatelessWidget {
  final String? caption;
  final List<Widget> rows;

  /// Пояснение под группой; [footnoteError] показывается вместо него красным.
  final String? footnote;
  final String? footnoteError;
  const _SetGroup({
    this.caption,
    required this.rows,
    this.footnote,
    this.footnoteError,
  });
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (caption != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Text(
            caption!,
            style: const TextStyle(fontSize: 12, color: _sysSec),
          ),
        ),
      _Glass(
        radius: 14,
        opacity: 0.62,
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0)
                  const Padding(
                    padding: EdgeInsets.only(left: 55),
                    child: Divider(height: 0.5, thickness: 0.5, color: _sysSep),
                  ),
                rows[i],
              ],
            ],
          ),
        ),
      ),
      if ((footnoteError ?? footnote) != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 0),
          child: Text(
            (footnoteError ?? footnote)!,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: footnoteError != null ? bad : _sysSec,
            ),
          ),
        ),
    ],
  );
}

/// Тумблер в стиле macOS/iOS: зелёный, когда включён.
class _SysSwitch extends StatelessWidget {
  final bool on;
  final bool busy;
  const _SysSwitch({required this.on, this.busy = false});
  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 280),
    curve: _easeInOut,
    width: 51,
    height: 31,
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      color: on ? _sysGreen : (busy ? const Color(0xFFFFB07A) : _sysFill),
    ),
    child: AnimatedAlign(
      duration: const Duration(milliseconds: 320),
      curve: _easeOut,
      alignment: on ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        width: 27,
        height: 27,
        decoration: const BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Color(0x26000000),
              blurRadius: 4,
              offset: Offset(0, 2),
            ),
          ],
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Движение. Одни кривые и длительности на всё приложение, чтобы анимации
// ощущались одинаково: вход — быстрый старт и мягкая посадка, смена
// состояния — плавно туда-обратно.

/// Вход и посадка элементов.
const _easeOut = Cubic(0.16, 1, 0.3, 1);

/// Пружина как в iOS: быстро разгоняется, чуть перелетает (на 2–3 %) и
/// мягко садится на место. Затухание 0,78 — как у системных переходов.
class _AppleSpring extends Curve {
  static const damping = 0.78;
  static const omega = 9.0;
  const _AppleSpring();
  @override
  double transformInternal(double t) {
    final wd = omega * math.sqrt(1 - damping * damping);
    final env = math.exp(-damping * omega * t);
    return 1 -
        env * (math.cos(wd * t) + damping * omega / wd * math.sin(wd * t));
  }
}

const _spring = _AppleSpring();

/// Смена цвета и состояния.
const _easeInOut = Cubic(0.65, 0, 0.35, 1);

/// Пользователь просил меньше движения в настройках системы.
bool _calm(BuildContext context) =>
    MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// Смена экранов без «двойной экспозиции»: старый экран быстро уходит,
/// новый появляется следом. В настройки и обратно — короткий сдвиг по
/// горизонтали, как в iOS.
class _ViewSwitcher extends StatefulWidget {
  final String viewKey;
  final int dir;
  final Widget child;
  const _ViewSwitcher({
    required this.viewKey,
    required this.dir,
    required this.child,
  });
  @override
  State<_ViewSwitcher> createState() => _ViewSwitcherState();
}

class _ViewSwitcherState extends State<_ViewSwitcher>
    with SingleTickerProviderStateMixin {
  late final c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  Widget? _old;
  String? _oldKey;
  int _dir = 0;

  bool _started = false;

  // Первое появление окна — как раскрытие iPhone Duo: интерфейс выходит
  // из размытия в фокус и чуть сжимается на место.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (_calm(context)) {
      c.value = 1;
    } else {
      c.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(_ViewSwitcher o) {
    super.didUpdateWidget(o);
    if (o.viewKey == widget.viewKey) return;
    _old = o.child;
    _oldKey = o.viewKey;
    _dir = widget.dir;
    if (_calm(context)) {
      c.value = 1;
      _old = null;
      return;
    }
    c.duration = Duration(milliseconds: _dir == 0 ? 460 : 380);
    c.forward(from: 0).whenComplete(() {
      if (mounted && c.value == 1) setState(() => _old = null);
    });
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  /// Одинаковая обёртка для старого и нового экрана, чтобы при смене
  /// роли (новый → старый) состояние внутри экрана не пересоздавалось.
  Widget _layer(String key, Widget child, bool old) => KeyedSubtree(
    key: ValueKey(key),
    child: IgnorePointer(
      ignoring: old,
      child: ExcludeSemantics(
        excluding: old,
        child: AnimatedBuilder(
          animation: c,
          builder: (context, child) {
            const shift = 28.0;
            final t = c.value;
            if (t == 1 && !old) return child!;
            if (old) {
              // Уходящий экран расфокусируется и тает.
              final k = (t / 0.45).clamp(0.0, 1.0);
              final fade = 1 - Curves.easeIn.transform(k);
              final dx = -_dir * shift * _easeInOut.transform(t);
              final s = _dir == 0 ? 1 - 0.02 * t : 1.0;
              return Opacity(
                opacity: fade,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 8 * k, sigmaY: 8 * k),
                  child: Transform.translate(
                    offset: Offset(dx, 0),
                    child: Transform.scale(scale: s, child: child),
                  ),
                ),
              );
            }
            // Новый экран вступает, когда старый почти ушёл: из размытия в
            // фокус, по ширине чуть растянут и пружиной садится на место.
            final k = ((t - 0.18) / 0.82).clamp(0.0, 1.0);
            final e = _spring.transform(k);
            final f = Curves.easeOut.transform(k);
            final dx = _dir * shift * (1 - e);
            final sx = _dir == 0 ? 1 + 0.045 * (1 - e) : 1.0;
            final sy = _dir == 0 ? 1 + 0.015 * (1 - e) : 1.0;
            final blur = 12 * (1 - f);
            Widget w = Transform.translate(
              offset: Offset(dx, 0),
              child: Transform(
                alignment: Alignment.center,
                transform: Matrix4.diagonal3Values(sx, sy, 1),
                child: child,
              ),
            );
            if (blur > 0.05) {
              w = ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                child: w,
              );
            }
            return Opacity(opacity: f, child: w);
          },
          child: RepaintBoundary(child: child),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    clipBehavior: Clip.none,
    children: [
      if (_old != null) _layer(_oldKey!, _old!, true),
      _layer(widget.viewKey, widget.child, false),
    ],
  );
}

/// Одноразовое появление: снизу вверх и из прозрачного, с задержкой.
class _Rise extends StatefulWidget {
  final Widget child;
  final int delay;
  final double dy;
  final bool play;
  final int ms;
  const _Rise({
    required this.child,
    this.delay = 0,
    this.dy = 12,
    this.play = true,
    this.ms = 700,
  });
  @override
  State<_Rise> createState() => _RiseState();
}

class _RiseState extends State<_Rise> with SingleTickerProviderStateMixin {
  late final c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: widget.ms),
  );
  Timer? _t;

  @override
  void initState() {
    super.initState();
    if (!widget.play) {
      c.value = 1;
    } else {
      _t = Timer(Duration(milliseconds: widget.delay), () {
        if (mounted) c.forward();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_calm(context)) {
      _t?.cancel();
      c.value = 1;
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, child) {
      final t = c.value;
      if (t == 1) return child!;
      return Opacity(
        opacity: Curves.easeOut.transform((t / 0.7).clamp(0.0, 1.0)),
        child: Transform.translate(
          offset: Offset(0, widget.dy * (1 - _easeOut.transform(t))),
          child: child,
        ),
      );
    },
    child: widget.child,
  );
}

/// Плавная смена текста: старый уходит вверх и гаснет, новый приходит снизу.
Widget _swap(
  Widget child, {
  Object? key,
  AlignmentGeometry align = Alignment.centerLeft,
}) => AnimatedSwitcher(
  duration: const Duration(milliseconds: 360),
  reverseDuration: const Duration(milliseconds: 220),
  switchInCurve: _easeOut,
  switchOutCurve: Curves.easeIn,
  layoutBuilder: (cur, prev) =>
      Stack(alignment: align, children: [...prev, ?cur]),
  transitionBuilder: (child, a) => FadeTransition(
    opacity: a,
    child: SlideTransition(
      position: Tween(
        // Новый текст приходит снизу, старый уходит вверх.
        begin: Offset(0, child.key == ValueKey(key) ? 0.25 : -0.25),
        end: Offset.zero,
      ).animate(a),
      child: child,
    ),
  ),
  child: KeyedSubtree(key: ValueKey(key), child: child),
);

// ---------------------------------------------------------------------------
// Главный экран по референсу (8 дек 2026), доведён по правилам Apple
// Liquid Glass: стекло только у элементов управления, которые плавают над
// содержимым (нижнее меню, плашка страны на карте). Карточки — обычный
// слой содержимого: ровные белые, без теней, на системном сером фоне.

const _warmBg = Color(0xFFF2F2F7);
const _peach = Color(0xFFFFEFE4);
const _accent = Color(0xFFF2600C);

/// Высота нижнего меню вместе с отступом над ним: столько оставляем
/// снизу у экранов, чтобы последний элемент не прятался под стеклом.
const _tabBarH = 76.0;

/// Скругление нижнего меню; плашка выбранной вкладки идёт параллельно
/// ему: радиус меньше на ширину отступа (5).
const _tabBarR = 22.0;
const _tabClear = _tabBarH + 16;

/// Белая карточка содержимого: крупное плавное скругление, без тени.
final _cardDeco = BoxDecoration(
  color: Colors.white,
  borderRadius: BorderRadius.circular(24),
);

class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});
  @override
  Widget build(BuildContext context) => _Glass(
    radius: 14,
    opacity: 0.62,
    child: Material(type: MaterialType.transparency, child: child),
  );
}

/// Liquid Glass по мотивам macOS 26: размытие того, что под панелью,
/// полупрозрачная заливка, блик по верхней кромке и светлый ободок,
/// который ярче сверху-слева, как от источника света. [tint] — цвет
/// стекла (белый для обычных панелей), [opacity] — насколько оно плотное.
class _Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final Color tint;
  final double opacity;
  final bool shadow;
  const _Glass({
    required this.child,
    required this.radius,
    this.tint = Colors.white,
    this.opacity = 0.6,
    this.shadow = true,
  });
  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        // Тень широкая и очень слабая: стекло чуть приподнято над фоном.
        boxShadow: shadow
            ? const [
                BoxShadow(
                  color: Color(0x0D000000),
                  blurRadius: 24,
                  offset: Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          // Как у Apple: фон под стеклом размыт и чуть насыщеннее.
          filter: ImageFilter.compose(
            outer: ColorFilter.matrix(_satMatrix(1.3, 1.0)),
            inner: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          ),
          child: CustomPaint(
            foregroundPainter: _GlassEdge(radius),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    tint.withValues(alpha: math.min(1, opacity + 0.08)),
                    tint.withValues(alpha: opacity - 0.06),
                  ],
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Блик и ободок стекла: сверху мягкий светлый отсвет, по краю тонкая
/// линия, яркая у верхнего левого угла и почти пропадающая к середине.
class _GlassEdge extends CustomPainter {
  final double radius;
  const _GlassEdge(this.radius);
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(
      rect.deflate(0.75),
      Radius.circular(radius - 0.75),
    );
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    canvas.restore();
    // Тонкий ободок: чуть ярче сверху слева и снизу справа, на боках почти
    // пропадает. Без внутренних бликов и теней, карточка остаётся плоской.
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.9),
            Colors.white.withValues(alpha: 0.3),
            Colors.white.withValues(alpha: 0.3),
            Colors.white.withValues(alpha: 0.7),
          ],
          stops: const [0, 0.35, 0.65, 1],
        ).createShader(rect),
    );
    // Едва заметная тёмная кромка снаружи: стекло читается на светлом.
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(radius)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5
        ..color = const Color(0x12000000),
    );
  }

  @override
  bool shouldRepaint(_GlassEdge o) => o.radius != radius;
}

/// Фон окна. На Маке под ним системный материал (NSVisualEffectView),
/// поэтому заливка полупрозрачная; на Windows — ровная. Поверх — два
/// мягких тёплых пятна: стеклу нужно, что размывать и преломлять.
class _Backdrop extends StatelessWidget {
  const _Backdrop();

  // Фон свой, непрозрачный: слева персик сверху и небо снизу, справа
  // лаванда сверху и сливки снизу, переходы плавные; поверх светлая дымка.
  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFFE9CF), Color(0xFFFFC5A3), Color(0xFFDCC4FF)],
            stops: [0, 0.45, 1],
          ),
        ),
      ),
      ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const LinearGradient(
          colors: [Color(0x00000000), Color(0xFF000000)],
          stops: [0.15, 0.95],
        ).createShader(r),
        child: const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerRight,
              end: Alignment.centerLeft,
              colors: [Color(0xFFFFD2B5), Color(0xFFE6D2FF)],
            ),
          ),
        ),
      ),
      const ColoredBox(color: Color(0xCCF2F2F7)),
    ],
  );
}

/// Мак: заголовок окна прозрачный, сверху нужен отступ; значки SF Symbols.
final bool _isMacGlass =
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// Стеклянная капсула со страной поверх карты.
class _LightPill extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _LightPill({required this.child, this.onTap});
  @override
  Widget build(BuildContext context) => _Press(scale: 0.96, child: _glass());

  Widget _glass() => _Glass(
    radius: 16,
    opacity: 0.7,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Center(
            widthFactor: 1,
            // В узком окне длинное «Нидерланды, Амстердам» не обрезается,
            // а чуть уменьшается целиком.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: DefaultTextStyle(
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: ink,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Два виджета рядом, как в «Здоровье»: время в сети и остаток доступа.
class _StatsCard extends StatelessWidget {
  final String time;
  final bool timeOn;
  final String days;
  final double? progress;
  const _StatsCard({
    required this.time,
    required this.timeOn,
    required this.days,
    required this.progress,
  });

  Widget _tile({
    required IconData icon,
    required String label,
    required Widget value,
    Widget? footer,
  }) => _Glass(
    radius: 18,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Подпись целиком: в узком окне уменьшается, а не обрезается.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _SymIcon(icon, size: 16, color: _accent),
                const SizedBox(width: 6),
                Text(
                  label,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                    color: _sysSec,
                  ),
                ),
              ],
            ),
          ),
          const Spacer(),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: value,
          ),
          ?footer,
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: _tile(
          icon: CupertinoIcons.clock_fill,
          label: 'Подключение',
          value: TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: timeOn ? ink : _sysTer),
            duration: const Duration(milliseconds: 500),
            curve: _easeInOut,
            builder: (context, c, _) =>
                _statValue(time, size: 22, color: c ?? ink),
          ),
        ),
      ),
      const SizedBox(width: 16),
      Expanded(
        child: _tile(
          icon: CupertinoIcons.calendar,
          label: 'Доступ',
          value: _statValue(days, size: 22, color: _accent),
          footer: progress == null
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: progress!),
                      duration: const Duration(milliseconds: 900),
                      curve: _easeOut,
                      builder: (context, v, _) => LinearProgressIndicator(
                        value: v,
                        minHeight: 6,
                        borderRadius: BorderRadius.circular(3),
                        backgroundColor: const Color(0xFFEFEFF4),
                        color: _accent,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    ],
  );
}

/// Нижнее меню как в iOS 26: одна стеклянная капсула, у выбранной вкладки
/// внутри светлая подложка, значок и подпись оранжевые.
class _TabBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  const _TabBar({required this.index, required this.onTap});

  static const _items = [
    (CupertinoIcons.house_fill, CupertinoIcons.house, 'Главная'),
    (CupertinoIcons.globe, CupertinoIcons.globe, 'Серверы'),
    (
      CupertinoIcons.slider_horizontal_3,
      CupertinoIcons.slider_horizontal_3,
      'Режимы',
    ),
    (CupertinoIcons.gear_alt_fill, CupertinoIcons.gear_alt, 'Настройки'),
  ];

  @override
  Widget build(BuildContext context) => _Glass(
    radius: _tabBarR,
    opacity: 0.55,
    child: SizedBox(
      height: _tabBarH,
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth / _items.length;
            return Stack(
              children: [
                // Подсветка выбранной вкладки — капля стекла: перетекает к
                // новой вкладке пружиной, в пути растягивается и светлеет.
                TweenAnimationBuilder<double>(
                  tween: Tween(end: index.toDouble()),
                  duration: Duration(milliseconds: _calm(context) ? 0 : 620),
                  curve: _spring,
                  builder: (context, x, _) {
                    final d = (x - x.roundToDouble()).abs() * 2; // 0..1
                    final grow = w * 0.35 * d;
                    return Positioned(
                      left: x * w - grow / 2,
                      top: 2 * d,
                      bottom: 2 * d,
                      width: w + grow,
                      child: _TabDrop(travel: d),
                    );
                  },
                ),
                Row(
                  children: [
                    for (var i = 0; i < _items.length; i++)
                      Expanded(child: _tabItem(i)),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _tabItem(int i) => Semantics(
    button: true,
    selected: i == index,
    label: _items[i].$3,
    child: _Press(
      onTap: () => onTap(i),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _SymIcon(
            i == index ? _items[i].$1 : _items[i].$2,
            size: 24,
            color: i == index ? _accent : ink,
          ),
          const SizedBox(height: 5),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 260),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.1,
                  color: i == index ? _accent : ink,
                ),
                child: Text(_items[i].$3, maxLines: 1),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Капля под выбранной вкладкой. На месте — лёгкая серая подложка, в пути
/// превращается в прозрачную линзу со светлой кромкой.
class _TabDrop extends StatelessWidget {
  final double travel;
  const _TabDrop({required this.travel});
  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(_tabBarR - 5);
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: r,
          color: Color.lerp(
            const Color(0x0F000000),
            Colors.white.withValues(alpha: 0.55),
            travel,
          ),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.9 * travel),
            width: 1,
          ),
          boxShadow: travel > 0.01
              ? [
                  BoxShadow(
                    color: Color.fromRGBO(0, 0, 0, 0.08 * travel),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
      ),
    );
  }
}

/// Нажатие как в iOS: элемент чуть проседает и пружиной возвращается.
class _Press extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  const _Press({required this.child, this.onTap, this.scale = 0.92});
  @override
  State<_Press> createState() => _PressState();
}

class _PressState extends State<_Press> {
  bool down = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
    child: Listener(
      onPointerDown: (_) => setState(() => down = true),
      onPointerUp: (_) => setState(() => down = false),
      onPointerCancel: (_) => setState(() => down = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: down && !_calm(context) ? widget.scale : 1,
          duration: Duration(milliseconds: down ? 120 : 520),
          curve: down ? Curves.easeOut : _spring,
          child: widget.child,
        ),
      ),
    ),
  );
}

/// Строка выбора режима: иконка, название, пояснение, галочка.
class _ModeRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String text;
  final bool checked;
  final VoidCallback onTap;
  const _ModeRow({
    required this.icon,
    required this.title,
    required this.text,
    required this.checked,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: checked ? _peach : const Color(0xFFF2F2F7),
              borderRadius: BorderRadius.circular(10),
            ),
            child: _SymIcon(icon, size: 20, color: checked ? _accent : _sysSec),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    color: _sysSec,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 28,
            child: checked
                ? const Align(
                    alignment: Alignment.centerRight,
                    child: _SymIcon(
                      CupertinoIcons.checkmark,
                      size: 20,
                      color: _accent,
                    ),
                  )
                : null,
          ),
        ],
      ),
    ),
  );
}

/// Значок SF Symbols. На Маке берётся настоящий системный значок (как в
/// приложениях Apple), на Windows и в вебе — похожий из CupertinoIcons.
final Map<IconData, String> _sf = {
  CupertinoIcons.arrow_clockwise: 'arrow.clockwise',
  CupertinoIcons.arrow_right: 'arrow.right',
  CupertinoIcons.bolt_fill: 'bolt.fill',
  CupertinoIcons.calendar: 'calendar',
  CupertinoIcons.chat_bubble_fill: 'bubble.left.fill',
  CupertinoIcons.checkmark: 'checkmark',
  CupertinoIcons.chevron_down: 'chevron.down',
  CupertinoIcons.chevron_right: 'chevron.right',
  CupertinoIcons.clock_fill: 'clock.fill',
  CupertinoIcons.device_laptop: 'laptopcomputer',
  CupertinoIcons.device_phone_portrait: 'iphone',
  CupertinoIcons.doc_on_clipboard: 'doc.on.clipboard',
  CupertinoIcons.ellipsis: 'ellipsis',
  CupertinoIcons.gear_alt: 'gearshape',
  CupertinoIcons.gear_alt_fill: 'gearshape.fill',
  CupertinoIcons.globe: 'globe',
  CupertinoIcons.hourglass: 'hourglass',
  CupertinoIcons.house: 'house',
  CupertinoIcons.house_fill: 'house.fill',
  CupertinoIcons.number: 'number',
  CupertinoIcons.plus: 'plus',
  CupertinoIcons.power: 'power',
  CupertinoIcons.slider_horizontal_3: 'slider.horizontal.3',
  CupertinoIcons.sparkles: 'sparkles',
  CupertinoIcons.star_fill: 'star.fill',
  CupertinoIcons.ticket_fill: 'ticket.fill',
  CupertinoIcons.xmark: 'xmark',
};

const _sfChannel = MethodChannel('baton/sf');
final _sfCache = <String, Future<Uint8List?>>{};
// Уже полученные значки: показываем сразу, без пустого кадра.
final _sfReady = <String, Uint8List?>{};

Future<Uint8List?> _sfPng(String name, double size) {
  final k = '$name@$size';
  return _sfCache[k] ??= _sfChannel
      .invokeMethod<Map>('png', {
        'name': name,
        'size': size,
        'weight': size >= 20 ? 'medium' : 'regular',
      })
      .then((m) => _sfReady[k] = m?['png'] as Uint8List?)
      .catchError((_) => _sfReady[k] = null);
}

class _SymIcon extends StatelessWidget {
  final IconData icon;
  final double? size;
  final Color? color;
  final String? semanticLabel;
  const _SymIcon(
    this.icon, {
    super.key,
    this.size,
    this.color,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final sz = size ?? theme.size ?? 24;
    final c = color ?? theme.color ?? ink;
    final name = _isMacGlass ? _sf[icon] : null;
    final fallback = Icon(
      icon,
      size: sz,
      color: c,
      semanticLabel: semanticLabel,
    );
    if (name == null) return fallback;
    final pt = (sz * 0.82).roundToDouble();
    final key = '$name@$pt';
    return SizedBox(
      width: sz,
      height: sz,
      child: FutureBuilder<Uint8List?>(
        future: _sfPng(name, pt),
        initialData: _sfReady[key],
        builder: (context, snap) {
          final png = snap.data;
          if (png == null) {
            // Пока системный значок не пришёл, стоит похожий, без дыры.
            return fallback;
          }
          return Image.memory(
            png,
            semanticLabel: semanticLabel,
            width: sz,
            height: sz,
            fit: BoxFit.contain,
            color: c,
            colorBlendMode: BlendMode.srcIn,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
          );
        },
      ),
    );
  }
}
