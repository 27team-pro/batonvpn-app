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

mkdir -p /opt/batonvpn /etc/batonvpn /var/lib/batonvpn
if [ -f "$SRC_DIR/batond.py" ]; then
  install -m 755 "$SRC_DIR/batond.py" /opt/batonvpn/batond.py
else
  curl -fsSL "${BATOND_URL:-https://raw.githubusercontent.com/27team-pro/batonvpn-app/main/server/batond.py}" -o /opt/batonvpn/batond.py
  chmod 755 /opt/batonvpn/batond.py
fi

# --- настройки и секреты (создаются один раз)
ENV_FILE=/etc/batonvpn/batond.env
if [ ! -f "$ENV_FILE" ]; then
  cat > "$ENV_FILE" <<EOF
BATON_LISTEN=0.0.0.0:${PORT}
BATON_ADMIN_TOKEN=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
BATON_NODE_TOKEN=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
BATON_MASTER_URL=http://127.0.0.1:${PORT}
BATON_TRIAL_DAYS=3
BATON_PAY_URL=
BATON_SUPPORT_URL=
BATON_XRAY_CONFIG=${XRAY_CONFIG}
BATON_XRAY_BIN=${XRAY_BIN}
EOF
  chmod 600 "$ENV_FILE"
fi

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
    if k.strip().lower() in ("public key", "password", "publickey"):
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

# --- файрвол
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow "${PORT}/tcp" >/dev/null
fi

sleep 2
curl -fsS "http://127.0.0.1:${PORT}/health" && echo
echo "BatonVPN backend OK on port ${PORT}"
