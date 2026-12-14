import 'dart:convert';

import 'vless.dart';

const socksPort = 10808;
const httpPort = 10809;

/// Российские сайты и адреса идут напрямую, мимо VPN: банки, Госуслуги,
/// маркетплейсы иначе видят зарубежный IP и блокируют вход.
const directDomains = [
  'geosite:category-ru',
  'geosite:category-gov-ru',
  'domain:ru',
  'domain:su',
  'domain:xn--p1ai', // .рф
  // Российские сервисы на .com/.net/.gg и т.п.: их нет в category-ru,
  // а зарубежные IP они режут или показывают «Кажется, у вас VPN».
  // Игровые площадки и магазины ключей
  'domain:playerok.com',
  'domain:funpay.com',
  'domain:ggsel.net',
  'domain:ggsel.com',
  'domain:plati.market',
  'domain:oplata.info',
  'domain:digiseller.market',
  'domain:starvell.com',
  'domain:steampay.com',
  'domain:steambuy.com',
  'domain:kupikod.com',
  'domain:igm.gg',
  'domain:zaka-zaka.com',
  // Медиа и сервисы
  'domain:habr.com',
  'domain:habrastorage.org',
  'domain:championat.com',
  'domain:tinkoff.com',
  'domain:1c.com',
];

/// Сервисы, которые закрыты для России: всегда через сервер, даже если
/// какой-то их адрес попал в российские списки или DNS вернул заглушку.
const proxyDomains = [
  'domain:openai.com',
  'domain:chatgpt.com',
  'domain:oaistatic.com',
  'domain:oaiusercontent.com',
  'domain:sora.com',
  // Заблокированные в России: сразу через сервер, без проверки IP
  'domain:instagram.com',
  'domain:cdninstagram.com',
  'domain:facebook.com',
  'domain:fbcdn.net',
  'domain:whatsapp.com',
  'domain:whatsapp.net',
  'domain:youtube.com',
  'domain:googlevideo.com',
  'domain:ytimg.com',
  'domain:x.com',
  'domain:twitter.com',
  'domain:twimg.com',
  'domain:discord.com',
  'domain:discord.gg',
  'domain:discordapp.com',
  'domain:discordapp.net',
  'domain:linkedin.com',
  'domain:telegram.org',
  'domain:t.me',
  'domain:signal.org',
  'domain:roblox.com',
  'domain:claude.ai',
  'domain:anthropic.com',
  'domain:gemini.google.com',
];

/// Серверы Телеграма: приложение ходит к ним по IP, без имени сайта, поэтому
/// правила по доменам не срабатывают. Всегда через сервер, даже если база
/// адресов считает какую-то из этих сетей российской.
const telegramIps = [
  '91.108.4.0/22',
  '91.108.8.0/22',
  '91.108.12.0/22',
  '91.108.16.0/22',
  '91.108.20.0/22',
  '91.108.56.0/22',
  '95.161.64.0/20',
  '149.154.160.0/20',
  '185.76.151.0/24',
  '2001:67c:4e8::/48',
  '2001:b28:f23c::/47',
  '2001:b28:f23f::/48',
  '2a0a:f280::/32',
];

/// Любой сайт, который стоит на российском IP, тоже идёт напрямую,
/// даже если его домена нет в списках выше.
const directIps = ['geoip:ru'];

/// Пробная сборка (BATON_DEBUG): Xray пишет, куда идёт каждое соединение.
const batonDebug = bool.fromEnvironment('BATON_DEBUG');

/// Собирает конфиг Xray: локальные SOCKS и HTTP прокси на 127.0.0.1.
/// Локальные сети и российские сайты идут напрямую, остальное через сервер.
/// [splitRu] = false отправляет через сервер вообще всё.
String buildXrayConfig(VlessServer s, {bool splitRu = true, bool debug = false}) {
  final p = s.params;
  final stream = <String, dynamic>{
    'network': s.network,
    'security': s.security,
  };
  if (s.security == 'reality') {
    stream['realitySettings'] = {
      'serverName': p['sni'] ?? '',
      'fingerprint': p['fp'] ?? 'chrome',
      'publicKey': p['pbk'] ?? '',
      'shortId': p['sid'] ?? '',
      'spiderX': p['spx'] ?? '',
    };
  } else if (s.security == 'tls') {
    stream['tlsSettings'] = {
      'serverName': p['sni'] ?? s.host,
      'fingerprint': p['fp'] ?? 'chrome',
      if (p['alpn'] != null) 'alpn': p['alpn']!.split(','),
    };
  }
  switch (s.network) {
    case 'ws':
      stream['wsSettings'] = {
        'path': p['path'] ?? '/',
        if (p['host'] != null) 'host': p['host'],
      };
    case 'grpc':
      stream['grpcSettings'] = {'serviceName': p['serviceName'] ?? ''};
    case 'xhttp':
      stream['xhttpSettings'] = {
        'path': p['path'] ?? '/',
        if (p['host'] != null) 'host': p['host'],
        if (p['mode'] != null) 'mode': p['mode'],
      };
  }

  final config = {
    'log': {'loglevel': debug ? 'info' : 'warning'},
    'dns': {
      'servers': ['1.1.1.1', '8.8.8.8'],
    },
    'inbounds': [
      {
        'tag': 'socks-in',
        'listen': '127.0.0.1',
        'port': socksPort,
        'protocol': 'socks',
        'settings': {'udp': true},
        'sniffing': {
          'enabled': true,
          'destOverride': ['http', 'tls', 'quic'],
        },
      },
      {
        'tag': 'http-in',
        'listen': '127.0.0.1',
        'port': httpPort,
        'protocol': 'http',
        'sniffing': {
          'enabled': true,
          'destOverride': ['http', 'tls'],
        },
      },
    ],
    'outbounds': [
      {
        'tag': 'proxy',
        'protocol': 'vless',
        'settings': {
          'vnext': [
            {
              'address': s.host,
              'port': s.port,
              'users': [
                {
                  'id': s.uuid,
                  'encryption': p['encryption'] ?? 'none',
                  if (s.flow.isNotEmpty) 'flow': s.flow,
                },
              ],
            },
          ],
        },
        'streamSettings': stream,
      },
      {'tag': 'direct', 'protocol': 'freedom'},
      {'tag': 'block', 'protocol': 'blackhole'},
    ],
    'routing': {
      // Домен не нашёлся в списках: узнаём его IP и проверяем geoip:ru.
      // Так напрямую идут все сайты, размещённые в России.
      'domainStrategy': splitRu ? 'IPIfNonMatch' : 'AsIs',
      'rules': [
        {
          'type': 'field',
          'ip': [
            '127.0.0.0/8',
            '10.0.0.0/8',
            '172.16.0.0/12',
            '192.168.0.0/16',
            '169.254.0.0/16',
            '::1/128',
            'fc00::/7',
            'fe80::/10',
          ],
          'outboundTag': 'direct',
        },
        if (splitRu) ...[
          {'type': 'field', 'domain': proxyDomains, 'outboundTag': 'proxy'},
          {'type': 'field', 'ip': telegramIps, 'outboundTag': 'proxy'},
          {'type': 'field', 'domain': directDomains, 'outboundTag': 'direct'},
          {'type': 'field', 'ip': directIps, 'outboundTag': 'direct'},
        ],
      ],
    },
  };
  return const JsonEncoder.withIndent('  ').convert(config);
}
