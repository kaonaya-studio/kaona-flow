"""Kaona Clipboard, lot G2: the engine asks kaona-api for the relay's token and gives the desktop app that
token only, never the Kaona ID session. Without network, without this computer's keyring."""

import unittest
from unittest import mock

import httpx
from fastapi import FastAPI
from fastapi.testclient import TestClient

from engine import security
from engine.sync import clipboard_relay, kaona_id
from engine.tests.test_kaona_id_browser_signin import SESSION
from engine.tests.test_kaona_id_session_hygiene import _Base

RELAY_TOKEN = "kcr1.eyJ2IjoxfQ.c2lnbmF0dXJl"  # gitleaks:allow (fake test token: {"v":1} and the word "signature")
ENGINE_TOKEN = "jeton-moteur-" + "y" * 30
SUITE_TOKEN = "jeton-suite-" + "z" * 30
LOCAL = {"base_url": "http://127.0.0.1:18799", "client": ("127.0.0.1", 50000)}


class RelayTokenTests(_Base):
    def _answer(self, status, body):
        self.timeouts = []

        def send(method, path, body_=None, token=None, timeout=20.0):
            self.api.calls.append((method, path, body_, token))
            self.timeouts.append(timeout)
            return status, body
        return mock.patch.object(kaona_id, "_send", send)

    def _client(self, middleware=False):
        app = FastAPI()
        if middleware:
            app.add_middleware(security.EngineAccessMiddleware, token=ENGINE_TOKEN, suite_token=SUITE_TOKEN)
        clipboard_relay.install_clipboard_relay(app, self.sync)
        return TestClient(app, **LOCAL)

    def test_signed_in_the_session_goes_to_kaona_api_and_only_the_relay_token_comes_back(self):
        self.sync._set(token=SESSION)
        answer = {"token": RELAY_TOKEN, "expiresAt": "2026-12-13T10:15:00.000Z", "expiresIn": 900}
        with self._answer(200, answer):
            r = self._client().post(clipboard_relay.ROUTE)
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json(), answer)
        self.assertNotIn(SESSION, r.text)
        self.assertEqual(self.api.calls, [("POST", "/v1/clipboard/token", None, SESSION)])
        # A share waits for this answer: kaona-api gets 8 s, not the 20 s of the other Kaona ID calls.
        self.assertEqual(self.timeouts, [clipboard_relay.RELAY_TOKEN_TIMEOUT_S])
        self.assertLessEqual(clipboard_relay.RELAY_TOKEN_TIMEOUT_S, 8.0)

    def test_signed_out_or_strict_local_asks_nothing(self):
        with self._answer(200, {"token": RELAY_TOKEN}):
            r = self._client().post(clipboard_relay.ROUTE)
            self.assertEqual(r.json(), {"token": None, "reason": "signed_out"})
            self.sync._set(token=SESSION)
            self.db._settings["strict_local_only"] = True
            r = self._client().post(clipboard_relay.ROUTE)
            self.assertEqual(r.json(), {"token": None, "reason": "strict_local"})
        self.assertEqual(self.api.calls, [])

    def test_a_refusal_is_a_503_and_never_closes_the_session(self):
        self.sync._set(token=SESSION)
        for status, body in ((401, {"error": "session expirée"}), (403, {"code": "clipboard_closed"}),
                             (503, {"error": "non configuré"}), (200, {"token": "pas-un-jeton"}),
                             (200, {"token": "kcr1." + "a" * 1100 + ".b"}), (200, None)):
            with self._answer(status, body):
                r = self._client().post(clipboard_relay.ROUTE)
            self.assertEqual(r.status_code, 503, (status, body))
            self.assertNotIn(SESSION, r.text)
        self.assertEqual(self.sync._get("token"), SESSION)
        self.assertNotIn("/v1/auth/logout", [c[1] for c in self.api.calls])

    def test_kaona_api_unreachable_is_a_503(self):
        self.sync._set(token=SESSION)

        def down(*a, **k):
            raise httpx.ConnectError("offline")

        with mock.patch.object(kaona_id, "_send", down):
            r = self._client().post(clipboard_relay.ROUTE)
        self.assertEqual(r.status_code, 503)
        self.assertIn("injoignable", r.json()["detail"])

    def test_the_route_needs_the_engine_token_not_the_suite_token(self):
        self.sync._set(token=SESSION)
        self.assertNotIn(clipboard_relay.ROUTE, security.SUITE_SCOPED_PATHS)
        with self._answer(200, {"token": RELAY_TOKEN}):
            client = self._client(middleware=True)
            self.assertEqual(client.post(clipboard_relay.ROUTE).status_code, 401)
            self.assertEqual(client.post(clipboard_relay.ROUTE, headers={"X-Kaona-Token": SUITE_TOKEN}).status_code, 401)
            self.assertEqual(client.post(clipboard_relay.ROUTE, headers={"Authorization": f"Bearer {SUITE_TOKEN}"}).status_code, 401)
            ok = client.post(clipboard_relay.ROUTE, headers={"X-Kaona-Token": ENGINE_TOKEN})
            self.assertEqual(ok.status_code, 200)
            self.assertEqual(ok.json()["token"], RELAY_TOKEN)
            # Another machine never reaches it, even with the engine token.
            remote = TestClient(client.app, base_url="http://192.0.2.10:18799", client=("192.0.2.1", 50000))
            self.assertEqual(remote.post(clipboard_relay.ROUTE, headers={"X-Kaona-Token": ENGINE_TOKEN}).status_code, 403)

    def test_install_kaona_id_adds_the_route(self):
        coordinator = mock.MagicMock()
        coordinator.db = self.db
        app = FastAPI()
        with mock.patch.object(kaona_id.threading, "Thread"):
            kaona_id.install_kaona_id(app, coordinator)
        self.assertIn(clipboard_relay.ROUTE, [getattr(r, "path", None) for r in app.routes])


if __name__ == "__main__":
    unittest.main()
