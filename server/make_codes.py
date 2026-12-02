#!/usr/bin/env python3
"""Выпуск бонусных кодов.

    python3 server/make_codes.py 100 --days 90 --note klinch > codes.txt

Печатает коды (их раздаём людям, в репозиторий НЕ кладём) и дописывает
их хеши в server/codes.json. После пуша в main сервер подхватит их за 5 минут.
"""
import argparse
import hashlib
import json
import os
import secrets

ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # без 0/O и 1/I
HERE = os.path.dirname(os.path.abspath(__file__))


def code_hash(code: str) -> str:  # то же, что в batond.py
    norm = "".join(ch for ch in code.upper() if ch.isalnum())
    return hashlib.pbkdf2_hmac("sha256", norm.encode(), b"batonvpn-code-v1", 200_000).hex()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("count", type=int)
    ap.add_argument("--days", type=float, default=90)
    ap.add_argument("--uses", type=int, default=1, help="сколько человек могут ввести один код")
    ap.add_argument("--note", default="")
    a = ap.parse_args()
    path = os.path.join(HERE, "codes.json")
    items = json.load(open(path)) if os.path.exists(path) else []
    for _ in range(a.count):
        raw = "".join(secrets.choice(ALPHABET) for _ in range(8))
        code = f"BATON-{raw[:4]}-{raw[4:]}"
        items.append({"hash": code_hash(code), "days": a.days, "uses": a.uses, "note": a.note})
        print(code)
    with open(path, "w") as f:
        json.dump(items, f, indent=0)
        f.write("\n")


if __name__ == "__main__":
    main()
