# БатонVPN

Собственный VPN-клиент БатонVPN для Windows и macOS (iPhone на следующем этапе).
Внутри работает движок [Xray-core](https://github.com/XTLS/Xray-core) (лицензия MPL-2.0), протокол VLESS + Reality.

## Как пользоваться
1. Открыть приложение, нажать на значок ключа и вставить ключ `vless://…` или ссылку на подписку.
2. Нажать большую кнопку. Приложение запустит Xray и включит системный прокси, внизу покажет ваш новый IP.

## Сборка
Сборки делает GitHub Actions (`.github/workflows/build.yml`) при каждом пуше в `main`:
готовые архивы `BatonVPN-Windows.zip` и `BatonVPN-macOS.zip` лежат во вкладке Actions → последний запуск → Artifacts.
Тег `v1.0.0` создаёт релиз с этими файлами.

## Устройство кода
- `lib/core/vless.dart` разбирает ключи и подписки.
- `lib/core/xray_config.dart` собирает конфиг Xray.
- `lib/core/vpn_engine.dart` запускает Xray и проверяет IP.
- `lib/core/system_proxy.dart` включает системный прокси (macOS: networksetup, Windows: реестр).
- `lib/main.dart` экран приложения.
