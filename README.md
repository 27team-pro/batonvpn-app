# БатонVPN

Собственный VPN-клиент БатонVPN для Windows и macOS (iPhone на следующем этапе).
Внутри работает движок [Xray-core](https://github.com/XTLS/Xray-core) (лицензия MPL-2.0), протокол VLESS + Reality.

## Как пользоваться
1. Открыть приложение, нажать на значок ключа и вставить ключ `vless://…` или ссылку на подписку.
2. Нажать большую кнопку. Приложение запустит Xray и включит системный прокси, внизу покажет ваш новый IP.

## Сборка
Сборки делает GitHub Actions (`.github/workflows/build.yml`) при каждом пуше в `main`:
установщик `BatonVPN-Setup.exe` для Windows и архив `BatonVPN-macOS.zip` лежат во вкладке Actions → последний запуск → Artifacts.
Тег `v1.0.0` создаёт релиз с этими файлами.

## Устройство кода
- `lib/core/vless.dart` разбирает ключи и подписки.
- `lib/core/xray_config.dart` собирает конфиг Xray.
- `lib/core/vpn_engine.dart` запускает Xray и проверяет IP.
- `lib/core/system_proxy.dart` включает системный прокси (macOS: networksetup, Windows: реестр).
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
