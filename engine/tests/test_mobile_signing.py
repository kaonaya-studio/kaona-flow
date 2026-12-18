"""Passerelle mobile : requêtes signées et appairage v3 en TLS.

Le fichier d'appairage et le certificat sont redirigés vers un dossier temporaire : aucun test ne
lit ni ne remplace le vrai secret ou le vrai certificat de l'utilisateur.
"""

import hashlib
import hmac
import http.client
import ipaddress
import json
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from fastapi.testclient import TestClient

from engine import gateway_tls
from engine import mobile_gateway as gwmod
from engine.mobile_signing import MAX_CLOCK_SKEW_S, sign, sign_response, sign_v2

NONCE = "00112233445566778899aabbccddeeff"
VECTORS = [
    ("kaona-test-secret", "POST", "/api/mobile/ping", "1700000000", NONCE, b'{"a":1}',
     "ea269b265c264e0f9cac906b7bdbf9518e8434fe23c35c393b9c138af3745aa9"),
    ("k" * 80, "GET", "/api/mobile/ping", "1700000000", NONCE, b"",
     "b1b66d16bfbf2875215561622fde614d8acc813e89d6f1263e455aa186d5a8a7"),
    ("kaona-test-secret", "POST", "/api/mobile/continuity", "1700000000", NONCE, bytes(range(256)) * 300,
     "0aae6617f12f9f01eb100d0419e364494b48cc16977e8b824b22beadcbc30186"),
]
V3_VECTORS = json.loads((Path(__file__).parent / "vectors" / "gateway_v3.json").read_text(encoding="utf-8"))
NET = {"hostname": "pc", "preferred_ip": "192.168.5.10", "lan_ips": ["192.168.5.10"], "tailscale_ips": ["100.101.102.103"]}


class _DB:
    def __init__(self):
        self.settings = {}

    def get_settings(self):
        return dict(self.settings)


class _WS:
    def broadcast_threadsafe(self, _msg):
        pass


class _Coord:
    def __init__(self):
        self.db = _DB()
        self.ws_manager = _WS()
        self.last_external_win_info = None


class _GatewayCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.pairing = self.tmp / "mobile-pairing.json"
        patcher = mock.patch.object(gwmod, "PAIRING_FILE", self.pairing)
        patcher.start()
        self.addCleanup(patcher.stop)
        net = mock.patch.object(gwmod, "discover_host_network_ips", return_value=NET)
        net.start()
        self.addCleanup(net.stop)
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def make_gateway(self, tls=True):
        gw = gwmod.MobilePairingGateway(_Coord())
        return gw, TestClient(gw._build_gateway_app(tls=tls), base_url="https://testserver" if tls else "http://testserver")

    @staticmethod
    def signed_headers(secret, method, path, body=b"", ts=None, nonce=None):
        ts = str(int(time.time()) if ts is None else ts)
        nonce = nonce or secrets.token_hex(16)
        return {
            "X-Kaona-Timestamp": ts,
            "X-Kaona-Nonce": nonce,
            "X-Kaona-Signature": sign(secret, method, path, ts, nonce, body),
        }

    @staticmethod
    def device_headers(device_id, secret, method, path, body=b"", ts=None, nonce=None):
        ts = str(int(time.time()) if ts is None else ts)
        nonce = nonce or secrets.token_hex(16)
        return {
            "X-Kaona-Device": device_id,
            "X-Kaona-Timestamp": ts,
            "X-Kaona-Nonce": nonce,
            "X-Kaona-Signature": sign_v2(secret, device_id, method, path, ts, nonce, body),
        }

    def enroll(self, gw, client, name="iPhone test", platform="ios"):
        code = gw.get_pairing_info(issue_code=True)["enrollment_code"]
        resp = client.post("/api/mobile/v3/enroll", json={"code": code, "device_name": name, "platform": platform})
        self.assertEqual(resp.status_code, 200, resp.text)
        return resp.json()


class TestSignatureVectors(unittest.TestCase):
    def test_python_vectors(self):
        for secret, method, path, ts, nonce, body, expected in VECTORS:
            self.assertEqual(sign(secret, method, path, ts, nonce, body), expected)

    def test_v3_shared_vectors(self):
        for v in V3_VECTORS["requests"]:
            body = bytes.fromhex(v["body_hex"])
            self.assertEqual(
                sign_v2(v["secret"], v["device_id"], v["method"], v["path"], v["timestamp"], v["nonce"], body),
                v["signature"],
            )
            # Calcul indépendant de la chaîne canonique décrite dans mobile_signing.py.
            canon = "\n".join(["KAONA-HMAC-V2", v["device_id"], v["method"], v["path"], v["timestamp"], v["nonce"],
                               hashlib.sha256(body).hexdigest()])
            self.assertEqual(hmac.new(v["secret"].encode(), canon.encode(), hashlib.sha256).hexdigest(), v["signature"])
        for v in V3_VECTORS["responses"]:
            body = bytes.fromhex(v["body_hex"])
            self.assertEqual(sign_response(v["secret"], v["nonce"], v["status"], body, v["device_id"]), v["signature"])
            head = ["KAONA-HMAC-V2-RESP", v["device_id"]] if v["device_id"] else ["KAONA-HMAC-V1-RESP"]
            canon = "\n".join(head + [v["nonce"], str(v["status"]), hashlib.sha256(body).hexdigest()])
            self.assertEqual(hmac.new(v["secret"].encode(), canon.encode(), hashlib.sha256).hexdigest(), v["signature"])
        fp = V3_VECTORS["fingerprint"]
        self.assertEqual(hashlib.sha256(bytes.fromhex(fp["cert_der_hex"])).hexdigest(), fp["sha256_hex"])

    @unittest.skipUnless(shutil.which("node"), "node absent")
    def test_mic_page_javascript_matches(self):
        html = gwmod.CONTINUITY_MIC_HTML
        m = re.search(r"/\*KAONA_SIG_BEGIN\*/(.*?)/\*KAONA_SIG_END\*/", html, re.S)
        self.assertIsNotNone(m)
        payload = {
            "v1": [{"secret": s, "method": me, "path": p, "ts": t, "nonce": n, "body": list(b)} for s, me, p, t, n, b, _ in VECTORS],
            "req": V3_VECTORS["requests"],
            "resp": [r for r in V3_VECTORS["responses"] if r["device_id"]],
        }
        script = m.group(1) + """
const c = JSON.parse(require("fs").readFileSync(0, "utf8"));
const hx = h => Uint8Array.from(Buffer.from(h, "hex"));
process.stdout.write(JSON.stringify({
  v1: c.v1.map(x => kaonaSign(x.secret, x.method, x.path, x.ts, x.nonce, Uint8Array.from(x.body))),
  req: c.req.map(x => kaonaSignV2(x.secret, x.device_id, x.method, x.path, x.timestamp, x.nonce, hx(x.body_hex))),
  resp: c.resp.map(x => kaonaResponseSigV2(x.secret, x.device_id, x.nonce, x.status, hx(x.body_hex))),
}));
"""
        res = subprocess.run(["node", "-e", script], input=json.dumps(payload), capture_output=True, text=True, timeout=60)
        self.assertEqual(res.returncode, 0, res.stderr)
        # Tout le script de la page (pas seulement la signature) doit au moins se compiler.
        page = re.search(r"<script>(.*?)</script>", html, re.S).group(1)
        parse = subprocess.run(
            ["node", "-e", 'new Function(require("fs").readFileSync(0, "utf8"))'],
            input=page, capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(parse.returncode, 0, parse.stderr)
        out = json.loads(res.stdout)
        self.assertEqual(out["v1"], [e for *_, e in VECTORS])
        self.assertEqual(out["req"], [r["signature"] for r in payload["req"]])
        self.assertEqual(out["resp"], [r["signature"] for r in payload["resp"]])


class TestTlsIdentity(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_certificate_is_stable_and_well_formed(self):
        ident = gateway_tls.GatewayTlsIdentity(self.tmp / "tls")
        fp = ident.ensure()
        self.assertRegex(fp, r"^[0-9a-f]{64}$")
        self.assertEqual(gateway_tls.GatewayTlsIdentity(self.tmp / "tls").ensure(), fp)
        der = gateway_tls.pem_to_der(ident.cert_path.read_bytes())
        self.assertEqual(hashlib.sha256(der).hexdigest(), fp)
        self.assertIn(b"EC PRIVATE KEY", ident.key_path.read_bytes())
        ident.server_context()  # OpenSSL accepte la paire clé/certificat
        self.assertNotEqual(ident.regenerate(), fp)

    def test_corrupt_files_are_replaced(self):
        ident = gateway_tls.GatewayTlsIdentity(self.tmp / "tls")
        fp = ident.ensure()
        ident.key_path.write_bytes(b"pas une cle")
        self.assertNotEqual(gateway_tls.GatewayTlsIdentity(self.tmp / "tls").ensure(), fp)

    def test_ecdsa_signature_verifies(self):
        priv = 0xC9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721  # RFC 6979 A.2.5
        pub = gateway_tls._scalar_mult(priv, (gateway_tls._GX, gateway_tls._GY))
        self.assertEqual(pub[0], 0x60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6)
        r, s = gateway_tls.ecdsa_sign(priv, b"sample")
        # RFC 6979 A.2.5, P-256 / SHA-256, message « sample ».
        self.assertEqual(r, 0xEFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716)
        self.assertEqual(s, 0xF7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8)
        self.assertTrue(gateway_tls.ecdsa_verify(pub, b"sample", r, s))
        self.assertFalse(gateway_tls.ecdsa_verify(pub, b"other", r, s))

    def test_certificate_signature_with_cryptography_when_available(self):
        try:
            from cryptography import x509
            from cryptography.hazmat.primitives.asymmetric import ec
        except ImportError:
            self.skipTest("cryptography absent (normal sous Windows et macOS)")
        cert_pem, _ = gateway_tls.generate_self_signed("Kaona Flow test")
        cert = x509.load_pem_x509_certificate(cert_pem)
        cert.public_key().verify(cert.signature, cert.tbs_certificate_bytes, ec.ECDSA(cert.signature_hash_algorithm))

    def test_real_tls_handshake_and_fingerprint(self):
        ident = gateway_tls.GatewayTlsIdentity(self.tmp / "tls")
        fp = ident.ensure()
        srv = socket.socket()
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        port = srv.getsockname()[1]
        ctx = ident.server_context()

        def serve():
            conn, _ = srv.accept()
            with ctx.wrap_socket(conn, server_side=True) as tls:
                tls.sendall(b"ok")

        import threading
        t = threading.Thread(target=serve, daemon=True)
        t.start()
        client = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        client.check_hostname = False
        client.verify_mode = ssl.CERT_NONE
        with socket.create_connection(("127.0.0.1", port), timeout=10) as raw:
            with client.wrap_socket(raw) as tls:
                der = tls.getpeercert(binary_form=True)
                self.assertEqual(tls.recv(2), b"ok")
                self.assertIn(tls.version(), ("TLSv1.2", "TLSv1.3"))
        t.join(5)
        srv.close()
        self.assertEqual(hashlib.sha256(der).hexdigest(), fp)


class TestLegacyGatewayV1(_GatewayCase):
    """Ancienne écoute HTTP (apps déjà publiées), seulement si l'utilisateur la réactive."""

    def test_every_mobile_route_refuses_unsigned_requests_before_validation(self):
        gw, client = self.make_gateway(tls=False)
        routes = [r for r in client.app.routes if getattr(r, "path", "").startswith("/api/mobile/")]
        self.assertGreaterEqual(len(routes), 5)
        for r in routes:
            for method in r.methods:
                resp = client.request(method, r.path, content=b"{not json", headers={"X-Kaona-Mobile-Token": "wrong"})
                self.assertEqual(resp.status_code, 401, f"{method} {r.path}")
                self.assertEqual(resp.json()["reason"], "unsigned")
                gw._failed_auth_by_ip.clear()

    def test_pc_control_routes_never_served_in_clear(self):
        # L'agent PC et Prompt Architect ne sont pas servis par l'écoute HTTP.
        gw, client = self.make_gateway(tls=False)
        paths = [getattr(r, "path", "") for r in client.app.routes]
        self.assertFalse([p for p in paths if p.startswith(gwmod._PC_CONTROL_PREFIXES)], paths)
        for method, path, body in (
            ("POST", "/api/mobile/agent", b'{"instruction":"lock_pc"}'),
            ("GET", "/api/mobile/agent/logs", b""),
            ("POST", "/api/mobile/prompt-architect/inject", b'{"prompt_text":"x","target_hwnd":1}'),
        ):
            h = self.signed_headers(gw.token, method, path, body)
            h["Content-Type"] = "application/json"
            resp = client.request(method, path, content=body, headers=h)
            self.assertEqual(resp.status_code, 403, f"{method} {path}")
            self.assertEqual(resp.json()["reason"], "tls_required")
        # Toujours servies sur l'écoute TLS.
        tls_paths = [getattr(r, "path", "") for r in gw._build_gateway_app(tls=True).routes]
        self.assertIn("/api/mobile/agent", tls_paths)
        self.assertIn("/api/mobile/prompt-architect/inject", tls_paths)

    def test_unicode_digit_timestamp_is_refused_not_crashed(self):
        # « ² » passait isdigit() puis int() levait ValueError (erreur 500).
        gw, client = self.make_gateway(tls=False)
        h = self.signed_headers(gw.token, "GET", "/api/mobile/ping")
        for ts in ("²", "¹²³"):
            h2 = dict(h, **{"X-Kaona-Timestamp": ts.encode("latin-1")})
            resp = client.get("/api/mobile/ping", headers=h2)
            self.assertEqual(resp.status_code, 401, resp.text)
            self.assertEqual(resp.json()["reason"], "bad_signature")
            gw._failed_auth_by_ip.clear()

    def test_legacy_app_has_no_page_and_no_enrollment(self):
        _, client = self.make_gateway(tls=False)
        self.assertEqual(client.get("/api/health").status_code, 200)
        self.assertNotIn("hostname", client.get("/api/health").json())
        self.assertEqual(client.get("/mic").status_code, 404)
        self.assertEqual(client.post("/api/mobile/v3/enroll", json={"code": "1"}).json()["reason"], "unsigned")

    def test_signed_ping_then_replay_refused(self):
        gw, client = self.make_gateway(tls=False)
        h = self.signed_headers(gw.token, "GET", "/api/mobile/ping")
        first = client.get("/api/mobile/ping", headers=h)
        self.assertEqual(first.status_code, 200, first.text)
        self.assertTrue(first.json()["ok"])
        # Réponse signée (v1) avec le nonce de la requête.
        self.assertEqual(
            first.headers["x-kaona-response-signature"],
            sign_response(gw.token, h["X-Kaona-Nonce"], 200, first.content),
        )
        again = client.get("/api/mobile/ping", headers=h)
        self.assertEqual(again.status_code, 401)
        self.assertEqual(again.json()["reason"], "replay")

    def test_clock_skew_has_its_own_reason(self):
        gw, client = self.make_gateway(tls=False)
        h = self.signed_headers(gw.token, "GET", "/api/mobile/ping", ts=int(time.time()) - MAX_CLOCK_SKEW_S - 30)
        resp = client.get("/api/mobile/ping", headers=h)
        self.assertEqual(resp.status_code, 401)
        self.assertEqual(resp.json()["reason"], "clock_skew")
        self.assertIn("server_time", resp.json())

    def test_tampered_body_refused(self):
        gw, client = self.make_gateway(tls=False)
        body = json.dumps({"word": "a", "replacement": "b"}).encode()
        h = self.signed_headers(gw.token, "POST", "/api/mobile/dictionary", body)
        resp = client.post("/api/mobile/dictionary", content=body.replace(b'"b"', b'"c"'), headers=h)
        self.assertEqual(resp.status_code, 401)
        self.assertEqual(resp.json()["reason"], "bad_signature")

    def test_wrong_secret_refused(self):
        _, client = self.make_gateway(tls=False)
        h = self.signed_headers("x" * 43, "GET", "/api/mobile/ping")
        self.assertEqual(client.get("/api/mobile/ping", headers=h).json()["reason"], "bad_signature")

    def test_signed_request_reaches_route_with_body(self):
        gw, client = self.make_gateway(tls=False)
        body = json.dumps({"word": "", "replacement": ""}).encode()
        h = self.signed_headers(gw.token, "POST", "/api/mobile/dictionary", body)
        h["Content-Type"] = "application/json"
        resp = client.post("/api/mobile/dictionary", content=body, headers=h)
        # Signature acceptée : c'est la route elle-même qui refuse les champs vides.
        self.assertEqual(resp.status_code, 400, resp.text)

    def test_bad_signatures_are_rate_limited(self):
        _, client = self.make_gateway(tls=False)
        for _ in range(gwmod.MAX_AUTH_FAILURES_PER_MINUTE):
            h = self.signed_headers("x" * 43, "GET", "/api/mobile/ping")
            self.assertEqual(client.get("/api/mobile/ping", headers=h).status_code, 401)
        h = self.signed_headers("x" * 43, "GET", "/api/mobile/ping")
        self.assertEqual(client.get("/api/mobile/ping", headers=h).status_code, 429)

    def test_unsigned_requests_from_old_app_do_not_lock_out_signed_ones(self):
        gw, client = self.make_gateway(tls=False)
        for _ in range(gwmod.MAX_AUTH_FAILURES_PER_MINUTE * 3):
            self.assertEqual(client.get("/api/mobile/ping").status_code, 401)
        h = self.signed_headers(gw.token, "GET", "/api/mobile/ping")
        self.assertEqual(client.get("/api/mobile/ping", headers=h).status_code, 200)

    def test_unsigned_body_is_not_read(self):
        gw, client = self.make_gateway(tls=False)
        resp = client.post("/api/mobile/continuity", content=b"x" * 1024)
        self.assertEqual(resp.json()["reason"], "unsigned")

    def test_secret_sent_in_clear_is_rotated(self):
        gw, client = self.make_gateway(tls=False)
        old = gw.token
        resp = client.get("/api/mobile/ping", headers={"X-Kaona-Mobile-Token": old})
        self.assertEqual(resp.status_code, 401)
        self.assertEqual(resp.json()["reason"], "secret_rotated")
        self.assertNotEqual(gw.token, old)
        self.assertEqual(json.loads(self.pairing.read_text(encoding="utf-8"))["secret"], gw.token)

    def test_legacy_rotation_keeps_v3_devices_and_certificate(self):
        gw, client = self.make_gateway(tls=False)
        tls_client = TestClient(gw._build_gateway_app(tls=True), base_url="https://testserver")
        cred = self.enroll(gw, tls_client)
        fp = gw.fingerprint()
        # Une requête HTTP non authentifiée portant le secret v1 ne révoque que ce secret.
        resp = client.get("/api/mobile/ping", headers={"X-Kaona-Mobile-Token": gw.token})
        self.assertEqual(resp.json()["reason"], "secret_rotated")
        self.assertEqual(gw.fingerprint(), fp)
        h = self.device_headers(cred["device_id"], cred["secret"], "GET", "/api/mobile/ping")
        self.assertEqual(tls_client.get("/api/mobile/ping", headers=h).status_code, 200)

    def test_device_signature_refused_on_legacy_listener(self):
        gw, client = self.make_gateway(tls=False)
        _, tls_client = gw, TestClient(gw._build_gateway_app(tls=True), base_url="https://testserver")
        cred = self.enroll(gw, tls_client)
        h = self.device_headers(cred["device_id"], cred["secret"], "GET", "/api/mobile/ping")
        self.assertEqual(client.get("/api/mobile/ping", headers=h).status_code, 401)


class TestGatewayV3(_GatewayCase):
    """Écoute TLS : inscription par code saisi, secret par appareil, réponses signées."""

    def test_every_mobile_route_requires_a_device_signature(self):
        gw, client = self.make_gateway()
        routes = [r for r in client.app.routes if getattr(r, "path", "").startswith("/api/mobile/")]
        self.assertGreaterEqual(len(routes), 11)
        for r in routes:
            if r.path == gwmod.ENROLL_PATH:
                continue
            for method in r.methods:
                resp = client.request(method, r.path, content=b"{not json")
                self.assertEqual(resp.status_code, 401, f"{method} {r.path}")
                self.assertEqual(resp.json()["reason"], "unsigned")

    def test_v1_signature_is_refused_on_tls_listener(self):
        gw, client = self.make_gateway()
        h = self.signed_headers(gw.token, "GET", "/api/mobile/ping")
        resp = client.get("/api/mobile/ping", headers=h)
        self.assertEqual(resp.status_code, 401)
        self.assertEqual(resp.json()["reason"], "pairing_upgrade_required")

    def test_enroll_then_signed_ping_with_signed_response(self):
        gw, client = self.make_gateway()
        cred = self.enroll(gw, client)
        self.assertRegex(cred["device_id"], r"^[0-9a-f]{32}$")
        self.assertGreaterEqual(len(cred["secret"]), 43)
        self.assertEqual(cred["fingerprint"], gw.fingerprint())
        self.assertEqual(cred["tailscale_hosts"], ["100.101.102.103"])
        h = self.device_headers(cred["device_id"], cred["secret"], "GET", "/api/mobile/ping")
        resp = client.get("/api/mobile/ping", headers=h)
        self.assertEqual(resp.status_code, 200, resp.text)
        self.assertEqual(
            resp.headers["x-kaona-response-signature"],
            sign_response(cred["secret"], h["X-Kaona-Nonce"], 200, resp.content, cred["device_id"]),
        )
        self.assertEqual(int(resp.headers["content-length"]), len(resp.content))
        # Rejeu refusé ; l'appareil est suivi par identifiant, pas par adresse IP.
        self.assertEqual(client.get("/api/mobile/ping", headers=h).json()["reason"], "replay")
        dev = gw.get_pairing_info()["devices"][0]
        self.assertEqual(dev["id"], cred["device_id"])
        self.assertEqual(dev["platform"], "ios")
        self.assertNotIn("secret", dev)
        self.assertEqual(gw.paired_devices, [])

    def test_route_errors_are_signed_too(self):
        gw, client = self.make_gateway()
        cred = self.enroll(gw, client)
        body = json.dumps({"word": "", "replacement": ""}).encode()
        h = self.device_headers(cred["device_id"], cred["secret"], "POST", "/api/mobile/dictionary", body)
        h["Content-Type"] = "application/json"
        resp = client.post("/api/mobile/dictionary", content=body, headers=h)
        self.assertEqual(resp.status_code, 400)
        self.assertEqual(
            resp.headers["x-kaona-response-signature"],
            sign_response(cred["secret"], h["X-Kaona-Nonce"], 400, resp.content, cred["device_id"]),
        )

    def test_secret_of_one_device_does_not_sign_for_another(self):
        gw, client = self.make_gateway()
        a = self.enroll(gw, client, "A")
        b = self.enroll(gw, client, "B")
        h = self.device_headers(a["device_id"], b["secret"], "GET", "/api/mobile/ping")
        self.assertEqual(client.get("/api/mobile/ping", headers=h).json()["reason"], "bad_signature")

    def test_code_is_single_use(self):
        gw, client = self.make_gateway()
        self.assertEqual(gw.get_pairing_info()["enrollment_code"], "")  # pas de code sans demande
        code = gw.get_pairing_info(issue_code=True)["enrollment_code"]
        self.assertRegex(code, r"^\d{8}$")
        self.assertEqual(gw.get_pairing_info(issue_code=True)["enrollment_code"], code)  # pas remplacé
        ok = client.post("/api/mobile/v3/enroll", json={"code": code, "device_name": "A", "platform": "android"})
        self.assertEqual(ok.status_code, 200)
        again = client.post("/api/mobile/v3/enroll", json={"code": code, "device_name": "B", "platform": "android"})
        self.assertEqual(again.status_code, 401)
        # Le code du navigateur reste valable jusqu'à son expiration : le code consommé est faux.
        self.assertEqual(again.json()["reason"], "bad_code")
        # Le rafraîchissement n'en recrée pas ; l'écran rouvert, ou « Nouveau code », si.
        self.assertEqual(gw.get_pairing_info()["enrollment_code"], "")
        self.assertNotIn(gw.get_pairing_info(issue_code=True)["enrollment_code"], ("", code))

    def test_unicode_digits_in_code_count_as_a_failed_attempt(self):
        # Des chiffres arabes-indiens passaient isdigit(), puis compare_digest levait
        # TypeError (chaîne non ASCII) avant que l'essai soit compté.
        gw, client = self.make_gateway()
        code = gw.get_pairing_info(issue_code=True)["enrollment_code"]
        arabic = "".join(chr(0x0660 + int(c)) for c in code)
        resp = client.post("/api/mobile/v3/enroll", json={"code": arabic, "device_name": "A", "platform": "ios"})
        self.assertEqual(resp.status_code, 401, resp.text)
        self.assertEqual(resp.json()["reason"], "bad_code")
        self.assertEqual(gw._enroll_attempts, 1)
        # Le vrai code, en chiffres ASCII avec un espace, reste valable.
        gw._failed_auth_by_ip.clear()
        ok = client.post("/api/mobile/v3/enroll", json={"code": f"{code[:4]} {code[4:]}", "platform": "ios"})
        self.assertEqual(ok.status_code, 200, ok.text)

    def test_expired_code_refused(self):
        gw, client = self.make_gateway()
        code = gw.get_pairing_info(issue_code=True)["enrollment_code"]
        gw._enroll_expires = time.time() - 1
        resp = client.post("/api/mobile/v3/enroll", json={"code": code})
        self.assertEqual(resp.json()["reason"], "code_expired")

    def test_code_burned_after_too_many_attempts(self):
        gw, client = self.make_gateway()
        code = gw.get_pairing_info(issue_code=True)["enrollment_code"]
        wrong = f"{(int(code) + 1) % 10 ** 8:08d}"
        for i in range(gwmod.ENROLL_CODE_MAX_ATTEMPTS):
            gw._failed_auth_by_ip.clear()  # simule des adresses différentes
            self.assertEqual(client.post("/api/mobile/v3/enroll", json={"code": wrong}).json()["reason"], "bad_code")
        gw._failed_auth_by_ip.clear()
        self.assertEqual(client.post("/api/mobile/v3/enroll", json={"code": code}).json()["reason"], "code_expired")
        # Brûlé : le rafraîchissement de l'écran ne recrée pas de code (sinon 10 essais toutes les 20 s).
        self.assertEqual(gw.get_pairing_info()["enrollment_code"], "")
        self.assertRegex(gw.new_enrollment_code()["enrollment_code"], r"^\d{8}$")

    def test_enroll_failures_are_rate_limited_per_ip(self):
        gw, client = self.make_gateway()
        gw.get_pairing_info(issue_code=True)
        for _ in range(gwmod.MAX_AUTH_FAILURES_PER_MINUTE):
            client.post("/api/mobile/v3/enroll", json={"code": "00000000x"})
        self.assertEqual(client.post("/api/mobile/v3/enroll", json={"code": "1"}).status_code, 429)

    def test_enroll_body_is_capped(self):
        gw, client = self.make_gateway()
        resp = client.post("/api/mobile/v3/enroll", content=b"{" + b" " * 5000 + b"}", headers={"Content-Type": "application/json"})
        self.assertEqual(resp.status_code, 413)

    def test_body_limit_checked_before_authentication(self):
        gw, client = self.make_gateway()
        cred = self.enroll(gw, client)
        h = self.device_headers(cred["device_id"], cred["secret"], "POST", "/api/mobile/dictionary", b"x")
        h["Content-Length"] = str(gwmod.MAX_PLAIN_BODY_BYTES + 1)
        resp = client.post("/api/mobile/dictionary", content=b"x" * (gwmod.MAX_PLAIN_BODY_BYTES + 1), headers=h)
        self.assertEqual(resp.status_code, 413)
        # Les routes audio gardent un plafond plus haut.
        self.assertEqual(gwmod._body_limit("/api/mobile/continuity"), gwmod.MAX_SIGNED_BODY_BYTES)

    def test_unknown_and_revoked_devices_refused(self):
        gw, client = self.make_gateway()
        h = self.device_headers("ab" * 16, "s" * 43, "GET", "/api/mobile/ping")
        self.assertEqual(client.get("/api/mobile/ping", headers=h).json()["reason"], "unknown_device")
        cred = self.enroll(gw, client)
        gw.revoke_device(cred["device_id"])
        h = self.device_headers(cred["device_id"], cred["secret"], "GET", "/api/mobile/ping")
        resp = client.get("/api/mobile/ping", headers=h)
        self.assertEqual(resp.status_code, 401)
        self.assertEqual(resp.json()["reason"], "unknown_device")

    def test_reset_revokes_every_device_and_changes_certificate(self):
        gw, client = self.make_gateway()
        cred = self.enroll(gw, client)
        fp = gw.fingerprint()
        info = gw.rotate_token()
        self.assertEqual(info["devices"], [])
        self.assertNotEqual(info["fingerprint"], fp)
        h = self.device_headers(cred["device_id"], cred["secret"], "GET", "/api/mobile/ping")
        self.assertEqual(client.get("/api/mobile/ping", headers=h).json()["reason"], "unknown_device")

    def test_devices_persist_across_restart(self):
        gw, client = self.make_gateway()
        cred = self.enroll(gw, client)
        gw2, client2 = self.make_gateway()
        self.assertEqual(gw2.fingerprint(), gw.fingerprint())
        h = self.device_headers(cred["device_id"], cred["secret"], "GET", "/api/mobile/ping")
        self.assertEqual(client2.get("/api/mobile/ping", headers=h).status_code, 200)

    def test_mic_page_served_without_secret(self):
        gw, client = self.make_gateway()
        page = client.get("/mic")
        self.assertEqual(page.status_code, 200)
        self.assertEqual(page.headers.get("cache-control"), "no-store")
        self.assertNotIn("psk", page.text.replace("kaona_continuity_psk_v2", ""))
        self.assertNotIn(gw.token, page.text)


class _RecordingWS:
    def __init__(self):
        self.messages = []

    def broadcast_threadsafe(self, msg):
        self.messages.append(msg)


class TestDeviceScope(_GatewayCase):
    """Un appareil inscrit par la page /mic n'atteint que /ping et /continuity."""

    def _call(self, client, cred, method, path, body=b""):
        h = self.device_headers(cred["device_id"], cred["secret"], method, path, body)
        h["Content-Type"] = "application/json"
        return client.request(method, path, content=body, headers=h)

    def test_two_distinct_codes_are_issued_together(self):
        gw, _ = self.make_gateway()
        info = gw.get_pairing_info(issue_code=True)
        self.assertRegex(info["enrollment_code"], r"^[0-9]{8}$")
        self.assertRegex(info["browser_enrollment_code"], r"^[0-9]{8}$")
        self.assertNotEqual(info["enrollment_code"], info["browser_enrollment_code"])
        for key in ("continuity_url", "deeplink_uri"):
            self.assertNotIn(info["browser_enrollment_code"], info[key])

    def test_browser_code_restricts_scope_even_if_platform_is_forged(self):
        gw, client = self.make_gateway()
        code = gw.get_pairing_info(issue_code=True)["browser_enrollment_code"]
        resp = client.post("/api/mobile/v3/enroll", json={"code": code, "device_name": "iPhone", "platform": "ios"})
        self.assertEqual(resp.status_code, 200, resp.text)
        cred = resp.json()
        self.assertEqual(cred["scope"], gwmod.SCOPE_CONTINUITY)
        self.assertEqual(self._call(client, cred, "GET", "/api/mobile/ping").status_code, 200)
        # /continuity passe le contrôle de portée (le corps invalide est refusé ensuite, pas en 403).
        self.assertNotEqual(self._call(client, cred, "POST", "/api/mobile/continuity", b"{}").status_code, 403)
        for method, path, body in (
            ("POST", "/api/mobile/agent", b'{"instruction":"lock_pc"}'),
            ("GET", "/api/mobile/agent/logs", b""),
            ("GET", "/api/mobile/prompt-architect/targets", b""),
            ("POST", "/api/mobile/dictionary", b'{"word":"a","replacement":"b"}'),
            ("POST", "/api/mobile/history-sync", b"{}"),
            ("POST", "/api/mobile/transcribe", b"{}"),
        ):
            r = self._call(client, cred, method, path, body)
            self.assertEqual(r.status_code, 403, f"{method} {path}")
            self.assertEqual(r.json()["reason"], "scope_denied")
        # Un refus de portée n'est pas un 401 : l'appareil reste appairé.
        self.assertEqual(self._call(client, cred, "GET", "/api/mobile/ping").status_code, 200)
        dev = gw.get_pairing_info()["devices"][0]
        self.assertEqual(dev["scope"], gwmod.SCOPE_CONTINUITY)

    def test_app_code_gives_full_scope(self):
        gw, client = self.make_gateway()
        cred = self.enroll(gw, client, platform="android")
        self.assertEqual(cred["scope"], gwmod.SCOPE_FULL)
        self.assertEqual(self._call(client, cred, "GET", "/api/mobile/agent/logs").status_code, 200)

    def test_each_code_is_single_use_and_independent(self):
        gw, client = self.make_gateway()
        info = gw.get_pairing_info(issue_code=True)
        web = client.post("/api/mobile/v3/enroll", json={"code": info["browser_enrollment_code"], "platform": "web"})
        self.assertEqual(web.status_code, 200)
        again = client.post("/api/mobile/v3/enroll", json={"code": info["browser_enrollment_code"], "platform": "web"})
        self.assertEqual(again.json()["reason"], "bad_code")
        app = client.post("/api/mobile/v3/enroll", json={"code": info["enrollment_code"], "platform": "ios"})
        self.assertEqual(app.status_code, 200)
        self.assertEqual(app.json()["scope"], gwmod.SCOPE_FULL)

    def test_old_web_records_are_restricted_on_load(self):
        gw, client = self.make_gateway()
        cred = self.enroll(gw, client, platform="web")
        data = json.loads(self.pairing.read_text(encoding="utf-8"))
        for d in data["devices"]:
            d.pop("scope", None)  # inscrit avant le correctif
        data["devices"].append({"id": "cd" * 16, "secret": "s" * 43, "platform": "ios", "name": "iPhone"})
        self.pairing.write_text(json.dumps(data), encoding="utf-8")
        gw2, client2 = self.make_gateway()
        self.assertEqual(gw2._scope_for_device(cred["device_id"]), gwmod.SCOPE_CONTINUITY)
        self.assertEqual(gw2._scope_for_device("cd" * 16), gwmod.SCOPE_FULL)
        self.assertEqual(self._call(client2, cred, "GET", "/api/mobile/agent/logs").json()["reason"], "scope_denied")

    def test_enrollment_is_announced_to_the_desktop(self):
        gw, client = self.make_gateway()
        ws = _RecordingWS()
        gw.coordinator.ws_manager = ws
        code = gw.get_pairing_info(issue_code=True)["browser_enrollment_code"]
        client.post("/api/mobile/v3/enroll", json={"code": code, "device_name": "Navigateur", "platform": "web"})
        msgs = [m for m in ws.messages if m.get("type") == "mobile_device_enrolled"]
        self.assertEqual(len(msgs), 1)
        self.assertEqual(msgs[0]["scope"], gwmod.SCOPE_CONTINUITY)
        self.assertEqual(msgs[0]["name"], "Navigateur")
        self.assertTrue(msgs[0]["ip"])
        self.assertNotIn("secret", msgs[0])


class TestAsciiDigits(unittest.TestCase):
    """^[0-9]{1,12}$ en ASCII strict."""

    def test_parse_ascii_uint(self):
        from engine.shared.ascii_int import ascii_digits, parse_ascii_uint

        self.assertEqual(parse_ascii_uint("0"), 0)
        self.assertEqual(parse_ascii_uint("1700000000"), 1700000000)
        self.assertEqual(parse_ascii_uint("9" * 12), 10 ** 12 - 1)
        for bad in ("", " 1", "1 ", "12\n", "-1", "+1", "1.0", "9" * 13, "²", "١٢", "１２", None, 12):
            self.assertIsNone(parse_ascii_uint(bad), repr(bad))
        self.assertEqual(ascii_digits("12 34-٥²6"), "12346")

    def test_parse_semver_ignores_unicode_digits(self):
        from engine.updater import parse_semver

        self.assertEqual(parse_semver("2.².1"), (2, 0, 1, ""))
        self.assertEqual(parse_semver("v2.6.1-beta"), (2, 6, 1, "beta"))


class TestPairingInfo(_GatewayCase):
    def test_no_secret_in_links_or_qr(self):
        gw, _ = self.make_gateway()
        info = gw.get_pairing_info(issue_code=True)
        dumped = json.dumps(info)
        self.assertNotIn(gw.token, dumped)
        self.assertNotIn("token", info)
        for key in ("continuity_url", "deeplink_uri"):
            self.assertNotIn("psk", info[key])
            self.assertNotIn(info["enrollment_code"], info[key])
        self.assertEqual(info["continuity_url"], "https://192.168.5.10:18768/mic")
        self.assertEqual(
            info["deeplink_uri"],
            f"kaonaspeech://pair?v=3&host=192.168.5.10&port=18768&fp={gw.fingerprint()}&pc=pc",
        )
        self.assertFalse(info["legacy_enabled"])
        self.assertNotIn("legacy_deeplink_uri", info)
        self.assertNotIn("qr_legacy_svg", info)

    def test_legacy_link_only_when_enabled(self):
        gw, _ = self.make_gateway()
        gw.coordinator.db.settings[gwmod.LEGACY_SETTING] = True
        info = gw.get_pairing_info()
        self.assertTrue(info["legacy_enabled"])
        self.assertIn("&psk=", info["legacy_deeplink_uri"])
        self.assertIn("v=2&", info["legacy_deeplink_uri"])
        self.assertIn("port=18766", info["legacy_deeplink_uri"])
        self.assertNotIn("psk", info["deeplink_uri"] + info["continuity_url"])

    def test_v2_file_is_migrated_and_kept(self):
        self.pairing.write_text(json.dumps({"version": 2, "secret": "S" * 43, "paired_devices": [{"ip": "1"}], "listen_ip": "192.168.5.10"}), encoding="utf-8")
        gw, _ = self.make_gateway()
        self.assertEqual(gw.token, "S" * 43)
        self.assertEqual(gw.paired_devices, [{"ip": "1"}])
        data = json.loads(self.pairing.read_text(encoding="utf-8"))
        self.assertEqual(data["version"], 3)
        self.assertEqual(data["devices"], [])

    def test_legacy_token_file_is_replaced(self):
        self.pairing.write_text(json.dumps({"token": "L" * 32, "paired_devices": [{"ip": "1"}]}), encoding="utf-8")
        gw, _ = self.make_gateway()
        self.assertNotEqual(gw.token, "L" * 32)
        self.assertEqual(gw.paired_devices, [])
        data = json.loads(self.pairing.read_text(encoding="utf-8"))
        self.assertEqual(data["version"], 3)
        self.assertNotIn("token", data)

    def test_tampered_device_records_are_dropped(self):
        gw, client = self.make_gateway()
        self.enroll(gw, client)
        data = json.loads(self.pairing.read_text(encoding="utf-8"))
        data["devices"].append({"id": "../../x", "secret": "s"})
        self.pairing.write_text(json.dumps(data), encoding="utf-8")
        gw2, _ = self.make_gateway()
        self.assertEqual(len(gw2.devices), 1)


def _wait_tls(host, port, timeout=8.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with socket.create_connection((host, port), timeout=0.5):
                return True
        except OSError:
            time.sleep(0.05)
    return False


class TestRealListeners(_GatewayCase):
    """Écoute réelle sur la boucle locale (127.0.0.1 admis pour l'essai)."""

    def _free_port(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        return port

    def test_tls_listener_end_to_end_and_no_legacy_by_default(self):
        loopback = gwmod._LISTEN_NETWORKS + (ipaddress.ip_network("127.0.0.0/8"),)
        net = {"hostname": "pc", "preferred_ip": "127.0.0.1", "lan_ips": ["127.0.0.1"], "tailscale_ips": []}
        gw = gwmod.MobilePairingGateway(_Coord())
        gw.port = self._free_port()
        gw.legacy_port = self._free_port()
        gw.listen_ip = "127.0.0.1"
        with mock.patch.object(gwmod, "_LISTEN_NETWORKS", loopback), \
                mock.patch.object(gwmod, "discover_host_network_ips", return_value=net):
            gw._wanted = True
            try:
                gw._apply_listen_addresses()
                self.assertEqual(gw._listening_on, ("127.0.0.1",))
                self.assertEqual([s[0] for s in gw._servers], ["tls"])
                self.assertTrue(_wait_tls("127.0.0.1", gw.port))
                with self.assertRaises(OSError):
                    socket.create_connection(("127.0.0.1", gw.legacy_port), timeout=0.5).close()

                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                ctx.check_hostname = False
                ctx.verify_mode = ssl.CERT_NONE
                code = gw.get_pairing_info(issue_code=True)["enrollment_code"]
                conn = http.client.HTTPSConnection("127.0.0.1", gw.port, context=ctx, timeout=10)
                body = json.dumps({"code": code, "device_name": "Test", "platform": "android"})
                conn.request("POST", "/api/mobile/v3/enroll", body=body, headers={"Content-Type": "application/json"})
                der = conn.sock.getpeercert(binary_form=True)
                self.assertEqual(hashlib.sha256(der).hexdigest(), gw.fingerprint())
                resp = conn.getresponse()
                cred = json.loads(resp.read())
                self.assertEqual(resp.status, 200, cred)
                h = self.device_headers(cred["device_id"], cred["secret"], "GET", "/api/mobile/ping")
                conn.request("GET", "/api/mobile/ping", headers=h)
                resp = conn.getresponse()
                raw = resp.read()
                self.assertEqual(resp.status, 200, raw)
                self.assertEqual(
                    resp.getheader("X-Kaona-Response-Signature"),
                    sign_response(cred["secret"], h["X-Kaona-Nonce"], 200, raw, cred["device_id"]),
                )
                conn.close()
                # Plain HTTP on the TLS port: no answer in clear.
                plain = http.client.HTTPConnection("127.0.0.1", gw.port, timeout=5)
                answered_in_clear = False
                try:
                    plain.request("GET", "/api/health")
                    r = plain.getresponse()
                    answered_in_clear = b"kaona-mobile-gateway" in r.read()
                except (OSError, http.client.HTTPException):
                    pass
                finally:
                    plain.close()
                self.assertFalse(answered_in_clear, "réponse en clair sur le port TLS")

                # Anciens appareils réactivés : l'écoute HTTP s'ajoute.
                gw.coordinator.db.settings[gwmod.LEGACY_SETTING] = True
                gw._apply_listen_addresses()
                self.assertEqual(sorted(s[0] for s in gw._servers), ["legacy", "tls"])
                self.assertTrue(_wait_tls("127.0.0.1", gw.legacy_port))
            finally:
                gw._wanted = False
                gw._apply_listen_addresses()
        self.assertFalse(gw.is_running())


class TestSettingsNeverSynced(unittest.TestCase):
    def test_gateway_switches_are_not_shared_settings(self):
        from engine.sync.kaona_id import SHARED_SETTINGS

        self.assertNotIn("mobile_gateway_enabled", SHARED_SETTINGS)
        self.assertNotIn("mobile_remote_submit_enabled", SHARED_SETTINGS)
        self.assertNotIn(gwmod.LEGACY_SETTING, SHARED_SETTINGS)


if __name__ == "__main__":
    unittest.main()
