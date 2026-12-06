#!/usr/bin/env bash
# Установка бэкенда БатонVPN (batond) на сервер, где уже работает Xray с VLESS Reality.
# Запуск от root:
#   curl -fsSL https://raw.githubusercontent.com/27team-pro/batonvpn-app/main/server/install.sh | bash
# Повторный запуск безопасен: обновляет код и не трогает базу и токены.
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" && pwd)"
XRAY_CONFIG="${XRAY_CONFIG:-/usr/local/etc/xray/config.json}"
XRAY_BIN="${XRAY_BIN:-$(command -v xray || echo /usr/local/bin/xray)}"
PORT="${PORT:-8080}"
TRIAL_DAYS="${TRIAL_DAYS:-90}"
REPO_RAW="https://raw.githubusercontent.com/27team-pro/batonvpn-app/main/server"

mkdir -p /opt/batonvpn /etc/batonvpn /var/lib/batonvpn
if [ -f "$SRC_DIR/batond.py" ]; then
  install -m 755 "$SRC_DIR/batond.py" /opt/batonvpn/batond.py
else
  curl -fsSL "${BATOND_URL:-https://raw.githubusercontent.com/27team-pro/batonvpn-app/main/server/batond.py}" -o /opt/batonvpn/batond.py
  chmod 755 /opt/batonvpn/batond.py
fi
# Telegram-бот (запускается, только если в /etc/batonvpn/bot.env задан токен)
if [ -f "$SRC_DIR/batonbot.py" ]; then
  install -m 755 "$SRC_DIR/batonbot.py" /opt/batonvpn/batonbot.py
else
  curl -fsSL "${REPO_RAW}/batonbot.py" -o /opt/batonvpn/batonbot.py
  chmod 755 /opt/batonvpn/batonbot.py
fi

# --- настройки и секреты (создаются один раз)
ENV_FILE=/etc/batonvpn/batond.env
if [ ! -f "$ENV_FILE" ]; then
  cat > "$ENV_FILE" <<EOF
BATON_LISTEN=0.0.0.0:${PORT}
BATON_ADMIN_TOKEN=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
BATON_NODE_TOKEN=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
BATON_MASTER_URL=http://127.0.0.1:${PORT}
BATON_TRIAL_DAYS=${TRIAL_DAYS}
BATON_PAY_URL=
BATON_SUPPORT_URL=
BATON_XRAY_CONFIG=${XRAY_CONFIG}
BATON_XRAY_BIN=${XRAY_BIN}
EOF
  chmod 600 "$ENV_FILE"
fi
# Токен партнёров (klinch.app выдаёт промокоды своим юзерам), добавляется и в старые файлы настроек
if ! grep -q '^BATON_PARTNER_TOKEN=' "$ENV_FILE"; then
  echo "BATON_PARTNER_TOKEN=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')" >> "$ENV_FILE"
fi
# Секрет для Telegram-бота (добавляется и в старые файлы настроек)
if ! grep -q '^BATON_BOT_SECRET=' "$ENV_FILE"; then
  echo "BATON_BOT_SECRET=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')" >> "$ENV_FILE"
fi
# Длина пробного периода берётся из этого скрипта (меняется в репозитории)
sed -i "s/^BATON_TRIAL_DAYS=.*/BATON_TRIAL_DAYS=${TRIAL_DAYS}/" "$ENV_FILE"

# --- список серверов: этот сервер берём из конфига Xray
if [ ! -f /etc/batonvpn/servers.json ]; then
  python3 - "$XRAY_CONFIG" "$XRAY_BIN" <<'PY'
import json, subprocess, sys, urllib.request
cfg_path, xray = sys.argv[1], sys.argv[2]
cfg = json.load(open(cfg_path))
ib = next(i for i in cfg["inbounds"] if i.get("protocol") == "vless")
rs = ib["streamSettings"]["realitySettings"]
out = subprocess.run([xray, "x25519", "-i", rs["privateKey"]], capture_output=True, text=True).stdout
pbk = ""
for line in out.splitlines():
    k, _, v = line.partition(":")
    if k.strip().lower() in ("public key", "password", "publickey", "password (publickey)"):
        pbk = v.strip()
try:
    ip = urllib.request.urlopen("https://api.ipify.org", timeout=10).read().decode().strip()
except Exception:
    ip = subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split()[0]
flow = next((c.get("flow") for c in ib["settings"]["clients"] if c.get("flow")), "xtls-rprx-vision")
servers = [{
    "id": "nl-ams-1",
    "name": "Нидерланды, Амстердам",
    "country": "NL",
    "host": ip,
    "port": ib.get("port", 443),
    "sni": rs["serverNames"][0],
    "pbk": pbk,
    "sid": (rs.get("shortIds") or [""])[0],
    "flow": flow,
    "enabled": True,
}]
json.dump(servers, open("/etc/batonvpn/servers.json", "w"), indent=2, ensure_ascii=False)
print("servers.json:", servers[0]["host"], "pbk ok" if pbk else "PBK NOT FOUND")
PY
fi

# --- systemd
cat > /etc/systemd/system/batond.service <<EOF
[Unit]
Description=BatonVPN backend
After=network-online.target xray.service
Wants=network-online.target

[Service]
EnvironmentFile=/etc/batonvpn/batond.env
ExecStart=/usr/bin/python3 /opt/batonvpn/batond.py all
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now batond
systemctl restart batond

# --- Telegram-бот: токен от @BotFather кладётся в /etc/batonvpn/bot.env вручную
BOT_ENV=/etc/batonvpn/bot.env
if [ ! -f "$BOT_ENV" ]; then
  cat > "$BOT_ENV" <<EOF
# Токен бота от @BotFather. Пусто — бот не запускается.
BATON_TG_TOKEN=
# Ссылки (можно оставить пустыми): канал и поддержка
BATON_TG_CHANNEL=
BATON_TG_SUPPORT=
# id админов в Telegram через запятую: уведомления об оплатах, /stats, /code, /refund
BATON_ADMIN_TG_IDS=
EOF
  chmod 600 "$BOT_ENV"
fi
cat > /etc/systemd/system/batonbot.service <<EOF
[Unit]
Description=BatonVPN Telegram bot
After=network-online.target batond.service
Wants=network-online.target

[Service]
EnvironmentFile=/etc/batonvpn/batond.env
EnvironmentFile=/etc/batonvpn/bot.env
ExecStart=/usr/bin/python3 /opt/batonvpn/batonbot.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
if grep -Eq '^BATON_TG_TOKEN=.+' "$BOT_ENV"; then
  systemctl enable batonbot >/dev/null 2>&1 || true
  systemctl restart batonbot
else
  systemctl disable --now batonbot >/dev/null 2>&1 || true
fi

# --- автообновление: раз в 15 минут берём свежий код из GitHub (ветка main)
if [ -f "$SRC_DIR/install.sh" ]; then install -m 755 "$SRC_DIR/install.sh" /opt/batonvpn/install.sh; fi
cat > /opt/batonvpn/update.sh <<UPD
#!/usr/bin/env bash
set -euo pipefail
tmp=\$(mktemp -d)
trap 'rm -rf "\$tmp"' EXIT
curl -fsSL "${REPO_RAW}/install.sh" -o "\$tmp/install.sh"
curl -fsSL "${REPO_RAW}/batond.py" -o "\$tmp/batond.py"
curl -fsSL "${REPO_RAW}/batonbot.py" -o "\$tmp/batonbot.py"
python3 -m py_compile "\$tmp/batond.py" "\$tmp/batonbot.py"
if ! cmp -s "\$tmp/batond.py" /opt/batonvpn/batond.py || ! cmp -s "\$tmp/batonbot.py" /opt/batonvpn/batonbot.py || ! cmp -s "\$tmp/install.sh" /opt/batonvpn/install.sh; then
  bash "\$tmp/install.sh"
fi
UPD
chmod 755 /opt/batonvpn/update.sh
cat > /etc/systemd/system/batond-update.service <<UPD
[Unit]
Description=BatonVPN backend auto-update
[Service]
Type=oneshot
ExecStart=/opt/batonvpn/update.sh
UPD
cat > /etc/systemd/system/batond-update.timer <<UPD
[Unit]
Description=BatonVPN backend auto-update every 15 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=15min
[Install]
WantedBy=timers.target
UPD
systemctl daemon-reload
systemctl enable --now batond-update.timer

# --- файрвол
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow "${PORT}/tcp" >/dev/null
fi

sleep 2
curl -fsS "http://127.0.0.1:${PORT}/health" && echo
echo "BatonVPN backend OK on port ${PORT}"
