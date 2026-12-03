#!/usr/bin/env python3
"""
БатонVPN backend (batond).

Один файл, только стандартная библиотека Python 3.10+.

Режимы:
  master  — API для приложения + база аккаунтов (SQLite) + список серверов.
  node    — на каждом VPN-сервере: раз в N секунд забирает у master список
            активных пользователей и прописывает их в Xray.
Master обычно запускается вместе с node на первом сервере.

Настройки — в /etc/batonvpn/batond.env (см. install.sh).
"""
import base64
import hmac
import json
import os
import secrets
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ENV = os.environ.get
DB_PATH = ENV("BATON_DB", "/var/lib/batonvpn/baton.db")
SERVERS_PATH = ENV("BATON_SERVERS", "/etc/batonvpn/servers.json")
LISTEN = ENV("BATON_LISTEN", "0.0.0.0:8080")
ADMIN_TOKEN = ENV("BATON_ADMIN_TOKEN", "")
NODE_TOKEN = ENV("BATON_NODE_TOKEN", "")
TRIAL_DAYS = float(ENV("BATON_TRIAL_DAYS", "90"))
PAY_URL = ENV("BATON_PAY_URL", "")
SUPPORT_URL = ENV("BATON_SUPPORT_URL", "")

MASTER_URL = ENV("BATON_MASTER_URL", "http://127.0.0.1:8080")
XRAY_CONFIG = ENV("BATON_XRAY_CONFIG", "/usr/local/etc/xray/config.json")
XRAY_INBOUND_TAG = ENV("BATON_XRAY_INBOUND", "")  # пусто = первый vless inbound
SYNC_SECONDS = int(ENV("BATON_SYNC_SECONDS", "20"))
MANAGED_PREFIX = "bv-"  # клиенты Xray, которыми управляет batond


def now() -> float:
    return time.time()


def iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).isoformat()


def log(*a):
    print(datetime.now().strftime("%H:%M:%S"), *a, flush=True)


# ---------------------------------------------------------------- master: DB

_db_lock = threading.Lock()


def db() -> sqlite3.Connection:
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    c = sqlite3.connect(DB_PATH, check_same_thread=False)
    c.row_factory = sqlite3.Row
    return c


DB = None


def db_init():
    global DB
    DB = db()
    DB.executescript(
        """
        CREATE TABLE IF NOT EXISTS accounts (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            token       TEXT UNIQUE NOT NULL,
            uuid        TEXT UNIQUE NOT NULL,
            device_id   TEXT UNIQUE,
            platform    TEXT,
            created_at  REAL NOT NULL,
            expires_at  REAL NOT NULL,
            trial_used  INTEGER NOT NULL DEFAULT 1,
            note        TEXT,
            blocked     INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS payments (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            account_id  INTEGER NOT NULL,
            days        REAL NOT NULL,
            amount      TEXT,
            source      TEXT,
            created_at  REAL NOT NULL
        );
        """
    )
    # Если пробный период стал длиннее, продлеваем его и тем, кто уже на пробном.
    DB.execute(
        "UPDATE accounts SET expires_at = created_at + ?"
        " WHERE expires_at < created_at + ?"
        " AND id NOT IN (SELECT account_id FROM payments)",
        (TRIAL_DAYS * 86400, TRIAL_DAYS * 86400),
    )
    DB.commit()


def q(sql, args=(), one=False):
    with _db_lock:
        cur = DB.execute(sql, args)
        DB.commit()
        rows = cur.fetchall()
    return (rows[0] if rows else None) if one else rows


def load_servers():
    try:
        with open(SERVERS_PATH, encoding="utf-8") as f:
            return [s for s in json.load(f) if s.get("enabled", True)]
    except FileNotFoundError:
        return []


def vless_link(server: dict, user_uuid: str) -> str:
    """Ключ для одного варианта подключения из servers.json.

    type: "tcp" (по умолчанию, Reality + Vision) или "xhttp" (Reality поверх
    XHTTP, запасной вариант на случай, если провайдер режет голый TCP).
    """
    net = server.get("type", "tcp")
    params = {
        "encryption": "none",
        "security": "reality",
        "sni": server["sni"],
        "fp": server.get("fp", "chrome"),
        "pbk": server["pbk"],
        "sid": server.get("sid", ""),
        "type": net,
    }
    if net == "tcp":
        params["flow"] = server.get("flow", "xtls-rprx-vision")
    elif net == "xhttp":
        params["path"] = server.get("path", "/")
        params["mode"] = server.get("mode", "auto")
    name = server.get("name", server["host"])
    return (
        f"vless://{user_uuid}@{server['host']}:{server.get('port', 443)}?"
        + urllib.parse.urlencode(params)
        + "#"
        + urllib.parse.quote(name)
    )


def account_view(acc) -> dict:
    active = (not acc["blocked"]) and acc["expires_at"] > now()
    servers = load_servers()
    return {
        "token": acc["token"],
        "active": active,
        "expires_at": iso(acc["expires_at"]),
        "seconds_left": max(0, int(acc["expires_at"] - now())),
        "trial": not q(
            "SELECT 1 FROM payments WHERE account_id=?", (acc["id"],), one=True
        ),
        "pay_url": PAY_URL.replace("{token}", acc["token"]) if PAY_URL else "",
        "support_url": SUPPORT_URL,
        "servers": [
            {
                "id": s.get("id", s["host"]),
                "name": s.get("name", s["host"]),
                "country": s.get("country", ""),
                "link": vless_link(s, acc["uuid"]) if active else "",
            }
            for s in servers
        ],
    }


def register(device_id: str, platform: str):
    device_id = (device_id or "").strip()[:128]
    if device_id:
        acc = q("SELECT * FROM accounts WHERE device_id=?", (device_id,), one=True)
        if acc:
            return acc, False
    token = secrets.token_urlsafe(24)
    q(
        "INSERT INTO accounts(token, uuid, device_id, platform, created_at, expires_at)"
        " VALUES (?,?,?,?,?,?)",
        (
            token,
            str(uuid.uuid4()),
            device_id or None,
            (platform or "")[:32],
            now(),
            now() + TRIAL_DAYS * 86400,
        ),
    )
    return q("SELECT * FROM accounts WHERE token=?", (token,), one=True), True


def extend(acc_id: int, days: float, amount="", source="admin"):
    acc = q("SELECT * FROM accounts WHERE id=?", (acc_id,), one=True)
    if not acc:
        return None
    base = max(acc["expires_at"], now())
    q("UPDATE accounts SET expires_at=? WHERE id=?", (base + days * 86400, acc_id))
    q(
        "INSERT INTO payments(account_id, days, amount, source, created_at) VALUES (?,?,?,?,?)",
        (acc_id, days, str(amount), source, now()),
    )
    return q("SELECT * FROM accounts WHERE id=?", (acc_id,), one=True)


def find_account(ref: str):
    ref = str(ref).strip()
    if ref.isdigit():
        return q("SELECT * FROM accounts WHERE id=?", (int(ref),), one=True)
    return q(
        "SELECT * FROM accounts WHERE token=? OR uuid=? OR device_id=?",
        (ref, ref, ref),
        one=True,
    )


# ---------------------------------------------------------------- master: HTTP


class Api(BaseHTTPRequestHandler):
    server_version = "batond/1"

    def log_message(self, fmt, *args):
        pass

    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def _json(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n <= 0 or n > 65536:
            return {}
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return {}

    def _bearer(self):
        h = self.headers.get("Authorization", "")
        return h[7:].strip() if h.startswith("Bearer ") else ""

    def _is(self, secret):
        return bool(secret) and hmac.compare_digest(self._bearer(), secret)

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        try:
            if path == "/health":
                return self._send(200, {"ok": True})
            if path == "/api/v1/me":
                acc = q("SELECT * FROM accounts WHERE token=?", (self._bearer(),), one=True)
                if not acc:
                    return self._send(401, {"error": "unknown_token"})
                return self._send(200, account_view(acc))
            if path.startswith("/sub/"):
                acc = q("SELECT * FROM accounts WHERE token=?", (path[5:],), one=True)
                if not acc:
                    return self._send(404, b"not found", "text/plain")
                links = [s["link"] for s in account_view(acc)["servers"] if s["link"]]
                return self._send(
                    200, base64.b64encode("\n".join(links).encode()), "text/plain"
                )
            if path == "/node/users":
                if not self._is(NODE_TOKEN):
                    return self._send(403, {"error": "forbidden"})
                rows = q(
                    "SELECT id, uuid FROM accounts WHERE blocked=0 AND expires_at>?",
                    (now(),),
                )
                return self._send(
                    200, {"users": [{"id": r["id"], "uuid": r["uuid"]} for r in rows]}
                )
            if path == "/admin/stats":
                if not self._is(ADMIN_TOKEN):
                    return self._send(403, {"error": "forbidden"})
                total = q("SELECT COUNT(*) c FROM accounts", one=True)["c"]
                active = q("SELECT COUNT(*) c FROM accounts WHERE expires_at>?", (now(),), one=True)["c"]
                paid = q("SELECT COUNT(DISTINCT account_id) c FROM payments", one=True)["c"]
                return self._send(200, {"accounts": total, "active": active, "paid": paid})
            return self._send(404, {"error": "not_found"})
        except Exception as e:  # noqa
            log("GET error", path, repr(e))
            return self._send(500, {"error": "server_error"})

    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        body = self._json()
        try:
            if path == "/api/v1/register":
                acc, created = register(body.get("device_id", ""), body.get("platform", ""))
                if created:
                    log("new account", acc["id"], acc["platform"])
                return self._send(200, account_view(acc))
            if path == "/admin/extend":
                if not self._is(ADMIN_TOKEN):
                    return self._send(403, {"error": "forbidden"})
                acc = find_account(body.get("account", ""))
                if not acc:
                    return self._send(404, {"error": "account_not_found"})
                acc = extend(acc["id"], float(body.get("days", 30)), body.get("amount", ""), body.get("source", "admin"))
                log("extend", acc["id"], body.get("days"))
                return self._send(200, account_view(acc))
            if path == "/admin/block":
                if not self._is(ADMIN_TOKEN):
                    return self._send(403, {"error": "forbidden"})
                acc = find_account(body.get("account", ""))
                if not acc:
                    return self._send(404, {"error": "account_not_found"})
                q("UPDATE accounts SET blocked=? WHERE id=?", (1 if body.get("blocked", True) else 0, acc["id"]))
                return self._send(200, {"ok": True})
            return self._send(404, {"error": "not_found"})
        except Exception as e:  # noqa
            log("POST error", path, repr(e))
            return self._send(500, {"error": "server_error"})


def run_master():
    db_init()
    host, port = LISTEN.rsplit(":", 1)
    srv = ThreadingHTTPServer((host, int(port)), Api)
    log("master listening on", LISTEN, "servers:", len(load_servers()))
    srv.serve_forever()


# ---------------------------------------------------------------- node: Xray sync


def fetch_users():
    req = urllib.request.Request(
        MASTER_URL.rstrip("/") + "/node/users",
        headers={"Authorization": "Bearer " + NODE_TOKEN},
    )
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)["users"]


def _managed_inbounds(cfg: dict) -> list:
    """Все vless-инбаунды узла (TCP и XHTTP), либо один по тегу из env."""
    out = []
    for ib in cfg.get("inbounds", []):
        if ib.get("protocol") != "vless":
            continue
        if XRAY_INBOUND_TAG and ib.get("tag") != XRAY_INBOUND_TAG:
            continue
        out.append(ib)
    return out


def apply_users(users) -> bool:
    with open(XRAY_CONFIG, encoding="utf-8") as f:
        cfg = json.load(f)
    inbounds = _managed_inbounds(cfg)
    if not inbounds:
        raise RuntimeError("vless inbound not found in " + XRAY_CONFIG)
    changed = False
    old_n = new_n = 0
    for inbound in inbounds:
        clients = inbound.setdefault("settings", {}).setdefault("clients", [])
        keep = [c for c in clients if not str(c.get("email", "")).startswith(MANAGED_PREFIX)]
        net = inbound.get("streamSettings", {}).get("network", "tcp")
        # Vision работает только на голом TCP; для XHTTP flow пустой
        flow = ""
        if net in ("tcp", "raw"):
            flow = next((c.get("flow") for c in keep if c.get("flow")), "xtls-rprx-vision")
        managed = []
        for u in sorted(users, key=lambda u: u["id"]):
            c = {"id": u["uuid"], "email": f"{MANAGED_PREFIX}{u['id']}"}
            if flow:
                c["flow"] = flow
            managed.append(c)
        old = sorted(c["id"] for c in clients if str(c.get("email", "")).startswith(MANAGED_PREFIX))
        new = sorted(c["id"] for c in managed)
        old_n, new_n = len(old), len(new)
        if old != new:
            inbound["settings"]["clients"] = keep + managed
            changed = True
    if not changed:
        return False
    tmp = XRAY_CONFIG + ".tmp.json"  # xray определяет формат по расширению
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
    # проверяем конфиг до замены
    xray_bin = ENV("BATON_XRAY_BIN", "/usr/local/bin/xray")
    t = subprocess.run([xray_bin, "run", "-test", "-c", tmp], capture_output=True, text=True)
    if t.returncode != 0:
        os.remove(tmp)
        raise RuntimeError("xray config test failed: " + t.stdout[-500:] + t.stderr[-500:])
    os.replace(tmp, XRAY_CONFIG)
    try:
        subprocess.run(["systemctl", "restart", ENV("BATON_XRAY_SERVICE", "xray")], check=False)
    except FileNotFoundError:
        log("systemctl not found, restart xray manually")
    log(f"xray updated: {old_n} -> {new_n} users, {len(inbounds)} inbound(s)")
    return True


def run_node():
    log("node sync from", MASTER_URL, "every", SYNC_SECONDS, "s")
    while True:
        try:
            apply_users(fetch_users())
        except Exception as e:  # noqa
            log("sync error:", repr(e))
        time.sleep(SYNC_SECONDS)


# ---------------------------------------------------------------- main


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "all"
    if mode == "master":
        run_master()
    elif mode == "node":
        run_node()
    elif mode == "all":
        threading.Thread(target=run_node, daemon=True).start()
        time.sleep(1)
        run_master()
    else:
        print("usage: batond.py [master|node|all]")
        sys.exit(2)


if __name__ == "__main__":
    main()
