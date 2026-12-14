"""Le jeton publié pour les autres apps Kaona n'ouvre que les routes Suite."""

import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from fastapi import FastAPI
from fastapi.testclient import TestClient

from engine import security
from engine.brain.suite_bridge import KaonaSuiteBridgeManager

TOKEN = "jeton-complet-" + "x" * 30
SUITE = "jeton-suite-" + "y" * 30
LOCAL = {"base_url": "http://127.0.0.1:18799", "client": ("127.0.0.1", 50000)}
REMOTE = {"base_url": "http://192.168.5.10:18799", "client": ("192.168.5.1", 50000)}


def build_app() -> FastAPI:
    app = FastAPI()
    app.add_middleware(security.EngineAccessMiddleware, token=TOKEN, suite_token=SUITE)

    @app.get("/api/suite/status")
    def status():
        return {"ok": True}

    @app.post("/api/suite/transcribe")
    def transcribe():
        return {"text": "ok"}

    @app.post("/api/suite/action")
    def action():
        return {"ok": True}

    @app.get("/api/history")
    def history():
        return []

    @app.get("/api/settings")
    def settings():
        return {}

    return app


class SuiteTokenTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = build_app()

    def client(self, where=LOCAL):
        return TestClient(self.app, **where)

    def test_suite_token_opens_suite_routes_by_either_header(self):
        c = self.client()
        self.assertEqual(c.get("/api/suite/status", headers={"X-Kaona-Token": SUITE}).status_code, 200)
        self.assertEqual(c.post("/api/suite/transcribe", headers={"Authorization": f"Bearer {SUITE}"}).status_code, 200)

    def test_suite_token_refused_everywhere_else(self):
        c = self.client()
        for method, path in (("GET", "/api/history"), ("GET", "/api/settings"), ("POST", "/api/suite/action")):
            for headers in ({"X-Kaona-Token": SUITE}, {"Authorization": f"Bearer {SUITE}"}):
                self.assertEqual(c.request(method, path, headers=headers).status_code, 401, (path, headers))

    def test_full_token_still_works_everywhere(self):
        c = self.client()
        for method, path in (("GET", "/api/history"), ("POST", "/api/suite/action"), ("GET", "/api/suite/status")):
            self.assertEqual(c.request(method, path, headers={"X-Kaona-Token": TOKEN}).status_code, 200, path)

    def test_suite_token_refused_from_the_network(self):
        c = self.client(REMOTE)
        self.assertEqual(c.get("/api/suite/status", headers={"X-Kaona-Token": SUITE}).status_code, 403)

    def test_bearer_with_full_token_is_not_a_shortcut(self):
        # Bearer n'est lu que pour le jeton Suite ; le jeton complet passe par X-Kaona-Token.
        c = self.client()
        self.assertEqual(c.get("/api/history", headers={"Authorization": f"Bearer {TOKEN}"}).status_code, 401)


class ManifestTests(unittest.TestCase):
    def test_manifest_carries_the_scoped_token_and_port(self):
        with tempfile.TemporaryDirectory() as tmp:
            mgr = KaonaSuiteBridgeManager(port=18765)
            mgr.manifest_path = Path(tmp) / "KaonaSuite" / "speech-bridge.json"
            mgr.write_discovery_manifest(SUITE)
            data = json.loads(mgr.manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(data["token"], SUITE)
        self.assertEqual(data["token_scope"], "suite")
        self.assertEqual(data["port"], 18765)
        self.assertNotIn("action", data["endpoints"])
        self.assertNotIn("dictation_control", data["capabilities"])

    def test_engine_publishes_the_suite_token_not_the_engine_token(self):
        src = (Path(__file__).resolve().parents[1] / "main.py").read_text(encoding="utf-8")
        self.assertNotIn("write_discovery_manifest(ENGINE_TOKEN)", src)
        self.assertEqual(src.count("write_discovery_manifest(SUITE_TOKEN)"), 2)
        self.assertIn("suite_token=SUITE_TOKEN", src)


if __name__ == "__main__":
    unittest.main()
