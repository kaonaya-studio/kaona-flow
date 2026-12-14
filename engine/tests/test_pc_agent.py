import unittest

from engine.brain.pc_agent import _classify_intent_deterministic, _sanitize_http_url


class _DummyDB:
    def get_settings(self):
        return {}

    def get_api_keys(self):
        return {}

    def list_dictionary(self):
        return []

    def list_snippets(self):
        return []

    def create_note(self, title: str, content: str):
        return {"id": "n1", "title": title, "content": content, "timestamp_ms": 1}


class _DummyLLM:
    def generate_structured_text(self, **kwargs):
        return ("", "", "", 0)


class _DummyCoord:
    db = _DummyDB()
    llm = _DummyLLM()


class TestPcAgent(unittest.TestCase):
    def test_pc_agent_deterministic_chrome_window(self):
        plan = _classify_intent_deterministic("ouvre une fenêtre Google Chrome sur mon PC")
        self.assertIsNotNone(plan)
        self.assertEqual(plan["action"], "open_browser")
        self.assertEqual(plan["browser"], "chrome")
        self.assertIsNone(plan["url"])

    def test_pc_agent_deterministic_known_site(self):
        plan = _classify_intent_deterministic("ouvre YouTube sur Google Chrome")
        self.assertIsNotNone(plan)
        self.assertEqual(plan["action"], "open_browser")
        self.assertEqual(plan["browser"], "chrome")
        self.assertEqual(plan["url"], "https://www.youtube.com")

    def test_pc_agent_blocks_dangerous_url_schemes(self):
        self.assertIsNone(_sanitize_http_url("file:///C:/Windows/System32/cmd.exe"))
        self.assertIsNone(_sanitize_http_url("javascript:alert(1)"))
        self.assertIsNone(_sanitize_http_url("ms-msdt:/id PCWDiagnostic"))
        self.assertEqual(_sanitize_http_url("https://os.lucasmoreau.fr"), "https://os.lucasmoreau.fr")

    def test_pc_agent_rejects_arbitrary_shell_commands(self):
        plan = _classify_intent_deterministic("supprime tous les fichiers du dossier téléchargements avec powershell")
        self.assertIsNone(plan)

    def test_prompt_architect_spoken_target_detection(self):
        from engine.brain.pc_agent import ZeroTrustPcAgent

        class _SettingsDB(_DummyDB):
            def get_settings(self):
                return {"spoken_repo_aliases": {"mon-projet": ["Mon Projet", ""], "bad": "x", 3: ["y"]}}

        class _Coord(_DummyCoord):
            db = _SettingsDB()

        agent = ZeroTrustPcAgent(_Coord())
        spoken = agent.detect_spoken_prompt_target(
            "Dans Claude Code sur Mon Projet, j'aimerais qu'on ajoute un filtre.",
            available_repos=[
                {"name": "mon-projet", "path": r"C:\Users\user\Projects\mon-projet", "is_priority": True},
                {"name": "kaona-flow", "path": r"C:\Users\user\Projects\kaona-flow", "is_priority": True},
            ],
        )
        self.assertEqual(spoken["detected_agent"], "claude_code")
        self.assertEqual(spoken["detected_repo_name"], "mon-projet")
        self.assertEqual(spoken["detected_repo_path"], r"C:\Users\user\Projects\mon-projet")

    def test_prompt_architect_targets_and_fallback_formatting(self):
        from engine.brain.pc_agent import ZeroTrustPcAgent

        agent = ZeroTrustPcAgent(_DummyCoord())
        targets = agent.list_prompt_architect_targets()
        self.assertTrue(targets["ok"])
        self.assertIsInstance(targets["available_repos"], list)

        formatted = agent.format_prompt_architect(
            raw_text="Pour Antigravity sur Kaona Speech, il faut corriger la recherche d'emoji walk et ajouter Google Calendar.",
            style="bug_fix",
            agent="antigravity",
            slash_prefix="/plan",
        )
        self.assertTrue(formatted["ok"])
        self.assertTrue(formatted["structured_prompt"].startswith("/plan"))
        self.assertEqual(formatted["detected_agent"], "antigravity")
        self.assertEqual(formatted["detected_repo_name"], "kaona-flow")


class _SettingsDB(_DummyDB):
    def __init__(self, settings):
        self._settings = settings

    def get_settings(self):
        return dict(self._settings)


class _Coord:
    llm = _DummyLLM()

    def __init__(self, settings):
        self.db = _SettingsDB(settings)


def _target(hwnd, is_terminal=False, agent="antigravity"):
    return {
        "id": f"hwnd_{hwnd}",
        "hwnd": hwnd,
        "agent": agent,
        "agent_label": agent,
        "repo_name": "",
        "repo_path": "",
        "window_title": "t",
        "conversation_hint": "t",
        "is_foreground": False,
        "is_terminal": is_terminal,
    }


class TestPromptArchitectInjectHardening(unittest.TestCase):
    """Rien ici ne doit toucher le bureau réel — tout effet est remplacé par un mock."""

    def _run(self, settings, targets, **kwargs):
        from unittest import mock

        from engine.brain import pc_agent as mod

        agent = mod.ZeroTrustPcAgent(_Coord(settings))
        calls = {"clipboard": [], "paste": [], "enter": 0, "foreground": []}
        fake_user32 = mock.Mock()
        fake_user32.IsWindow.return_value = 1
        fake_user32.GetForegroundWindow.return_value = 0

        def _enter():
            calls["enter"] += 1

        with mock.patch.object(mod, "_is_windows_workstation_locked", return_value=False), \
            mock.patch.object(mod.time, "sleep"), \
            mock.patch.object(mod.sys, "platform", "win32"), \
            mock.patch.object(mod.ctypes, "windll", mock.Mock(user32=fake_user32), create=True), \
            mock.patch.object(mod.subprocess, "Popen") as popen, \
            mock.patch.object(agent, "list_prompt_architect_targets", return_value={"ok": True, "open_targets": targets}), \
            mock.patch.object(agent, "_send_enter_key", side_effect=_enter), \
            mock.patch.object(agent, "_send_ctrl_shortcut"), \
            mock.patch.object(agent, "_record_architect_log"), \
            mock.patch("engine.osbind.set_clipboard_unicode", side_effect=lambda t: calls["clipboard"].append(t) or True), \
            mock.patch("engine.osbind._force_foreground_window", side_effect=lambda h: calls["foreground"].append(h)), \
            mock.patch("engine.osbind.inject_text_at_cursor", side_effect=lambda *a, **k: calls["paste"].append((a, k))):
            res = agent.inject_prompt_architect(**kwargs)
            self.assertFalse(popen.called)
        return res, calls

    def test_unknown_hwnd_never_reaches_the_desktop(self):
        # Aucune fenêtre d'agent ouverte : le hwnd arbitraire n'est ni activé ni collé.
        res, calls = self._run({}, [], prompt_text="calc.exe", target_hwnd=999, auto_submit=True)
        self.assertEqual(res["status"], "clipboard_only")
        self.assertEqual((calls["paste"], calls["enter"], calls["foreground"]), ([], 0, []))

    def test_unknown_hwnd_falls_back_to_listed_window(self):
        res, calls = self._run({}, [_target(4242)], prompt_text="bonjour", target_hwnd=999)
        self.assertEqual(res["hwnd"], 4242)
        self.assertEqual(calls["foreground"], [4242])

    def test_new_claude_session_not_pasted_into_non_terminal_foreground(self):
        from pathlib import Path
        from unittest import mock

        from engine.brain import pc_agent as mod

        agent = mod.ZeroTrustPcAgent(_Coord({}))
        pasted = []
        fake_user32 = mock.Mock()
        fake_user32.GetForegroundWindow.return_value = 777
        with mock.patch.object(mod, "_is_windows_workstation_locked", return_value=False), \
            mock.patch.object(mod.time, "sleep"), \
            mock.patch.object(mod.ctypes, "windll", mock.Mock(user32=fake_user32), create=True), \
            mock.patch.object(mod.subprocess, "Popen"), \
            mock.patch.object(mod, "_resolve_windows_app_binary", return_value=["x.exe"]), \
            mock.patch.object(agent, "_validate_allowed_repo_dir", return_value=Path("C:/Users/user/Projects/demo")), \
            mock.patch.object(agent, "_hwnd_exe_name", return_value="chrome.exe"), \
            mock.patch.object(agent, "_send_enter_key") as enter, \
            mock.patch.object(agent, "_record_architect_log"), \
            mock.patch("engine.osbind.set_clipboard_unicode", return_value=True), \
            mock.patch("engine.osbind._force_foreground_window"), \
            mock.patch("engine.osbind.inject_text_at_cursor", side_effect=lambda *a, **k: pasted.append(a)):
            res = agent.inject_prompt_architect(
                prompt_text="x", agent="claude_code", repo_path="C:/Users/user/Projects/demo",
                delivery_mode="new_conversation", auto_submit=True,
            )
        self.assertEqual(res["status"], "clipboard_only")
        self.assertEqual(pasted, [])
        self.assertFalse(enter.called)

    def test_auto_submit_ignored_by_default(self):
        res, calls = self._run({}, [_target(4242)], prompt_text="bonjour", target_hwnd=4242, auto_submit=True)
        self.assertEqual(res["status"], "injected_staged")
        self.assertEqual(len(calls["paste"]), 1)
        self.assertEqual(calls["enter"], 0)
        self.assertIn("Entrée", res["message"])

    def test_auto_submit_when_allowed_on_pc(self):
        res, calls = self._run(
            {"mobile_remote_submit_enabled": True}, [_target(4242)],
            prompt_text="bonjour", target_hwnd=4242, auto_submit=True,
        )
        self.assertEqual(res["status"], "injected_submitted")
        self.assertEqual(calls["enter"], 1)

    def test_multiline_into_terminal_is_clipboard_only_by_default(self):
        tgt = [_target(4242, is_terminal=True, agent="claude_code")]
        res, calls = self._run({}, tgt, prompt_text="echo a\necho b", target_hwnd=4242, agent="claude_code")
        self.assertEqual(res["status"], "clipboard_only")
        self.assertEqual(calls["paste"], [])
        self.assertEqual(calls["enter"], 0)

    def test_single_line_into_terminal_is_staged(self):
        tgt = [_target(4242, is_terminal=True, agent="claude_code")]
        res, calls = self._run({}, tgt, prompt_text="corrige le test", target_hwnd=4242, agent="claude_code")
        self.assertEqual(res["status"], "injected_staged")
        self.assertEqual(len(calls["paste"]), 1)


class TestMobileGatewayDefaults(unittest.TestCase):
    def test_gateway_and_remote_submit_off_by_default(self):
        from engine.storage.db import DEFAULT_SETTINGS

        self.assertIs(DEFAULT_SETTINGS["mobile_gateway_enabled"], False)
        self.assertIs(DEFAULT_SETTINGS["mobile_remote_submit_enabled"], False)

    def test_main_never_falls_back_to_enabled(self):
        from pathlib import Path

        src = (Path(__file__).resolve().parents[1] / "main.py").read_text(encoding="utf-8")
        self.assertNotIn('"mobile_gateway_enabled", True', src)


if __name__ == "__main__":
    unittest.main()
