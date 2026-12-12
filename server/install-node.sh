#!/usr/bin/env bash
# Новый VPN-сервер (узел) БатонVPN на чистой Ubuntu/Debian.
# Ставит Xray с двумя вариантами подключения на одних ключах Reality:
#   443/tcp  — VLESS + Reality + Vision (основной, самый быстрый)
#   8443/tcp — VLESS + Reality + XHTTP  (запасной, если провайдер режет голый TCP)
# и batond в режиме node: раз в 20 секунд он забирает список пользователей
# с главного сервера, так что ключи из приложения работают и здесь.
#
# Запуск от root:
#   MASTER_URL=http://95.179.151.68:8080 NODE_TOKEN=<BATON_NODE_TOKEN с главного> \
#   SNI=<домен для маскировки> ID=de-nue-1 NAME="Германия, Нюрнберг" COUNTRY=DE \
#   bash install-node.sh
#
# SNI: зарубежный сайт с TLS 1.3 и HTTP/2, лучше у того же хостера/в той же
# сети, что и сервер. Не google/microsoft/apple. Проверка: xray tls ping <SNI>.
# В конце скрипт печатает строки для /etc/batonvpn/servers.json главного сервера.
set -euo pipefail

: "${MASTER_URL:?нужен MASTER_URL главного сервера}"
: "${NODE_TOKEN:?нужен BATON_NODE_TOKEN из /etc/batonvpn/batond.env главного сервера}"
: "${SNI:?нужен SNI (домен для маскировки)}"
ID="${ID:-node-1}"
NAME="${NAME:-$ID}"
COUNTRY="${COUNTRY:-}"
FP="${FP:-firefox}"
XHTTP_PORT="${XHTTP_PORT:-8443}"
XHTTP_PATH="${XHTTP_PATH:-/$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')}"
XRAY_CONFIG=/usr/local/etc/xray/config.json
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/27team-pro/batonvpn-app/main/server}"

apt-get update -qq && apt-get install -y -qq curl python3 unzip >/dev/null

# --- Xray (официальный установщик)
if ! command -v xray >/dev/null; then
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
fi
XRAY_BIN="$(command -v xray)"

# --- ключи и конфиг (создаются один раз, повторный запуск их не трогает)
if [ ! -f /etc/batonvpn/node-keys.json ]; then
  mkdir -p /etc/batonvpn
  keys="$("$XRAY_BIN" x25519)"
  priv="$(echo "$keys" | awk -F': *' 'tolower($1) ~ /private/ {print $2}')"
  pub="$(echo "$keys" | awk -F': *' 'tolower($1) ~ /public|password/ {print $2}' | head -1)"
  sid="$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  printf '{"priv":"%s","pub":"%s","sid":"%s","path":"%s"}\n' "$priv" "$pub" "$sid" "$XHTTP_PATH" \
    > /etc/batonvpn/node-keys.json
  chmod 600 /etc/batonvpn/node-keys.json
fi

python3 - "$XRAY_CONFIG" "$SNI" "$XHTTP_PORT" <<'PY'
import json, sys
cfg_path, sni, xport = sys.argv[1], sys.argv[2], int(sys.argv[3])
k = json.load(open("/etc/batonvpn/node-keys.json"))
reality = {
    "show": False,
    "target": f"{sni}:443",
    "serverNames": [sni],
    "privateKey": k["priv"],
    "shortIds": [k["sid"]],
}
def inbound(tag, port, network, extra):
    ss = {"network": network, "security": "reality", "realitySettings": reality}
    ss.update(extra)
    return {
        "tag": tag, "listen": "0.0.0.0", "port": port, "protocol": "vless",
        "settings": {"clients": [], "decryption": "none"},
        "streamSettings": ss,
        "sniffing": {"enabled": True, "destOverride": ["http", "tls", "quic"]},
    }
try:
    old = json.load(open(cfg_path))
except Exception:
    old = {}
keep = {ib["tag"]: ib["settings"]["clients"] for ib in old.get("inbounds", []) if ib.get("tag")}
cfg = {
    "log": {"loglevel": "warning"},
    "inbounds": [
        inbound("vless-tcp", 443, "raw", {}),
        inbound("vless-xhttp", xport, "xhttp", {"xhttpSettings": {"path": k["path"], "mode": "auto"}}),
    ],
    "outbounds": [
        {"tag": "direct", "protocol": "freedom"},
        {"tag": "block", "protocol": "blackhole"},
    ],
    "routing": {"rules": [
        {"type": "field", "ip": ["geoip:private"], "outboundTag": "block"},
        {"type": "field", "protocol": ["bittorrent"], "outboundTag": "block"},
    ]},
}
for ib in cfg["inbounds"]:
    ib["settings"]["clients"] = keep.get(ib["tag"], [])
json.dump(cfg, open(cfg_path, "w"), indent=2)
PY
"$XRAY_BIN" run -test -c "$XRAY_CONFIG" >/dev/null
systemctl enable --now xray >/dev/null 2>&1 || true
systemctl restart xray

# --- закрытые прокси для своих аккаунтов (server/batonproxy.py): конфиг выше их стёр, возвращаем
mkdir -p /opt/batonvpn
curl -fsSL "${REPO_RAW}/batonproxy.py" -o /opt/batonvpn/batonproxy.py && chmod 755 /opt/batonvpn/batonproxy.py
if [ -s /etc/batonvpn/proxies.json ]; then
  BATON_XRAY_BIN="$XRAY_BIN" python3 /opt/batonvpn/batonproxy.py apply
fi

# --- batond в режиме node
mkdir -p /opt/batonvpn
curl -fsSL "${REPO_RAW}/batond.py" -o /opt/batonvpn/batond.py
chmod 755 /opt/batonvpn/batond.py
cat > /etc/batonvpn/batond.env <<EOF
BATON_MASTER_URL=${MASTER_URL}
BATON_NODE_TOKEN=${NODE_TOKEN}
BATON_XRAY_CONFIG=${XRAY_CONFIG}
BATON_XRAY_BIN=${XRAY_BIN}
EOF
chmod 600 /etc/batonvpn/batond.env
cat > /etc/systemd/system/batond-node.service <<EOF
[Unit]
Description=BatonVPN node (sync users from master)
After=network-online.target xray.service
Wants=network-online.target

[Service]
EnvironmentFile=/etc/batonvpn/batond.env
ExecStart=/usr/bin/python3 /opt/batonvpn/batond.py node
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now batond-node
systemctl restart batond-node

# --- файрвол
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow 443/tcp >/dev/null
  ufw allow "${XHTTP_PORT}/tcp" >/dev/null
fi

# --- строки для servers.json главного сервера
IP="$(curl -fsS https://api.ipify.org || hostname -I | awk '{print $1}')"
python3 - "$IP" "$ID" "$NAME" "$COUNTRY" "$SNI" "$FP" "$XHTTP_PORT" <<'PY'
import json, sys
ip, sid_, name, country, sni, fp, xport = sys.argv[1:]
k = json.load(open("/etc/batonvpn/node-keys.json"))
base = {"host": ip, "country": country, "sni": sni, "fp": fp, "pbk": k["pub"], "sid": k["sid"], "enabled": True}
out = [
    dict(base, id=sid_, name=name, port=443, type="tcp", flow="xtls-rprx-vision"),
    dict(base, id=sid_ + "-x", name=name + " (запасной)", port=int(xport), type="xhttp", path=k["path"], mode="auto"),
]
print("\nДобавь в /etc/batonvpn/servers.json на главном сервере:\n")
print(json.dumps(out, indent=2, ensure_ascii=False))
PY
echo "Узел готов. Пользователи подтянутся с главного сервера за ~20 секунд."
