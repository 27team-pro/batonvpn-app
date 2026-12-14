import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Обновление приложения.
///
/// Каждая сборка из main получает номер (номер запуска GitHub Actions),
/// он вшивается в приложение через --dart-define=BATON_BUILD=N.
/// Рядом со сборками в релиз `latest` кладётся version.json с тем же номером.
/// Приложение сравнивает свой номер с номером на сайте и, если вышла новая
/// сборка, показывает плашку «Есть новая версия».
///
/// Кнопка «Обновить» скачивает сборку и ставит её сама:
/// - Mac: архив .zip распаковывается, старое приложение заменяется новым,
///   приложение перезапускается;
/// - Windows: установщик запускается без окон и сам перезапускает приложение.
/// Если что-то не вышло, открывается страница загрузки.
class Updater {
  /// Номер этой сборки. 0 у сборок, собранных вручную: им проверка не нужна.
  static const build = int.fromEnvironment('BATON_BUILD');

  static const _release =
      'https://github.com/27team-pro/batonvpn-app/releases/download/latest';
  static const _sources = [
    // Через сайт: Cloudflare доступен там, где GitHub может тормозить.
    'https://batonvpn.com/api/version',
    '$_release/version.json',
  ];

  /// Сборки для Mac отдельные под процессор: «-arm64» (M1 и новее)
  /// и «-intel». Каждая вдвое легче общей.
  static String get downloadPage => Platform.isAndroid
      ? '$_release/BatonVPN-Android.apk'
      : Platform.isWindows
      ? '$_release/BatonVPN-Setup.exe'
      : '$_release/BatonVPN-macOS${_macSuffix()}.dmg';

  static String get _package => Platform.isWindows
      ? '$_release/BatonVPN-Setup.exe'
      : '$_release/BatonVPN-macOS${_macSuffix()}.zip';

  static String? _suffix;

  /// Какой процессор у Мака. Спрашиваем у системы, а не смотрим на сборку:
  /// сборка для Intel на M1 работает через Rosetta, и при обновлении
  /// лучше поставить родную.
  static String _macSuffix() {
    if (_suffix != null) return _suffix!;
    try {
      final r = Process.runSync('/usr/sbin/sysctl', [
        '-n',
        'hw.optional.arm64',
      ]);
      final out = '${r.stdout}'.trim();
      if (r.exitCode == 0 && out == '1') return _suffix = '-arm64';
      // На Intel такого ключа нет или он 0.
      return _suffix = '-intel';
    } catch (_) {
      // Не узнали: общая сборка работает на любом Маке.
      return _suffix = '';
    }
  }

  /// Номер свежей сборки, если она новее этой. Иначе null.
  static Future<int?> check() async {
    if (build <= 0) return null;
    if (!Platform.isMacOS && !Platform.isWindows && !Platform.isAndroid) {
      return null;
    }
    for (final url in _sources) {
      try {
        final text = await _get(url);
        final j = jsonDecode(text);
        final latest = j is Map ? int.tryParse('${j['build']}') : null;
        if (latest == null) continue;
        return latest > build ? latest : null;
      } catch (_) {
        // пробуем следующий адрес
      }
    }
    return null;
  }

  static Future<String> _get(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = 'BatonVPN/$build (${Platform.operatingSystem})';
    client.findProxy = (_) => 'DIRECT';
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw HttpException('${res.statusCode}');
      return await res.transform(utf8.decoder).join();
    } finally {
      client.close(force: true);
    }
  }

  /// Скачивает сборку. [progress] получает долю от 0 до 1.
  static Future<File> download(void Function(double) progress) async {
    final dir = await Directory.systemTemp.createTemp('baton-update-');
    final name = Platform.isWindows ? 'BatonVPN-Setup.exe' : 'BatonVPN.zip';
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'BatonVPN/$build (${Platform.operatingSystem})';
    // Через системный прокси: если VPN включён, качаем через него.
    try {
      final req = await client.getUrl(Uri.parse(_package));
      final res = await req.close();
      if (res.statusCode != 200) throw HttpException('${res.statusCode}');
      final total = res.contentLength;
      var got = 0;
      final sink = file.openWrite();
      await for (final chunk in res.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) progress(got / total);
      }
      await sink.close();
      if (total > 0 && got < total) throw const HttpException('обрыв');
      return file;
    } finally {
      client.close(force: true);
    }
  }

  /// Ставит скачанную сборку. После вызова приложение надо закрыть:
  /// новое запустится само.
  static Future<void> install(File file) async {
    if (Platform.isWindows) {
      // Установщик тихий, сам закрывает старое приложение и запускает новое.
      await Process.start(file.path, [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
      ], mode: ProcessStartMode.detached);
      return;
    }
    // Mac: …/BatonVPN.app/Contents/MacOS/BatonVPN → …/BatonVPN.app
    final exe = Platform.resolvedExecutable;
    final i = exe.indexOf('.app/Contents/MacOS/');
    if (i < 0) throw StateError('не нашли приложение');
    final app = exe.substring(0, i + 4);
    final unpacked = '${file.parent.path}/new';
    final r = await Process.run('/usr/bin/ditto', [
      '-x',
      '-k',
      file.path,
      unpacked,
    ]);
    if (r.exitCode != 0) throw StateError('архив не распаковался');
    final fresh = '$unpacked/BatonVPN.app';
    if (!await Directory(fresh).exists()) throw StateError('пустой архив');
    // Проверяем, что старое приложение можно заменить.
    final w = await Process.run('/bin/test', ['-w', File(app).parent.path]);
    if (w.exitCode != 0) throw StateError('нет прав на папку');
    // Ждём, пока это приложение закроется, меняем папку и открываем новое.
    final script =
        '''
while kill -0 $pid 2>/dev/null; do sleep 0.3; done
rm -rf "$app.old"
mv "$app" "$app.old" && mv "$fresh" "$app" && rm -rf "$app.old" || mv "$app.old" "$app"
/usr/bin/xattr -cr "$app" 2>/dev/null
/usr/bin/open "$app"
''';
    await Process.start('/bin/sh', [
      '-c',
      script,
    ], mode: ProcessStartMode.detached);
  }
}
