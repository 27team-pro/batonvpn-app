# БатонVPN

Собственный VPN-клиент БатонVPN для Windows и macOS (iPhone на следующем этапе).
Внутри работает движок [Xray-core](https://github.com/XTLS/Xray-core) (лицензия MPL-2.0), протокол VLESS + Reality.

## Как пользоваться
1. Открыть приложение, нажать на значок ключа и вставить ключ `vless://…` или ссылку на подписку.
2. Нажать большую кнопку. Приложение запустит Xray и включит системный прокси, внизу покажет ваш новый IP.

## Сборка
Сборки делает GitHub Actions (`.github/workflows/build.yml`) при каждом пуше в `main`:
установщик `BatonVPN-Setup.exe` для Windows и образы `BatonVPN-macOS-arm64.dmg` (M1 и новее) и `BatonVPN-macOS-intel.dmg` (Intel), плюс общий `BatonVPN-macOS.dmg` для обоих процессоров (и архивы `.zip` к каждому) лежат во вкладке Actions → последний запуск → Artifacts.
Тег `v1.0.0` создаёт релиз с этими файлами.

### Android (APK)
Задача `android` собирает `BatonVPN-Android.apk` (только arm64, Android 7+) и кладёт в релиз `latest`.
- Движок Xray (`Xray-android-arm64-v8a.zip`) кладётся в приложение как `libxray.so` и запускается службой как обычная программа; списки сайтов (geoip, geosite) уменьшаются `tool/trim_geo.py` и лежат в `assets/xray`.
- Туннель делает tun2socks [hev-socks5-tunnel](https://github.com/heiher/hev-socks5-tunnel): CI клонирует его в `android/app/src/main/jni/` и собирает через ndk-build. Имя Java-класса зашито в библиотеку при сборке (`android/app/src/main/jni/Application.mk`).
- `BatonVpnService.kt` держит VPN: запускает Xray (SOCKS на 127.0.0.1:10808), создаёт интерфейс VpnService и отдаёт его tun2socks. Само приложение из VPN исключено, поэтому Xray ходит к серверу напрямую.
- Подпись: секреты репозитория `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` (и по желанию `ANDROID_KEY_PASSWORD`). Без них CI подписывает временным ключом: APK ставится, но обновить его поверх APK другой сборки Android не даст.
- Сборки из pull request выкладываются в релиз `android-preview`, чтобы проверить на телефоне до слияния.

## Устройство кода
- `lib/core/vless.dart` разбирает ключи и подписки.
- `lib/core/xray_config.dart` собирает конфиг Xray.
- `lib/core/vpn_engine.dart` запускает Xray и проверяет IP.
- `lib/core/system_proxy.dart` включает системный прокси (macOS: networksetup, Windows: реестр).
- `lib/core/android_vpn.dart` команды службе VPN на Android (`android/app/src/main/kotlin/`).
- `lib/main.dart` экран приложения.

## Аккаунты и пробный период
Приложение само получает личный ключ с бэкенда (`server/batond.py`):
первый запуск даёт пробный период, дальше срок продлевается после оплаты.
Ручной ввод ключа спрятан в меню «⋯ → Ввести ключ вручную».

## Бэкенд (server/)
`batond.py` — один файл на Python без зависимостей:
- `master`: API для приложения (`/api/v1/register`, `/api/v1/me`, `/sub/<token>`), база SQLite, список серверов в `/etc/batonvpn/servers.json`;
- `node`: на каждом VPN-сервере синхронизирует активных пользователей в конфиг Xray.
Установка на сервер с Xray: `curl -fsSL https://raw.githubusercontent.com/27team-pro/batonvpn-app/main/server/install.sh | bash`.
Секреты (токены админа и нод) создаются на сервере в `/etc/batonvpn/batond.env` и в репозиторий не попадают.
Новый сервер: поставить Xray, запустить batond в режиме `node` с `BATON_MASTER_URL` и `BATON_NODE_TOKEN` мастера и добавить его в `servers.json`.

## Telegram-бот (server/batonbot.py)
Бот работает рядом с batond на главном сервере и ходит к нему по `http://127.0.0.1:8080/bot/*` с секретом `BATON_BOT_SECRET` (его создаёт `install.sh`).
Меню: моя подписка (ссылка `/sub/<token>` для телефонов, ключи VLESS, одноразовый код для приложения), покупка «тариф → срок → оплата» в Telegram Stars,
реферальная программа, помощь, о нас, канал, язык (ru, en, uk, tr, fa).
Запуск: вписать токен от @BotFather в `/etc/batonvpn/bot.env` (`BATON_TG_TOKEN=…`) и выполнить `bash /opt/batonvpn/install.sh` — появится служба `batonbot`.
Коды: `POST /api/v1/register` и `/api/v1/redeem` с полем `code` принимают код входа из бота (приложение входит в ту же подписку, до 3 устройств)
и бонусные коды на дни (`POST /admin/code {"days": 30, "uses": 1}` или команда `/code` у админа в боте).

## Закрытые прокси для своих аккаунтов (server/batonproxy.py)
Свой SOCKS5/HTTP-прокси на узле для каждого аккаунта FunPay или Playerok, чтобы площадка не видела все аккаунты с одного адреса.
У каждого прокси свой порт (с 20001), логин и пароль; один порт понимает и SOCKS5, и HTTP. Почтовые порты (25, 465, 587, 2525) и внутренние сети закрыты.
Если у сервера несколько IPv4, каждому прокси можно дать свой исходящий IP (`--ip`); у funpay.com нет IPv6, так что нужен именно IPv4.
- `python3 /opt/batonvpn/batonproxy.py add funpay-main [--ip <IPv4>]` — создать и сразу напечатать строку `socks5://логин:пароль@host:порт`;
- `list` — все строки, `remove <имя>`, `ips` — какие IPv4 есть у сервера, `apply` — заново вписать прокси в конфиг Xray.
Строка вставляется в бот FunPay: bot.klinch.app → аккаунт → «Прокси этого аккаунта».
Список хранится в `/etc/batonvpn/proxies.json`; batond не трогает эти входы, а `install-node.sh` возвращает их после переустановки.
Тесты: `XRAY_BIN=/путь/к/xray python3 -m unittest server/test_batonproxy.py`.
