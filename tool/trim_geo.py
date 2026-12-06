#!/usr/bin/env python3
"""Оставляет в geoip.dat / geosite.dat только нужные приложению списки.

Полные файлы весят около 10 МБ, а конфиг Xray использует только
geosite:category-ru, geosite:category-gov-ru и geoip:ru (см.
lib/core/xray_config.dart). Формат файла — protobuf: список записей
(поле 1), у каждой записи первое поле — код списка. Записи копируются
байт в байт, без разбора остального.

    python3 tool/trim_geo.py geosite.dat CATEGORY-RU CATEGORY-GOV-RU
    python3 tool/trim_geo.py geoip.dat RU
"""
import sys


def varint(buf, i):
    shift = value = 0
    while True:
        b = buf[i]
        i += 1
        value |= (b & 0x7F) << shift
        if b < 0x80:
            return value, i
        shift += 7


def code_of(entry):
    """Первое строковое поле записи (country_code)."""
    i = 0
    while i < len(entry):
        key, i = varint(entry, i)
        field, wire = key >> 3, key & 7
        if wire == 2:
            n, i = varint(entry, i)
            if field == 1:
                return entry[i:i + n].decode().upper()
            i += n
        elif wire == 0:
            _, i = varint(entry, i)
        else:
            raise ValueError(f'неожиданный тип поля {wire}')
    return ''


def main():
    # Консоль Windows по умолчанию не в UTF-8: без этого print падает на кириллице.
    sys.stdout.reconfigure(encoding='utf-8')
    sys.stderr.reconfigure(encoding='utf-8')
    path, keep = sys.argv[1], {c.upper() for c in sys.argv[2:]}
    data = open(path, 'rb').read()
    out, found, i = bytearray(), set(), 0
    while i < len(data):
        start = i
        key, i = varint(data, i)
        if key != (1 << 3 | 2):
            raise ValueError('это не geoip/geosite.dat')
        n, i = varint(data, i)
        code = code_of(data[i:i + n])
        i += n
        if code in keep:
            out += data[start:i]
            found.add(code)
    missing = keep - found
    if missing:
        sys.exit(f'{path}: нет списков {", ".join(sorted(missing))}')
    open(path, 'wb').write(out)
    print(f'{path}: {len(data) // 1024} КБ -> {len(out) // 1024} КБ')


if __name__ == '__main__':
    main()
