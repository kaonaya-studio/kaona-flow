"""Tests of the engine access control.

Run: engine\\.venv\\Scripts\\python.exe -m unittest discover -s engine/tests -t .
They build a small app with the same middlewares as engine/main.py (importing main.py would
start Whisper, the audio devices and the keyboard hook), plus a check that main.py wires them.
"""

import ast
import ipaddress
import json
import os
import re
import shutil
import socket
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from fastapi import FastAPI, WebSocket
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from fastapi.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from engine import security

TOKEN = "jeton-de-test-" + "x" * 30
MOBILE = "jeton-mobile-de-test"
LOCAL = {"base_url": "http://127.0.0.1:18799", "client": ("127.0.0.1", 50000)}
REMOTE = {"base_url": "http://192.168.5.10:18799", "client": ("192.168.5.1", 50000)}


def build_app(static_dir: str) -> FastAPI:
    app = FastAPI()
    app.add_middleware(
        CORSMiddleware,
        allow_origins=security.allowed_origins(),
        allow_credentials=False,
        allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
        allow_headers=["Content-Type", "X-Kaona-Token"],
    )
    app.add_middleware(security.EngineAccessMiddleware, token=TOKEN)
    app.mount("/audio", StaticFiles(directory=static_dir), name="audio")

    @app.get("/api/history")
    def history():
        return [{"raw_text": "dictée inventée"}]

    @app.put("/api/keys")
    def keys():
        return {"ok": True}

    @app.post("/api/email-reply/paste")
    def paste():
        return {"ok": True}

    @app.post("/api/mobile/transcribe")
    def mobile():
        return {"text": "ok"}

    @app.websocket("/ws")
    async def ws(websocket: WebSocket):
        await websocket.accept()
        await websocket.send_json({"type": "connected"})
        await websocket.close()

    return app


class SecurityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        Path(cls.tmp.name, "a.wav").write_bytes(b"RIFF-fake")
        cls.app = build_app(cls.tmp.name)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        os.environ.pop("KAONA_MOBILE_TOKEN", None)

    def client(self, where=LOCAL):
        return TestClient(self.app, **where)

    def ws(self, c, headers=None, **kw):
        # The test client puts "testserver" in the Host of a WebSocket handshake: set it.
        return c.websocket_connect("/ws", headers={"Host": "127.0.0.1:18799", **(headers or {})}, **kw)

    # --- loopback, main token ---------------------------------------------------------------
    def test_without_token_401(self):
        c = self.client()
        for method, path in [("GET", "/api/history"), ("PUT", "/api/keys"),
                             ("POST", "/api/email-reply/paste"), ("GET", "/audio/a.wav"),
                             ("POST", "/api/mobile/transcribe")]:
            self.assertEqual(c.request(method, path).status_code, 401, path)

    def test_wrong_token_401(self):
        r = self.client().get("/api/history", headers={"X-Kaona-Token": TOKEN[:-1] + "y"})
        self.assertEqual(r.status_code, 401)

    def test_with_token_ok(self):
        c = self.client()
        h = {"X-Kaona-Token": TOKEN}
        self.assertEqual(c.get("/api/history", headers=h).json()[0]["raw_text"], "dictée inventée")
        self.assertEqual(c.put("/api/keys", headers=h).status_code, 200)
        self.assertEqual(c.get("/audio/a.wav", headers=h).status_code, 200)
        self.assertEqual(c.post("/api/mobile/transcribe", headers=h).status_code, 200)

    def test_query_token_not_accepted(self):
        self.assertEqual(self.client().get(f"/api/history?token={TOKEN}").status_code, 401)

    # --- origin, host, CORS -----------------------------------------------------------------
    def test_bad_origin_refused_even_with_token(self):
        r = self.client().get("/api/history", headers={"X-Kaona-Token": TOKEN, "Origin": "https://evil.example"})
        self.assertEqual(r.status_code, 403)

    def test_interface_origins_ok(self):
        for origin in ("null", "file://", "http://127.0.0.1:5179", "http://localhost:5179"):
            r = self.client().get("/api/history", headers={"X-Kaona-Token": TOKEN, "Origin": origin})
            self.assertEqual(r.status_code, 200, origin)
            self.assertEqual(r.headers.get("access-control-allow-origin"), origin)
            self.assertNotIn("access-control-allow-credentials", r.headers)

    def test_preflight(self):
        c = self.client()
        pre = {"Access-Control-Request-Method": "PUT", "Access-Control-Request-Headers": "x-kaona-token"}
        ok = c.options("/api/keys", headers={**pre, "Origin": "http://127.0.0.1:5179"})
        self.assertEqual(ok.status_code, 200)
        bad = c.options("/api/keys", headers={**pre, "Origin": "https://evil.example"})
        self.assertEqual(bad.status_code, 403)

    def test_dns_rebinding_host_refused(self):
        r = self.client().get("/api/history", headers={"X-Kaona-Token": TOKEN, "Host": "evil.example:18799"})
        self.assertEqual(r.status_code, 403)
        for host in ("localhost:18799", "[::1]:18799", "127.0.0.1"):
            r = self.client().get("/api/history", headers={"X-Kaona-Token": TOKEN, "Host": host})
            self.assertEqual(r.status_code, 200, host)

    # --- websocket --------------------------------------------------------------------------
    def test_ws_rebinding_host_refused(self):
        with self.assertRaises(WebSocketDisconnect):
            with self.ws(self.client(), headers={"X-Kaona-Token": TOKEN, "Host": "evil.example"}) as ws:
                ws.receive_json()

    def test_ws_without_token_refused(self):
        with self.assertRaises(WebSocketDisconnect):
            with self.ws(self.client()) as ws:
                ws.receive_json()

    def test_ws_bad_origin_refused(self):
        with self.assertRaises(WebSocketDisconnect):
            with self.ws(self.client(), headers={"X-Kaona-Token": TOKEN, "Origin": "https://evil.example"}) as ws:
                ws.receive_json()

    def test_ws_with_header_token(self):
        with self.ws(self.client(), headers={"X-Kaona-Token": TOKEN}) as ws:
            self.assertEqual(ws.receive_json()["type"], "connected")

    def test_ws_with_subprotocol_token(self):
        with self.ws(self.client(), headers={"Origin": "file://"},
                     subprotocols=["kaona", "kaona-token." + TOKEN]) as ws:
            self.assertEqual(ws.accepted_subprotocol, "kaona")  # the token is not echoed back
            self.assertEqual(ws.receive_json()["type"], "connected")

    def test_ws_wrong_subprotocol_token(self):
        with self.assertRaises(WebSocketDisconnect):
            with self.ws(self.client(), subprotocols=["kaona", "kaona-token.faux"]) as ws:
                ws.receive_json()

    # --- requests from another machine ------------------------------------------------------
    def test_remote_mobile_refused_without_env_token(self):
        r = self.client(REMOTE).post("/api/mobile/transcribe", headers={"X-Kaona-Mobile-Token": "n'importe"})
        self.assertEqual(r.status_code, 403)

    def test_remote_only_mobile_route_with_mobile_token(self):
        os.environ["KAONA_MOBILE_TOKEN"] = MOBILE
        c = self.client(REMOTE)
        self.assertEqual(c.post("/api/mobile/transcribe", headers={"X-Kaona-Mobile-Token": MOBILE}).status_code, 200)
        self.assertEqual(c.post("/api/mobile/transcribe", headers={"Authorization": "Bearer " + MOBILE}).status_code, 200)
        self.assertEqual(c.post("/api/mobile/transcribe", headers={"X-Kaona-Mobile-Token": "faux"}).status_code, 403)
        self.assertEqual(c.post("/api/mobile/transcribe").status_code, 403)
        # The main token does not open anything from the network, nor the mobile token elsewhere.
        for h in ({"X-Kaona-Token": TOKEN}, {"X-Kaona-Mobile-Token": MOBILE}):
            self.assertEqual(c.get("/api/history", headers=h).status_code, 403)
            self.assertEqual(c.put("/api/keys", headers=h).status_code, 403)
            self.assertEqual(c.get("/audio/a.wav", headers=h).status_code, 403)
        # Not from a web page either.
        r = c.post("/api/mobile/transcribe", headers={"X-Kaona-Mobile-Token": MOBILE, "Origin": "https://evil.example"})
        self.assertEqual(r.status_code, 403)
        with self.assertRaises(WebSocketDisconnect):
            with self.ws(c, headers={"X-Kaona-Token": TOKEN}) as ws:
                ws.receive_json()

    def test_local_mobile_token_only_on_mobile_route(self):
        os.environ["KAONA_MOBILE_TOKEN"] = MOBILE
        c = self.client()
        self.assertEqual(c.post("/api/mobile/transcribe", headers={"X-Kaona-Mobile-Token": MOBILE}).status_code, 200)
        self.assertEqual(c.get("/api/history", headers={"X-Kaona-Mobile-Token": MOBILE}).status_code, 401)

    # --- token file ---------------------------------------------------------------------------
    def test_token_file_roundtrip(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "sub" / "engine-token"
            security.write_token_file("abc", p)
            self.assertEqual(p.read_text(), "abc")
            security.remove_token_file("autre", p)
            self.assertTrue(p.exists())  # never removes another engine's token
            security.remove_token_file("abc", p)
            self.assertFalse(p.exists())

    def test_tokens_are_random(self):
        a, b = security.generate_token(), security.generate_token()
        self.assertNotEqual(a, b)
        self.assertGreaterEqual(len(a), 40)


class MainWiringTests(unittest.TestCase):
    """engine/main.py cannot be imported in a test; check its wiring by reading it."""

    src = (Path(__file__).resolve().parents[1] / "main.py").read_text(encoding="utf-8")

    def test_default_host_loopback(self):
        self.assertIn('os.environ.get("KAONA_HOST", "127.0.0.1")', self.src)
        self.assertNotIn('"0.0.0.0")', self.src)

    def test_cors_and_middleware(self):
        self.assertNotIn('allow_origins=["*"]', self.src)
        self.assertNotIn("allow_credentials=True", self.src)
        cors = self.src.index("CORSMiddleware,\n")
        guard = self.src.index("app.add_middleware(engine_security.EngineAccessMiddleware")
        self.assertLess(cors, guard)  # added after CORS = outermost layer
        self.assertLess(guard, self.src.index('app.mount("/audio"'))

    def test_token_written_at_startup(self):
        self.assertTrue(re.search(r"write_token_file\(ENGINE_TOKEN\)", self.src))


# ---------------------------------------------------------------------------
# Aucun serveur du moteur n'écoute sur toutes les interfaces.
# ---------------------------------------------------------------------------
ENGINE_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = ENGINE_DIR.parent
_SKIPPED_DIRS = {".venv", "venv", "site-packages", "tests", "__pycache__"}
_WILDCARD_IPV4 = re.compile(r"(?<![\d.])0\.0\.0\.0(?![\d.])")
_HOST_KEYWORDS = {"host", "hostname", "bind", "listen", "address"}

# Exceptions justifiées : (fichier, nom du paramètre). Par paramètre, jamais par numéro de ligne.
WILDCARD_ALLOWLIST = {
    # httpx.HTTPTransport(local_address="0.0.0.0") fixe l'adresse SOURCE d'une connexion sortante
    # (force l'IPv4 vers Groq/Gemini) : aucun socket n'écoute.
    ("engine/brain/llm_polish.py", "local_address"),
}


def _engine_sources():
    for path in sorted(ENGINE_DIR.rglob("*.py")):
        rel = path.relative_to(ENGINE_DIR)
        if any(part in _SKIPPED_DIRS for part in rel.parts[:-1]):
            continue
        yield path


def find_wildcard_binds(source: str, rel: str):
    """Liste (fichier, ligne, paramètre) des chaînes « 0.0.0.0 » (hors docstrings) et des hôtes « :: » / vides."""
    tree = ast.parse(source)
    docstrings = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            body = getattr(node, "body", [])
            if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant):
                docstrings.add(id(body[0].value))
    parents = {}
    for node in ast.walk(tree):
        for child in ast.iter_child_nodes(node):
            parents[id(child)] = node
    found = []
    for node in ast.walk(tree):
        if not (isinstance(node, ast.Constant) and isinstance(node.value, str)) or id(node) in docstrings:
            continue
        parent = parents.get(id(node))
        param = parent.arg if isinstance(parent, ast.keyword) else ""
        hit = bool(_WILDCARD_IPV4.search(node.value))
        if not hit and param in _HOST_KEYWORDS and node.value.strip() in ("", "::", "[::]"):
            hit = True
        if hit and (rel, param) not in WILDCARD_ALLOWLIST:
            found.append((rel, node.lineno, param))
    return found


class NoWildcardListenTests(unittest.TestCase):
    def test_engine_never_binds_all_interfaces(self):
        files = list(_engine_sources())
        self.assertGreater(len(files), 20)  # le parcours trouve bien le moteur
        self.assertIn(ENGINE_DIR / "mobile_gateway.py", files)
        found = []
        for path in files:
            rel = path.relative_to(REPO_ROOT).as_posix()
            found += find_wildcard_binds(path.read_text(encoding="utf-8"), rel)
        self.assertEqual(found, [], "écoute sur toutes les interfaces : " + repr(found))

    def test_detector_catches_server_calls(self):
        bad = (
            'uvicorn.Config(app, host="0.0.0.0", port=1)\n'
            'uvicorn.run(app, "0.0.0.0", 18766)\n'
            's.bind(("0.0.0.0", 18766))\n'
            'serve(app, host="::")\n'
            'HOST = "0.0.0.0"\n'
        )
        self.assertEqual(len(find_wildcard_binds(bad, "engine/x.py")), 5)

    def test_detector_ignores_docstrings_and_allowlist(self):
        ok = (
            '"""Ancienne passerelle sur 0.0.0.0:18766."""\n'
            'KEY = "{0.0.0.00000000}."\n'
            'httpx.HTTPTransport(local_address="0.0.0.0")\n'
        )
        self.assertEqual(find_wildcard_binds(ok, "engine/brain/llm_polish.py"), [])
        self.assertEqual(len(find_wildcard_binds(ok, "engine/autre.py")), 1)


class _GatewayDB:
    def get_settings(self):
        return {}


class _GatewayCoord:
    db = _GatewayDB()
    last_external_win_info = None


def _net(lan, tailscale=(), preferred=None):
    lan, tailscale = list(lan), list(tailscale)
    return {
        "hostname": "pc",
        "preferred_ip": preferred or (lan[0] if lan else (tailscale[0] if tailscale else "127.0.0.1")),
        "lan_ips": lan,
        "tailscale_ips": tailscale,
    }


class GatewayListenAddressTests(unittest.TestCase):
    """Choix de l'adresse d'écoute de la passerelle mobile."""

    def setUp(self):
        from engine import mobile_gateway as gwmod

        self.gwmod = gwmod
        self.tmp = Path(tempfile.mkdtemp())
        patcher = mock.patch.object(gwmod, "PAIRING_FILE", self.tmp / "mobile-pairing.json")
        patcher.start()
        self.addCleanup(patcher.stop)
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def gateway(self):
        return self.gwmod.MobilePairingGateway(_GatewayCoord())

    def test_private_ranges(self):
        ok = ("10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.5.10", "100.64.0.1",
              "100.127.255.254", "169.254.10.20")
        ko = ("0.0.0.0", "127.0.0.1", "8.8.8.8", "172.32.0.1", "100.63.255.255", "100.128.0.1",
              "100.1.2.3", "255.255.255.255", "", None, "pc.local", "::", "::1", "fe80::1", "192.168.5.300")
        for ip in ok:
            self.assertTrue(self.gwmod.is_private_listen_address(ip), ip)
        for ip in ko:
            self.assertFalse(self.gwmod.is_private_listen_address(ip), ip)

    def test_choose_pairing_ip_plus_tailscale(self):
        choose = self.gwmod.choose_listen_addresses
        cands = ["192.168.5.10", "192.168.5.1", "100.101.102.103"]
        self.assertEqual(choose("192.168.5.10", cands), ["192.168.5.10", "100.101.102.103"])
        self.assertEqual(choose("100.101.102.103", cands), ["100.101.102.103"])

    def test_choose_falls_back_to_private_only(self):
        choose = self.gwmod.choose_listen_addresses
        cands = ["192.168.5.10", "203.0.113.7", "100.101.102.103", "127.0.0.1", "0.0.0.0"]
        self.assertEqual(choose(None, cands), ["192.168.5.10", "100.101.102.103"])
        # Adresse appairée disparue (réseau changé) : jamais gardée.
        self.assertEqual(choose("192.168.5.1", cands), ["192.168.5.10", "100.101.102.103"])
        self.assertEqual(choose("203.0.113.7", cands), ["192.168.5.10", "100.101.102.103"])
        self.assertEqual(choose(None, ["203.0.113.7", "127.0.0.1"]), [])
        self.assertEqual(choose(None, []), [])

    def test_qr_host_is_always_listened_on(self):
        gw = self.gateway()
        cases = [
            (_net(["192.168.5.10", "192.168.5.1"], ["100.101.102.103"]), None),
            (_net(["192.168.5.10", "192.168.5.1"], ["100.101.102.103"]), "192.168.5.1"),
            (_net(["192.168.5.10"], ["100.101.102.103"]), "100.101.102.103"),
            (_net(["203.0.113.7", "192.168.5.10"]), None),
            (_net(["192.168.5.1"]), None),
        ]
        for net, selected in cases:
            with mock.patch.object(self.gwmod, "discover_host_network_ips", return_value=net):
                info = gw.get_pairing_info(selected_ip=selected)
            host = info["selected_ip"]
            self.assertIn(f"https://{host}:", info["continuity_url"])
            self.assertIn(f"host={host}&", info["deeplink_uri"])
            listen = self.gwmod.choose_listen_addresses(gw.listen_ip, net["lan_ips"] + net["tailscale_ips"])
            self.assertIn(host, listen, (net, selected))
            self.assertNotEqual(host, "203.0.113.7")

    def test_selected_ip_persisted_and_reused(self):
        net = _net(["192.168.5.10", "192.168.5.1"], ["100.101.102.103"])
        gw = self.gateway()
        with mock.patch.object(self.gwmod, "discover_host_network_ips", return_value=net):
            self.assertEqual(gw.get_pairing_info(selected_ip="192.168.5.1")["selected_ip"], "192.168.5.1")
            # Réouverture des réglages sans choix : le QR garde l'adresse appairée.
            self.assertEqual(gw.get_pairing_info()["selected_ip"], "192.168.5.1")
            # Adresse publique ou inconnue demandée : refusée.
            self.assertEqual(gw.get_pairing_info(selected_ip="203.0.113.7")["selected_ip"], "192.168.5.1")
            gw.rotate_token()
            again = self.gateway()
            self.assertEqual(again.listen_ip, "192.168.5.1")
            self.assertEqual(again.get_pairing_info()["selected_ip"], "192.168.5.1")

    def test_listen_ip_from_file_must_be_private(self):
        gw = self.gateway()
        data = json.loads(self.gwmod.PAIRING_FILE.read_text(encoding="utf-8"))
        data["listen_ip"] = "0.0.0.0"
        self.gwmod.PAIRING_FILE.write_text(json.dumps(data), encoding="utf-8")
        self.assertIsNone(self.gateway().listen_ip)
        self.assertEqual(gw.token, self.gateway().token)

    def test_relisten_when_network_changes(self):
        """Écoute réelle (127.0.0.x admis pour l'essai) : l'adresse disparue est abandonnée."""
        if not _can_bind("127.0.0.2"):
            # macOS n'a que 127.0.0.1 sur la boucle locale par défaut.
            self.skipTest("127.0.0.2 indisponible sur cette machine")
        gwmod = self.gwmod
        probe = socket.socket()
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()
        loopback = gwmod._LISTEN_NETWORKS + (ipaddress.ip_network("127.0.0.0/8"),)
        gw = self.gateway()
        gw.port = port
        gw.listen_ip = "127.0.0.1"
        state = {"net": _net(["127.0.0.1"])}
        with mock.patch.object(gwmod, "_LISTEN_NETWORKS", loopback), \
                mock.patch.object(gwmod, "discover_host_network_ips", side_effect=lambda: state["net"]):
            gw._wanted = True
            try:
                gw._apply_listen_addresses()
                self.assertEqual(gw._listening_on, ("127.0.0.1",))
                self.assertTrue(_wait_connectable("127.0.0.1", port))
                # Réseau changé : 127.0.0.1 disparaît, la machine a maintenant 127.0.0.2.
                state["net"] = _net(["127.0.0.2"])
                gw._apply_listen_addresses()
                self.assertEqual(gw._listening_on, ("127.0.0.2",))
                self.assertTrue(_wait_connectable("127.0.0.2", port))
                self.assertFalse(_connectable("127.0.0.1", port))
                # Plus aucune adresse privée : plus d'écoute du tout.
                state["net"] = _net([])
                gw._apply_listen_addresses()
                self.assertEqual(gw._listening_on, ())
                self.assertFalse(gw.is_running())
            finally:
                gw._wanted = False
                gw._apply_listen_addresses()
        self.assertFalse(_connectable("127.0.0.2", port))

    def test_start_stop_through_monitor(self):
        """start() et stop() ne bloquent pas : le fil de surveillance ouvre puis ferme l'écoute."""
        gwmod = self.gwmod
        probe = socket.socket()
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()
        loopback = gwmod._LISTEN_NETWORKS + (ipaddress.ip_network("127.0.0.0/8"),)
        gw = self.gateway()
        gw.port = port
        with mock.patch.object(gwmod, "_LISTEN_NETWORKS", loopback), \
                mock.patch.object(gwmod, "discover_host_network_ips", return_value=_net(["127.0.0.1"])):
            try:
                gw.stop()
                gw.start()
                gw.start()  # deuxième appel sans effet
                self.assertTrue(_wait_connectable("127.0.0.1", port))
                self.assertEqual(gw._listening_on, ("127.0.0.1",))
                gw.stop()
                gw.start()  # relance immédiate : pas de conflit de port
                deadline = time.time() + 10
                while time.time() < deadline and not gw.is_running():
                    time.sleep(0.05)
                self.assertTrue(_wait_connectable("127.0.0.1", port))
            finally:
                gw.stop()
                deadline = time.time() + 10
                while time.time() < deadline and _connectable("127.0.0.1", port):
                    time.sleep(0.1)
            self.assertFalse(_connectable("127.0.0.1", port))


def _can_bind(host):
    sock = socket.socket()
    try:
        sock.bind((host, 0))
        return True
    except OSError:
        return False
    finally:
        sock.close()


def _connectable(host, port):
    try:
        with socket.create_connection((host, port), timeout=0.5):
            return True
    except OSError:
        return False


def _wait_connectable(host, port, timeout=5.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if _connectable(host, port):
            return True
        time.sleep(0.05)
    return False


if __name__ == "__main__":
    unittest.main()
