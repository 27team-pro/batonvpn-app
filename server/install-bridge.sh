#!/usr/bin/env bash
# Мост БатонVPN в России: пересылает TCP-соединения на зарубежный узел.
#
# Зачем: российские провайдеры (ТСПУ) замораживают соединения к зарубежным
# хостингам после ~20 КБ. Соединение внутри России не трогают, а между
# серверами ограничений нет. Приложение подключается к мосту, мост без
# расшифровки пересылает пакеты на узел (VLESS + Reality работает как есть,
# ключи пользователей те же).
#
# Запуск от root на чистой Ubuntu/Debian в РФ (Yandex Cloud, Selectel, Timeweb):
#   TARGET=95.179.151.68 PORTS="443 8443" bash install-bridge.sh
#
# Потом в /etc/batonvpn/servers.json главного сервера добавить копию записи
# узла TARGET с "host": "<IP моста>", своим id и именем.
set -euo pipefail

: "${TARGET:?нужен TARGET — IP зарубежного узла}"
PORTS="${PORTS:-443 8443}"

apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nftables >/dev/null

cat > /etc/sysctl.d/90-baton-bridge.conf <<SYS
net.ipv4.ip_forward = 1
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
SYS
sysctl -q --system

ports=$(echo "$PORTS" | tr ' ' ',')
cat > /etc/nftables.conf <<NFT
#!/usr/sbin/nft -f
flush ruleset
table ip baton {
  chain prerouting {
    type nat hook prerouting priority dstnat;
    tcp dport { $ports } dnat to $TARGET
  }
  chain postrouting {
    type nat hook postrouting priority srcnat;
    ip daddr $TARGET tcp dport { $ports } masquerade
  }
}
NFT
systemctl enable --now nftables >/dev/null
nft -f /etc/nftables.conf

echo "Мост готов: порты $PORTS -> $TARGET"
echo "IP моста: $(curl -4 -s https://api.ipify.org || hostname -I)"
