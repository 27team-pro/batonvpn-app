#!/usr/bin/env python3
"""Закрытые прокси на узле БатонVPN для своих аккаунтов (FunPay, Playerok).

Зачем: бот FunPay ходит к FunPay с серверов Cloudflare, и все аккаунты без
своего прокси FunPay видит с одних адресов. Здесь у каждого аккаунта свой
прокси на нашем узле: свой порт, свой логин и пароль, и, если у сервера
несколько IPv4, свой исходящий IP.

Один прокси = один вход Xray (tag px-<имя>), он принимает и SOCKS5, и HTTP
(CONNECT) на одном порту. Список живёт в /etc/batonvpn/proxies.json, а в
конфиг Xray попадает командой apply. batond (режим node) трогает только vless,
так что прокси он не стирает; install-node.sh в конце снова зовёт apply.

Команды (от root на узле):
  batonproxy.py add <имя> [--ip <исходящий IPv4>] [--port <порт>]
  batonproxy.py list           строки для бота: socks5://логин:пароль@host:порт
  batonproxy.py remove <имя>
  batonproxy.py apply          переписать вход px-* в конфиге Xray и перезапустить
  batonproxy.py ips            какие IPv4 есть у сервера

Нет зависимостей, только Python 3.
"""

import ipaddress
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import urllib.request

ENV = os.environ.get
PROXIES_PATH = ENV("BATON_PROXIES", "/etc/batonvpn/proxies.json")
XRAY_CONFIG = ENV("BATON_XRAY_CONFIG", "/usr/local/etc/xray/config.json")
XRAY_BIN = ENV("BATON_XRAY_BIN") or shutil.which("xray") or "/usr/local/bin/xray"
XRAY_SERVICE = ENV("BATON_XRAY_SERVICE", "xray")
FIRST_PORT = int(ENV("BATON_PROXY_PORT", "20001"))
PREFIX = "px-"  # всё в конфиге Xray с этим префиксом принадлежит этому файлу
# Почта и SMTP через наши прокси не ходят: иначе за чужой спам банят IP узла.
BLOCK_PORTS = "25,465,587,2525"
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,31}$")


class ProxyError(Exception):
    pass


def load() -> list:
    try:
        with open(PROXIES_PATH, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return []


def save(items: list):
    os.makedirs(os.path.dirname(PROXIES_PATH) or ".", exist_ok=True)
    tmp = PROXIES_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(items, f, indent=2, ensure_ascii=False)
    os.chmod(tmp, 0o600)
    os.replace(tmp, PROXIES_PATH)


def clean_name(name: str) -> str:
    n = str(name or "").strip().lower()
    if not NAME_RE.match(n):
        raise ProxyError("имя: латиница, цифры, - и _, до 32 знаков (например funpay-main)")
    return n


def clean_ip(ip) -> str:
    if not ip:
        return ""
    try:
        a = ipaddress.ip_address(str(ip).strip())
    except ValueError:
        raise ProxyError(f"не IP: {ip}")
    if a.version != 4:
        raise ProxyError("нужен IPv4: у funpay.com нет IPv6")
    return str(a)


def add(items: list, name: str, ip: str = "", port: int = 0) -> dict:
    name = clean_name(name)
    if any(p["name"] == name for p in items):
        raise ProxyError(f"прокси {name} уже есть: batonproxy.py list")
    ip = clean_ip(ip)
    used = {p["port"] for p in items}
    if port:
        if not 1024 <= int(port) <= 65535 or int(port) in used:
            raise ProxyError(f"порт {port} занят или вне 1024–65535")
        port = int(port)
    else:
        port = FIRST_PORT
        while port in used:
            port += 1
    item = {
        "name": name,
        "port": port,
        "user": name.replace("-", "")[:16] + secrets.token_hex(2),
        "pass": secrets.token_urlsafe(18),
        "ip": ip,  # пусто = основной IP сервера
    }
    items.append(item)
    return item


def remove(items: list, name: str) -> list:
    name = clean_name(name)
    out = [p for p in items if p["name"] != name]
    if len(out) == len(items):
        raise ProxyError(f"нет прокси {name}")
    return out


def build(cfg: dict, items: list) -> dict:
    """Конфиг Xray с входами px-*: старые px-* убираются, остальное не трогается."""
    cfg = json.loads(json.dumps(cfg))
    cfg["inbounds"] = [ib for ib in cfg.get("inbounds", []) if not str(ib.get("tag", "")).startswith(PREFIX)]
    cfg["outbounds"] = [ob for ob in cfg.get("outbounds", []) if not str(ob.get("tag", "")).startswith(PREFIX)]
    routing = cfg.setdefault("routing", {})
    rules = [r for r in routing.get("rules", []) if not str(r.get("ruleTag", "")).startswith(PREFIX)]
    if not items:
        routing["rules"] = rules
        return cfg
    tags = []
    own = []
    for p in items:
        tag = PREFIX + p["name"]
        tags.append(tag)
        cfg["inbounds"].append({
            "tag": tag,
            "listen": "0.0.0.0",
            "port": p["port"],
            # socks-вход Xray понимает и HTTP-прокси (CONNECT) на том же порту
            "protocol": "socks",
            "settings": {"auth": "password", "accounts": [{"user": p["user"], "pass": p["pass"]}], "udp": False},
        })
        ob = {"tag": tag + "-out", "protocol": "freedom", "settings": {"domainStrategy": "UseIPv4"}}
        if p.get("ip"):
            ob["sendThrough"] = p["ip"]
        cfg["outbounds"].append(ob)
        own.append({"ruleTag": tag, "type": "field", "inboundTag": [tag], "outboundTag": tag + "-out"})
    if not any(ob.get("tag") == "block" for ob in cfg["outbounds"]):
        cfg["outbounds"].append({"tag": "block", "protocol": "blackhole"})
    # первым делом запреты для прокси, потом общие правила узла (private, bittorrent), потом выход
    guard = [
        {"ruleTag": PREFIX + "smtp", "type": "field", "inboundTag": tags, "port": BLOCK_PORTS, "outboundTag": "block"},
        {"ruleTag": PREFIX + "private", "type": "field", "inboundTag": tags, "ip": ["geoip:private"], "outboundTag": "block"},
    ]
    if ENV("BATON_PROXY_ALLOW_PRIVATE") == "1":  # только для тестов на одной машине
        guard = guard[:1]
    routing["rules"] = guard + rules + own
    return cfg


def apply(items: list, restart=True):
    with open(XRAY_CONFIG, encoding="utf-8") as f:
        cfg = json.load(f)
    new = build(cfg, items)
    tmp = XRAY_CONFIG + ".px.json"  # xray определяет формат по расширению
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(new, f, indent=2, ensure_ascii=False)
    t = subprocess.run([XRAY_BIN, "run", "-test", "-c", tmp], capture_output=True, text=True)
    if t.returncode != 0:
        os.remove(tmp)
        raise ProxyError("конфиг Xray не прошёл проверку: " + (t.stdout + t.stderr)[-600:])
    os.replace(tmp, XRAY_CONFIG)
    open_ports([p["port"] for p in items])
    if restart:
        try:
            subprocess.run(["systemctl", "restart", XRAY_SERVICE], check=False)
        except FileNotFoundError:
            print("systemctl нет: перезапусти Xray сам", file=sys.stderr)


def open_ports(ports):
    try:
        st = subprocess.run(["ufw", "status"], capture_output=True, text=True)
    except FileNotFoundError:
        return
    if "Status: active" in st.stdout:
        for port in ports:
            subprocess.run(["ufw", "allow", f"{port}/tcp"], capture_output=True)


def server_ips() -> list:
    """Публичные IPv4 сервера (с интерфейсов), основной первым."""
    out = []
    try:
        r = subprocess.run(["ip", "-4", "-o", "addr", "show", "scope", "global"], capture_output=True, text=True)
        for line in r.stdout.splitlines():
            m = re.search(r"inet (\d+\.\d+\.\d+\.\d+)/", line)
            if m and not ipaddress.ip_address(m.group(1)).is_private:
                out.append(m.group(1))
    except FileNotFoundError:
        pass
    return out


def public_ip() -> str:
    try:
        return urllib.request.urlopen("https://api.ipify.org", timeout=10).read().decode().strip()
    except Exception:
        ips = server_ips()
        return ips[0] if ips else "IP-СЕРВЕРА"


def line(p: dict, host: str) -> str:
    return f"socks5://{p['user']}:{p['pass']}@{p.get('ip') or host}:{p['port']}"


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    cmd, args = argv[0], argv[1:]

    def opt(flag):
        if flag in args:
            i = args.index(flag)
            if i + 1 >= len(args):
                raise ProxyError(f"после {flag} нужно значение")
            v = args[i + 1]
            del args[i : i + 2]
            return v
        return ""

    items = load()
    if cmd == "add":
        ip, port = opt("--ip"), opt("--port")
        if not args:
            raise ProxyError("нужно имя: batonproxy.py add funpay-main")
        if ip and ip not in server_ips() and ENV("BATON_PROXY_ANY_IP") != "1":
            raise ProxyError(f"у сервера нет IP {ip}; есть: {', '.join(server_ips()) or 'не нашёл'}")
        p = add(items, args[0], ip, int(port or 0))
        apply(items)
        save(items)
        print(line(p, public_ip()))
        return 0
    if cmd == "remove":
        items = remove(items, args[0] if args else "")
        apply(items)
        save(items)
        print("убран", args[0])
        return 0
    if cmd == "apply":
        apply(items)
        print("прокси в Xray:", len(items))
        return 0
    if cmd == "list":
        host = public_ip()
        for p in items:
            print(f"{p['name']:<20} {line(p, host)}")
        if not items:
            print("прокси нет: batonproxy.py add <имя>")
        return 0
    if cmd == "ips":
        print("\n".join(server_ips()) or "не нашёл публичных IPv4 на интерфейсах")
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except ProxyError as e:
        print("ошибка:", e, file=sys.stderr)
        sys.exit(1)
