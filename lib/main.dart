import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/system_proxy.dart';
import 'core/vless.dart';
import 'core/vpn_engine.dart';

const brandName = 'БатонVPN';
const gold = Color(0xFFF2A93B);
const goldDark = Color(0xFFC97B12);
const bg = Color(0xFF0E1320);
const card = Color(0xFF181F31);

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
        brightness: Brightness.dark,
        scaffoldBackgroundColor: bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: gold,
          brightness: Brightness.dark,
        ),
        fontFamily: 'Roboto',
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
  int selected = 0;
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
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    engine.stop();
    ticker?.cancel();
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
    final raw = prefs.getString('servers') ?? '';
    subscriptionUrl = prefs.getString('subscription');
    setState(() {
      servers = parseServers(raw);
      selected = (prefs.getInt('selected') ?? 0)
          .clamp(0, servers.isEmpty ? 0 : servers.length - 1);
    });
    if (subscriptionUrl != null) unawaited(_refreshSubscription(silent: true));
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
      selected = 0;
    });
    await _save(text);
    _toast('Ключ добавлен');
  }

  Future<void> _toggle() async {
    if (state == VpnState.connecting) return;
    if (state == VpnState.connected) {
      await engine.stop();
      ticker?.cancel();
      setState(() {
        state = VpnState.disconnected;
        ip = null;
        connectedAt = null;
      });
      return;
    }
    if (servers.isEmpty) {
      _openKeySheet();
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
          const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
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
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  void _openKeySheet() {
    final ctrl = TextEditingController();
    showModalBottomSheet(
      context: context,
      backgroundColor: card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 20, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Ваш ключ доступа',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            const Text(
              'Вставьте ключ или ссылку на подписку, которую вы получили '
              'после оплаты.',
              style: TextStyle(color: Colors.white60),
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
                    borderSide: BorderSide.none),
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
                  backgroundColor: gold,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14)),
              onPressed: () {
                Navigator.pop(ctx);
                _addKey(ctrl.text);
              },
              child: const Text('Сохранить',
                  style: TextStyle(fontWeight: FontWeight.w700)),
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
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            children: [
              Row(
                children: [
                  Image.asset('assets/logo.png', width: 36, height: 36),
                  const SizedBox(width: 10),
                  const Text(brandName,
                      style:
                          TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Ключ доступа',
                    onPressed: _openKeySheet,
                    icon: const Icon(Icons.vpn_key_rounded),
                  ),
                ],
              ),
              const Spacer(),
              _PowerButton(
                on: on,
                connecting: state == VpnState.connecting,
                pulse: pulse,
                onTap: _toggle,
              ),
              const SizedBox(height: 28),
              Text(_statusText,
                  style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: on ? gold : Colors.white)),
              const SizedBox(height: 6),
              SizedBox(
                height: 44,
                child: Text(
                  on
                      ? '$_timer\nВаш IP: $ip'
                      : (error ??
                          (servers.isEmpty
                              ? 'Добавьте ключ, чтобы подключиться'
                              : 'Нажмите, чтобы подключиться')),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: state == VpnState.error
                          ? Colors.redAccent
                          : Colors.white60),
                ),
              ),
              const Spacer(),
              _ServerCard(
                servers: servers,
                selected: selected,
                enabled: state == VpnState.disconnected ||
                    state == VpnState.error,
                onAdd: _openKeySheet,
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
        final glow = connecting ? 20 + 30 * pulse.value : (on ? 40.0 : 0.0);
        return GestureDetector(
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 190,
              height: 190,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: on || connecting
                    ? const LinearGradient(
                        colors: [gold, goldDark],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight)
                    : null,
                color: on || connecting ? null : card,
                border: Border.all(
                    color: on ? gold : Colors.white12, width: 2),
                boxShadow: [
                  if (glow > 0)
                    BoxShadow(
                        color: gold.withValues(alpha: 0.45),
                        blurRadius: glow,
                        spreadRadius: glow / 4),
                ],
              ),
              child: Icon(Icons.power_settings_new_rounded,
                  size: 84,
                  color: on || connecting ? Colors.black : Colors.white70),
            ),
          ),
        );
      },
    );
  }
}

class _ServerCard extends StatelessWidget {
  final List<VlessServer> servers;
  final int selected;
  final bool enabled;
  final VoidCallback onAdd;
  final ValueChanged<int> onSelect;

  const _ServerCard({
    required this.servers,
    required this.selected,
    required this.enabled,
    required this.onAdd,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final has = servers.isNotEmpty;
    final name = has ? _pretty(servers[selected].name) : 'Ключ не добавлен';
    return Material(
      color: card,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: !has
            ? onAdd
            : (enabled && servers.length > 1 ? () => _pick(context) : null),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                    color: bg, borderRadius: BorderRadius.circular(12)),
                child: Icon(has ? Icons.public : Icons.add,
                    color: has ? gold : Colors.white70),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(has ? 'Сервер' : 'Начните здесь',
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 12)),
                    const SizedBox(height: 2),
                    Text(name,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              if (has && servers.length > 1)
                const Icon(Icons.expand_more, color: Colors.white54),
            ],
          ),
        ),
      ),
    );
  }

  static String _pretty(String n) =>
      n.replaceAll('BatonVPN-', '').replaceAll('BatonVPN', '').trim().isEmpty
          ? n
          : n.replaceAll('BatonVPN-', '');

  void _pick(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: card,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          for (var i = 0; i < servers.length; i++)
            ListTile(
              leading: Icon(Icons.public,
                  color: i == selected ? gold : Colors.white54),
              title: Text(_pretty(servers[i].name)),
              trailing: i == selected ? const Icon(Icons.check, color: gold) : null,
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
