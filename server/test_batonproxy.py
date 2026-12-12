"""Тесты batonproxy.py.

python3 -m unittest server/test_batonproxy.py
С настоящим Xray (XRAY_BIN=/путь/к/xray) ещё поднимает прокси на 127.0.0.1 и ходит
через него по SOCKS5 и HTTP, проверяет пароль и запрет SMTP.
"""

import http.server
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.request

sys.path.insert(0, os.path.dirname(__file__))
import batonproxy as bp  # noqa: E402

NODE_CFG = {
    "inbounds": [{"tag": "vless-tcp", "port": 443, "protocol": "vless", "settings": {"clients": [{"id": "x", "email": "bv-1"}], "decryption": "none"}}],
    "outbounds": [{"tag": "direct", "protocol": "freedom"}, {"tag": "block", "protocol": "blackhole"}],
    "routing": {"rules": [{"type": "field", "ip": ["geoip:private"], "outboundTag": "block"}]},
}


class Build(unittest.TestCase):
    def test_add_ports_and_names(self):
        items = []
        a = bp.add(items, "funpay-main")
        b = bp.add(items, "funpay-a2", "203.0.113.7")
        self.assertEqual((a["port"], b["port"]), (bp.FIRST_PORT, bp.FIRST_PORT + 1))
        self.assertNotEqual(a["pass"], b["pass"])
        self.assertEqual(b["ip"], "203.0.113.7")
        with self.assertRaises(bp.ProxyError):
            bp.add(items, "funpay-main")
        with self.assertRaises(bp.ProxyError):
            bp.add(items, "Плохое имя")
        with self.assertRaises(bp.ProxyError):
            bp.add(items, "v6", "2001:db8::1")
        self.assertEqual(len(bp.remove(items, "funpay-main")), 1)

    def test_build_keeps_vless_and_is_idempotent(self):
        items = []
        bp.add(items, "a", "203.0.113.7")
        bp.add(items, "b")
        c1 = bp.build(NODE_CFG, items)
        c2 = bp.build(c1, items)
        self.assertEqual(c1, c2)
        self.assertEqual(c1["inbounds"][0], NODE_CFG["inbounds"][0])
        tags = [ib["tag"] for ib in c1["inbounds"]]
        self.assertEqual(tags, ["vless-tcp", "px-a", "px-b"])
        out = {ob["tag"]: ob for ob in c1["outbounds"]}
        self.assertEqual(out["px-a-out"]["sendThrough"], "203.0.113.7")
        self.assertNotIn("sendThrough", out["px-b-out"])
        rules = c1["routing"]["rules"]
        self.assertEqual(rules[0]["outboundTag"], "block")  # SMTP первым
        self.assertEqual(rules[-1]["outboundTag"], "px-b-out")
        # без прокси конфиг узла возвращается как был
        self.assertEqual(bp.build(c1, []), bp.build(NODE_CFG, []))
        self.assertEqual(bp.build(c1, [])["inbounds"], NODE_CFG["inbounds"])


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


XRAY = os.environ.get("XRAY_BIN") or shutil.which("xray")


@unittest.skipUnless(XRAY and shutil.which("curl"), "нет xray или curl")
class Live(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = b"ok-" + self.client_address[0].encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *a):
                pass

        cls.web = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=cls.web.serve_forever, daemon=True).start()
        cls.smtp = socket.socket()
        cls.smtp.bind(("127.0.0.1", 0))
        cls.smtp.listen()
        cls.dir = tempfile.mkdtemp()
        os.environ["BATON_PROXY_ALLOW_PRIVATE"] = "1"
        cfg = json.loads(json.dumps(NODE_CFG))
        cfg["inbounds"][0]["port"] = free_port()
        cfg["routing"]["rules"] = []  # узел без запрета private: цель теста на 127.0.0.1
        items = []
        cls.p = bp.add(items, "funpay-main", "127.0.0.1", free_port())
        cls.old_block = bp.BLOCK_PORTS
        bp.BLOCK_PORTS += f",{cls.smtp.getsockname()[1]}"  # свой «SMTP» на свободном порту
        cls.path = os.path.join(cls.dir, "config.json")
        with open(cls.path, "w") as f:
            json.dump(bp.build(cfg, items), f)
        cls.xray = subprocess.Popen([XRAY, "run", "-c", cls.path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", cls.p["port"]), 0.2).close()
                break
            except OSError:
                time.sleep(0.1)

    @classmethod
    def tearDownClass(cls):
        cls.xray.kill()
        cls.xray.wait()
        bp.BLOCK_PORTS = cls.old_block
        cls.web.shutdown()
        cls.smtp.close()
        os.environ.pop("BATON_PROXY_ALLOW_PRIVATE", None)
        shutil.rmtree(cls.dir, ignore_errors=True)

    def curl(self, proxy, url):
        env = {k: v for k, v in os.environ.items() if "proxy" not in k.lower()}
        r = subprocess.run(["curl", "-s", "-m", "5", "--noproxy", "", "-x", proxy, url], capture_output=True, text=True, env=env)
        return r.returncode, r.stdout

    def url(self):
        return f"http://127.0.0.1:{self.web.server_address[1]}/"

    def test_socks5_and_http_with_password(self):
        p = self.p
        for scheme in ("socks5h", "http"):
            code, out = self.curl(f"{scheme}://{p['user']}:{p['pass']}@127.0.0.1:{p['port']}", self.url())
            self.assertEqual((code, out), (0, "ok-127.0.0.1"), scheme)

    def test_wrong_password_refused(self):
        p = self.p
        for scheme in ("socks5h", "http"):
            code, out = self.curl(f"{scheme}://{p['user']}:wrong@127.0.0.1:{p['port']}", self.url())
            self.assertNotEqual(out, "ok-127.0.0.1", scheme)

    def test_smtp_blocked(self):
        self.assertIn("25", self.old_block.split(","))
        p = self.p
        smtp = f"http://127.0.0.1:{self.smtp.getsockname()[1]}/"
        code, out = self.curl(f"socks5h://{p['user']}:{p['pass']}@127.0.0.1:{p['port']}", smtp)
        self.assertNotEqual(code, 0)
        self.smtp.settimeout(0.5)
        with self.assertRaises(socket.timeout):
            self.smtp.accept()  # до «почты» соединение не дошло

    def test_full_node_config_passes_xray_check(self):
        # с запретом private (нужен geoip.dat рядом с xray или в XRAY_LOCATION_ASSET)
        os.environ.pop("BATON_PROXY_ALLOW_PRIVATE", None)
        try:
            cfg = bp.build(NODE_CFG, [dict(self.p, ip="")])
        finally:
            os.environ["BATON_PROXY_ALLOW_PRIVATE"] = "1"
        path = os.path.join(self.dir, "full.json")
        with open(path, "w") as f:
            json.dump(cfg, f)
        t = subprocess.run([XRAY, "run", "-test", "-c", path], capture_output=True, text=True)
        self.assertEqual(t.returncode, 0, t.stdout + t.stderr)


if __name__ == "__main__":
    unittest.main()
