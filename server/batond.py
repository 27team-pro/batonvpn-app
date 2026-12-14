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
# Telegram-бот (server/batonbot.py) ходит в /bot/* с этим секретом
BOT_SECRET = ENV("BATON_BOT_SECRET", "")
# Партнёры (klinch.app и др.) выдают своим юзерам личные промокоды через /api/v1/partner/promo
PARTNER_TOKEN = ENV("BATON_PARTNER_TOKEN", "")
SUB_BASE = ENV("BATON_SUB_BASE", "https://batonvpn.com/sub/")
MAX_DEVICES = int(ENV("BATON_MAX_DEVICES", "3"))
REF_DAYS = float(ENV("BATON_REF_DAYS", "30"))  # бонус пригласившему за первую оплату друга
LOGIN_CODE_MINUTES = int(ENV("BATON_LOGIN_CODE_MINUTES", "30"))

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
        -- пользователи Telegram-бота; у каждого свой аккаунт
        CREATE TABLE IF NOT EXISTS tg_users (
            tg_id       INTEGER PRIMARY KEY,
            account_id  INTEGER NOT NULL,
            lang        TEXT,
            ref_by      INTEGER,
            ref_paid    INTEGER NOT NULL DEFAULT 0,
            created_at  REAL NOT NULL
        );
        -- коды: login — вход в приложение в аккаунт из бота, days — бонусные дни
        CREATE TABLE IF NOT EXISTS codes (
            code        TEXT PRIMARY KEY,
            kind        TEXT NOT NULL,
            account_id  INTEGER,
            days        REAL NOT NULL DEFAULT 0,
            max_uses    INTEGER NOT NULL DEFAULT 1,
            uses        INTEGER NOT NULL DEFAULT 0,
            expires_at  REAL,
            created_at  REAL NOT NULL
        );
        -- устройства, вошедшие в аккаунт по коду (лимит MAX_DEVICES)
        CREATE TABLE IF NOT EXISTS devices (
            account_id  INTEGER NOT NULL,
            device_id   TEXT NOT NULL,
            platform    TEXT,
            created_at  REAL NOT NULL,
            PRIMARY KEY (account_id, device_id)
        );
        CREATE TABLE IF NOT EXISTS code_uses (
            code        TEXT NOT NULL,
            account_id  INTEGER NOT NULL,
            PRIMARY KEY (code, account_id)
        );
        """
    )
    cols = [r[1] for r in DB.execute("PRAGMA table_info(payments)")]
    if "charge_id" not in cols:
        DB.execute("ALTER TABLE payments ADD COLUMN charge_id TEXT")
    # промокоды партнёров: пачка (batch) и чей код (ref, например id юзера у партнёра)
    ccols = [r[1] for r in DB.execute("PRAGMA table_info(codes)")]
    if "batch" not in ccols:
        DB.execute("ALTER TABLE codes ADD COLUMN batch TEXT")
    if "ref" not in ccols:
        DB.execute("ALTER TABLE codes ADD COLUMN ref TEXT")
    DB.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS codes_batch_ref ON codes(batch, ref)"
        " WHERE batch IS NOT NULL AND ref IS NOT NULL"
    )
    ucols = [r[1] for r in DB.execute("PRAGMA table_info(code_uses)")]
    if "used_at" not in ucols:
        DB.execute("ALTER TABLE code_uses ADD COLUMN used_at REAL")
    DB.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS payments_charge ON payments(charge_id)"
        " WHERE charge_id IS NOT NULL"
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


def device_count(acc) -> int:
    """Устройства аккаунта: то, на котором он создан, плюс вошедшие по коду."""
    own = acc["device_id"] or ""
    n = q(
        "SELECT COUNT(*) c FROM devices WHERE account_id=? AND device_id<>?",
        (acc["id"], own),
        one=True,
    )["c"]
    return n + (1 if own else 0)


def account_view(acc) -> dict:
    active = (not acc["blocked"]) and acc["expires_at"] > now()
    servers = load_servers()
    return {
        "token": acc["token"],
        "id": acc["id"],
        "created_at": iso(acc["created_at"]),
        "devices": device_count(acc),
        "max_devices": MAX_DEVICES,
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


def register(device_id: str, platform: str, trial: bool = True):
    """Аккаунт компьютера. trial=False — без пробного периода: дни даёт код."""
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
            now() + (TRIAL_DAYS * 86400 if trial else 0),
        ),
    )
    return q("SELECT * FROM accounts WHERE token=?", (token,), one=True), True


def extend(acc_id: int, days: float, amount="", source="admin", charge_id=None, paid=True):
    """Продлевает доступ. paid=False — бонус (код, рефералка): не отменяет «пробный»."""
    acc = q("SELECT * FROM accounts WHERE id=?", (acc_id,), one=True)
    if not acc:
        return None
    base = max(acc["expires_at"], now())
    q("UPDATE accounts SET expires_at=? WHERE id=?", (base + days * 86400, acc_id))
    if paid:
        q(
            "INSERT INTO payments(account_id, days, amount, source, created_at, charge_id)"
            " VALUES (?,?,?,?,?,?)",
            (acc_id, days, str(amount), source, now(), charge_id),
        )
    return q("SELECT * FROM accounts WHERE id=?", (acc_id,), one=True)


class CodeError(Exception):
    """bad_code | code_used | code_expired | device_limit"""


CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # без 0/O и 1/I


def new_code(n=8) -> str:
    raw = "".join(secrets.choice(CODE_ALPHABET) for _ in range(n))
    return raw[:4] + "-" + raw[4:]


def norm_code(code: str) -> str:
    c = "".join(ch for ch in str(code).upper() if ch.isalnum())
    return c[:4] + "-" + c[4:] if len(c) == 8 else c


def get_code(code: str):
    for c in {norm_code(code), str(code).strip()}:
        row = q("SELECT * FROM codes WHERE code=?", (c,), one=True)
        if row:
            return row
    return None


def add_device(acc_id: int, device_id: str, platform: str):
    device_id = (device_id or "").strip()[:128]
    if not device_id:
        return
    if q("SELECT 1 FROM devices WHERE account_id=? AND device_id=?", (acc_id, device_id), one=True):
        return
    acc = q("SELECT * FROM accounts WHERE id=?", (acc_id,), one=True)
    if acc and acc["device_id"] == device_id:
        return
    if acc and device_count(acc) >= MAX_DEVICES:
        raise CodeError("device_limit")
    q(
        "INSERT INTO devices(account_id, device_id, platform, created_at) VALUES (?,?,?,?)",
        (acc_id, device_id, (platform or "")[:32], now()),
    )


def login_code(acc_id: int) -> dict:
    """Одноразовый код входа в аккаунт на другом устройстве."""
    code = new_code()
    q(
        "INSERT INTO codes(code, kind, account_id, max_uses, expires_at, created_at)"
        " VALUES (?,?,?,?,?,?)",
        (code, "login", acc_id, 1, now() + LOGIN_CODE_MINUTES * 60, now()),
    )
    return {"code": code, "minutes": LOGIN_CODE_MINUTES}


def use_code(code: str, acc=None, device_id="", platform=""):
    """Применяет код. Возвращает аккаунт, которым должно пользоваться приложение.

    login: приложение входит в аккаунт из бота (тот же срок, те же ключи).
    days:  к аккаунту acc (или новому) добавляются бонусные дни.
    """
    row = get_code(code)
    if not row:
        raise CodeError("bad_code")
    if row["expires_at"] and row["expires_at"] < now():
        raise CodeError("code_expired")
    if row["uses"] >= row["max_uses"]:
        raise CodeError("code_used")
    if row["kind"] == "login":
        target = q("SELECT * FROM accounts WHERE id=?", (row["account_id"],), one=True)
        if not target:
            raise CodeError("bad_code")
        add_device(target["id"], device_id, platform)
        q("UPDATE codes SET uses=uses+1 WHERE code=?", (row["code"],))
        return target
    if acc is None:
        # С 8 дек 2026 приложение пускает только по партнёрскому коду:
        # новый аккаунт получает ровно дни кода, без пробного периода.
        acc, _ = register(device_id, platform, trial=False)
    if q("SELECT 1 FROM code_uses WHERE code=? AND account_id=?", (row["code"], acc["id"]), one=True):
        raise CodeError("code_used")
    q(
        "INSERT INTO code_uses(code, account_id, used_at) VALUES (?,?,?)",
        (row["code"], acc["id"], now()),
    )
    q("UPDATE codes SET uses=uses+1 WHERE code=?", (row["code"],))
    return extend(acc["id"], row["days"], source="code:" + row["code"], paid=False)


# ---------------------------------------------------------------- master: Telegram-бот


def tg_user(tg_id: int):
    return q("SELECT * FROM tg_users WHERE tg_id=?", (tg_id,), one=True)


def bot_get_user(tg_id: int, lang="", ref=None):
    """Пользователь бота и его аккаунт; новому — аккаунт с пробным периодом."""
    u = tg_user(tg_id)
    if not u:
        acc, _ = register("", "telegram")
        ref_by = None
        try:
            ref_by = int(ref) if ref not in (None, "") else None
        except (TypeError, ValueError):
            ref_by = None
        if ref_by == tg_id or (ref_by and not tg_user(ref_by)):
            ref_by = None
        q(
            "INSERT INTO tg_users(tg_id, account_id, lang, ref_by, created_at) VALUES (?,?,?,?,?)",
            (tg_id, acc["id"], (lang or "")[:8], ref_by, now()),
        )
        log("new tg user", tg_id, "account", acc["id"], "ref", ref_by)
        u = tg_user(tg_id)
    return u


def bot_view(u) -> dict:
    acc = q("SELECT * FROM accounts WHERE id=?", (u["account_id"],), one=True)
    v = account_view(acc)
    v["tg_id"] = u["tg_id"]
    v["lang"] = u["lang"] or ""
    v["sub_url"] = SUB_BASE + acc["token"]
    v["ref_count"] = q("SELECT COUNT(*) c FROM tg_users WHERE ref_by=?", (u["tg_id"],), one=True)["c"]
    v["ref_paid"] = q(
        "SELECT COUNT(*) c FROM tg_users WHERE ref_by=? AND ref_paid=1", (u["tg_id"],), one=True
    )["c"]
    v["ref_days"] = REF_DAYS
    return v


def bot_paid(tg_id: int, days: float, amount: str, charge_id: str) -> dict:
    """Оплата из бота. Повтор с тем же charge_id ничего не меняет."""
    u = tg_user(tg_id)
    if not u:
        u = bot_get_user(tg_id)
    if charge_id and q("SELECT 1 FROM payments WHERE charge_id=?", (charge_id,), one=True):
        return {"duplicate": True, **bot_view(u)}
    extend(u["account_id"], days, amount, "telegram_stars", charge_id or None)
    log("tg paid", tg_id, days, amount)
    rewarded = None
    if u["ref_by"] and not u["ref_paid"]:
        q("UPDATE tg_users SET ref_paid=1 WHERE tg_id=?", (tg_id,))
        ref = tg_user(u["ref_by"])
        if ref and REF_DAYS > 0:
            extend(ref["account_id"], REF_DAYS, source=f"ref:{tg_id}", paid=False)
            rewarded = ref["tg_id"]
    out = bot_view(tg_user(tg_id))
    out["ref_rewarded"] = rewarded
    return out


# ---------------------------------------------------------------- master: промокоды партнёров

BATCH_OK = set("abcdefghijklmnopqrstuvwxyz0123456789_-")


def clean_batch(b) -> str:
    b = str(b or "").strip().lower()
    if not 1 <= len(b) <= 32 or not set(b) <= BATCH_OK:
        raise CodeError("bad_batch")
    return b


def partner_issue(batch: str, ref: str, days: float, valid_days=None) -> dict:
    """Личный код юзера партнёра: один на (batch, ref). Повторный вызов отдаёт тот же код."""
    batch = clean_batch(batch)
    ref = str(ref or "").strip()[:64]
    if not ref:
        raise CodeError("bad_ref")
    if not 0 < days <= 366:
        raise CodeError("bad_days")
    row = q("SELECT * FROM codes WHERE batch=? AND ref=?", (batch, ref), one=True)
    created = False
    if not row:
        for _ in range(5):
            code = new_code()
            try:
                q(
                    "INSERT INTO codes(code, kind, days, max_uses, expires_at, created_at, batch, ref)"
                    " VALUES (?,?,?,?,?,?,?,?)",
                    (
                        code,
                        "days",
                        float(days),
                        1,
                        now() + float(valid_days) * 86400 if valid_days else None,
                        now(),
                        batch,
                        ref,
                    ),
                )
                created = True
                break
            except sqlite3.IntegrityError:
                # тот же ref уже успел получить код в соседнем запросе, или совпал сам код
                if q("SELECT 1 FROM codes WHERE batch=? AND ref=?", (batch, ref), one=True):
                    break
        row = q("SELECT * FROM codes WHERE batch=? AND ref=?", (batch, ref), one=True)
        if not row:
            raise CodeError("server_busy")
    return {"code": row["code"], "days": row["days"], "created": created, **promo_state(row)}


def promo_state(row) -> dict:
    use = q(
        "SELECT cu.account_id, cu.used_at, a.platform, a.expires_at FROM code_uses cu"
        " LEFT JOIN accounts a ON a.id = cu.account_id WHERE cu.code=? LIMIT 1",
        (row["code"],),
        one=True,
    )
    return {
        "issued_at": iso(row["created_at"]),
        "expires_at": iso(row["expires_at"]) if row["expires_at"] else None,
        "activated": bool(row["uses"]),
        "activated_at": iso(use["used_at"]) if use and use["used_at"] else None,
        "account_id": use["account_id"] if use else None,
        "platform": (use["platform"] or "") if use else "",
        "vpn_until": iso(use["expires_at"]) if use and use["expires_at"] else None,
    }


def partner_list(batch: str) -> dict:
    batch = clean_batch(batch)
    rows = q(
        "SELECT c.*, cu.account_id used_by, cu.used_at, a.platform, a.expires_at vpn_until FROM codes c"
        " LEFT JOIN code_uses cu ON cu.code = c.code"
        " LEFT JOIN accounts a ON a.id = cu.account_id"
        " WHERE c.batch=? ORDER BY c.created_at DESC",
        (batch,),
    )
    codes = [
        {
            "code": r["code"],
            "ref": r["ref"],
            "days": r["days"],
            "issued_at": iso(r["created_at"]),
            "expires_at": iso(r["expires_at"]) if r["expires_at"] else None,
            "activated": bool(r["uses"]),
            "activated_at": iso(r["used_at"]) if r["used_at"] else None,
            "account_id": r["used_by"],
            "platform": r["platform"] or "",
            "vpn_until": iso(r["vpn_until"]) if r["vpn_until"] else None,
        }
        for r in rows
    ]
    return {
        "batch": batch,
        "issued": len(codes),
        "activated": sum(1 for c in codes if c["activated"]),
        "codes": codes,
    }


def partner_extend(batch: str, code: str, days: float) -> dict:
    """Продлевает срок по коду партнёра. Активированный код: дни идут на аккаунт, который его
    активировал. Ещё не активированный: растёт число дней самого кода (не больше 366)."""
    batch = clean_batch(batch)
    if not 0 < days <= 366:
        raise CodeError("bad_days")
    row = get_code(code)
    if not row or row["batch"] != batch:
        raise CodeError("bad_code")
    use = q("SELECT account_id FROM code_uses WHERE code=? LIMIT 1", (row["code"],), one=True)
    if use:
        if not extend(use["account_id"], float(days), source=f"partner:{batch}", paid=False):
            raise CodeError("bad_code")
        mode = "account"
    else:
        if row["days"] + days > 366:
            raise CodeError("bad_days")
        q("UPDATE codes SET days=days+? WHERE code=?", (float(days), row["code"]))
        mode = "code"
    row = get_code(row["code"])
    return {"code": row["code"], "days": row["days"], "extended": float(days), "mode": mode, **promo_state(row)}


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
            if path == "/api/v1/partner/promo":
                if not (self._is(PARTNER_TOKEN) or self._is(ADMIN_TOKEN)):
                    return self._send(403, {"error": "forbidden"})
                qs = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
                return self._send(200, partner_list(qs.get("batch", [""])[0]))
            if path == "/bot/user":
                if not self._is(BOT_SECRET):
                    return self._send(403, {"error": "forbidden"})
                qs = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
                u = bot_get_user(int(qs.get("tg_id", ["0"])[0]))
                return self._send(200, bot_view(u))
            if path == "/admin/tg-users":
                # для рассылки в боте: кому писать и на каком языке
                if not self._is(ADMIN_TOKEN):
                    return self._send(403, {"error": "forbidden"})
                rows = q("SELECT tg_id, lang FROM tg_users ORDER BY created_at")
                return self._send(200, {"users": [{"tg_id": r["tg_id"], "lang": r["lang"] or ""} for r in rows]})
            if path == "/admin/stats":
                if not self._is(ADMIN_TOKEN):
                    return self._send(403, {"error": "forbidden"})
                total = q("SELECT COUNT(*) c FROM accounts", one=True)["c"]
                active = q("SELECT COUNT(*) c FROM accounts WHERE expires_at>?", (now(),), one=True)["c"]
                paid = q("SELECT COUNT(DISTINCT account_id) c FROM payments", one=True)["c"]
                return self._send(200, {"accounts": total, "active": active, "paid": paid})
            return self._send(404, {"error": "not_found"})
        except CodeError as e:
            return self._send(400, {"error": str(e)})
        except Exception as e:  # noqa
            log("GET error", path, repr(e))
            return self._send(500, {"error": "server_error"})

    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        body = self._json()
        try:
            if path == "/api/v1/register":
                code = str(body.get("code", "")).strip()
                if code:
                    acc = find_account(body.get("device_id", "")) if body.get("device_id") else None
                    acc = use_code(code, acc, body.get("device_id", ""), body.get("platform", ""))
                    return self._send(200, account_view(acc))
                # Без кода — только уже существующий аккаунт этого компьютера.
                dev = str(body.get("device_id", "")).strip()[:128]
                acc = (
                    q("SELECT * FROM accounts WHERE device_id=?", (dev,), one=True)
                    if dev
                    else None
                )
                if not acc:
                    return self._send(403, {"error": "code_required"})
                return self._send(200, account_view(acc))
            if path == "/api/v1/redeem":
                acc = q("SELECT * FROM accounts WHERE token=?", (self._bearer(),), one=True)
                if not acc:
                    return self._send(401, {"error": "unknown_token"})
                acc = use_code(
                    str(body.get("code", "")), acc, acc["device_id"] or "", acc["platform"] or ""
                )
                return self._send(200, account_view(acc))
            if path == "/api/v1/login-code":
                # Код, чтобы войти в этот же аккаунт на другом устройстве.
                acc = q("SELECT * FROM accounts WHERE token=?", (self._bearer(),), one=True)
                if not acc:
                    return self._send(401, {"error": "unknown_token"})
                return self._send(200, login_code(acc["id"]))
            if path == "/api/v1/partner/promo":
                if not (self._is(PARTNER_TOKEN) or self._is(ADMIN_TOKEN)):
                    return self._send(403, {"error": "forbidden"})
                return self._send(
                    200,
                    partner_issue(
                        body.get("batch", ""),
                        body.get("ref", ""),
                        float(body.get("days", 90) or 0),
                        body.get("valid_days"),
                    ),
                )
            if path == "/api/v1/partner/promo/extend":
                if not (self._is(PARTNER_TOKEN) or self._is(ADMIN_TOKEN)):
                    return self._send(403, {"error": "forbidden"})
                return self._send(
                    200,
                    partner_extend(
                        body.get("batch", ""),
                        body.get("code", ""),
                        float(body.get("days", 0) or 0),
                    ),
                )
            if path.startswith("/bot/"):
                if not self._is(BOT_SECRET):
                    return self._send(403, {"error": "forbidden"})
                tg_id = int(body.get("tg_id", 0))
                if tg_id <= 0:
                    return self._send(400, {"error": "bad_tg_id"})
                if path == "/bot/user":
                    u = bot_get_user(tg_id, body.get("lang", ""), body.get("ref"))
                    return self._send(200, bot_view(u))
                if path == "/bot/lang":
                    bot_get_user(tg_id)
                    q("UPDATE tg_users SET lang=? WHERE tg_id=?", (str(body.get("lang", ""))[:8], tg_id))
                    return self._send(200, bot_view(tg_user(tg_id)))
                if path == "/bot/code":
                    u = bot_get_user(tg_id)
                    return self._send(200, login_code(u["account_id"]))
                if path == "/bot/redeem":
                    u = bot_get_user(tg_id)
                    row = get_code(str(body.get("code", "")))
                    if not row or row["kind"] != "days":
                        raise CodeError("bad_code")
                    acc = q("SELECT * FROM accounts WHERE id=?", (u["account_id"],), one=True)
                    use_code(row["code"], acc)
                    out = bot_view(tg_user(tg_id))
                    out["bonus_days"] = row["days"]
                    return self._send(200, out)
                if path == "/bot/paid":
                    days = float(body.get("days", 0))
                    if not 0 < days <= 3660:
                        return self._send(400, {"error": "bad_days"})
                    return self._send(
                        200,
                        bot_paid(tg_id, days, str(body.get("amount", "")), str(body.get("charge_id", ""))),
                    )
                return self._send(404, {"error": "not_found"})
            if path == "/admin/code":
                if not self._is(ADMIN_TOKEN):
                    return self._send(403, {"error": "forbidden"})
                code = norm_code(body.get("code") or new_code())
                q(
                    "INSERT INTO codes(code, kind, days, max_uses, expires_at, created_at)"
                    " VALUES (?,?,?,?,?,?)",
                    (
                        code,
                        "days",
                        float(body.get("days", 30)),
                        int(body.get("uses", 1)),
                        now() + float(body["valid_days"]) * 86400 if body.get("valid_days") else None,
                        now(),
                    ),
                )
                return self._send(200, {"code": code})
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
        except CodeError as e:
            return self._send(400, {"error": str(e)})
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
