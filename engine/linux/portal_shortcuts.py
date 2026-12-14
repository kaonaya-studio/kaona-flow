"""
Raccourcis globaux sous Wayland par le portail `org.freedesktop.portal.GlobalShortcuts`.

Le bureau (GNOME 48+, KDE Plasma 6) affiche une fenêtre où l'utilisateur accepte ou choisit les
touches ; Kaona ne reçoit ensuite que ses propres raccourcis, sous forme de signaux `Activated`
(appui) et `Deactivated` (relâchement). Aucun accès à /dev/input n'est nécessaire.

Déroulé, sur une seule connexion D-Bus de session :
  1. `org.freedesktop.host.portal.Registry.Register(app_id)` — obligatoire pour une app non
     sandboxée, avant tout autre appel au portail ; `app_id` = nom du fichier .desktop installé.
  2. Lecture de la propriété `version` (le portail existe-t-il ?).
  3. `CreateSession` puis `BindShortcuts`, chacun via un objet Request dont on écoute le signal
     `Response` (abonnement posé AVANT l'appel, chemin prédit à partir du jeton).
  4. Boucle sur `Activated` / `Deactivated`.

Le transport D-Bus (jeepney) est isolé dans `JeepneyTransport` pour que la logique soit testable
avec un faux transport.
"""

from __future__ import annotations

import secrets
import threading
from dataclasses import dataclass
from typing import Any, Callable, Dict, List, Optional, Tuple

from ..shared.ascii_int import parse_ascii_uint

APP_ID = "fr.lucasmoreau.kaonaspeech"
PORTAL_BUS = "org.freedesktop.portal.Desktop"
PORTAL_PATH = "/org/freedesktop/portal/desktop"
IFACE_SHORTCUTS = "org.freedesktop.portal.GlobalShortcuts"
IFACE_REQUEST = "org.freedesktop.portal.Request"
IFACE_REGISTRY = "org.freedesktop.host.portal.Registry"
IFACE_PROPERTIES = "org.freedesktop.DBus.Properties"

# Délai pour la réponse de BindShortcuts : l'utilisateur doit valider une fenêtre du bureau.
BIND_TIMEOUT_S = 300.0
CALL_TIMEOUT_S = 15.0

# Actions exposées au bureau. La liste est fixe : changer un raccourci dans Kaona ne fait que
# changer la touche *suggérée* ; les touches réelles se règlent dans les paramètres du système.
ACTIONS: List[Tuple[str, str, str, str]] = [
    # (identifiant, réglage Kaona, description FR, description EN)
    ("ptt", "shortcut_ptt", "Dicter en maintenant (push-to-talk)", "Hold to dictate (push-to-talk)"),
    ("handsfree", "shortcut_handsfree", "Dictée mains libres (activer / arrêter)", "Hands-free dictation (toggle)"),
    ("command", "shortcut_command", "Mode commande / réécrire la sélection", "Command mode / rewrite selection"),
    ("quick_rephrase", "shortcut_quick_rephrase", "Reformulation rapide", "Quick rephrase"),
    ("quick_rephrase_prev", "shortcut_quick_rephrase_prev", "Reformulation précédente", "Previous rephrase"),
    ("prompt_architect", "shortcut_prompt_architect", "Prompt Architect", "Prompt Architect"),
    ("vision_aware", "shortcut_vision_aware", "Dictée avec contexte visuel", "Vision-aware dictation"),
    ("context_basket", "shortcut_context_basket", "Panier de contexte", "Context basket"),
    ("conference_bookmark", "shortcut_conference_bookmark", "Marque-page de conférence", "Conference bookmark"),
    ("email_reply", "shortcut_email_reply", "Réponse e-mail", "Email reply"),
    ("paste_last", "shortcut_paste_last", "Recoller la dernière dictée", "Paste last dictation"),
    ("dismiss", "shortcut_dismiss", "Annuler la dictée en cours", "Cancel current dictation"),
]
ACTION_IDS = [a[0] for a in ACTIONS]

_MODIFIERS = {
    "ctrl": "CTRL", "control": "CTRL", "leftctrl": "CTRL", "rightctrl": "CTRL", "lctrl": "CTRL", "rctrl": "CTRL",
    "alt": "ALT", "leftalt": "ALT", "lalt": "ALT", "rightalt": "ALT", "ralt": "ALT", "altgr": "ALT",
    "shift": "SHIFT", "leftshift": "SHIFT", "rightshift": "SHIFT", "lshift": "SHIFT", "rshift": "SHIFT",
}
# Le spec Global Shortcuts demande aux applications de ne jamais utiliser la touche Super/Meta.
_SUPER = {"win", "super", "meta", "cmd", "logo", "leftwin", "rightwin", "lwin", "rwin"}
_KEYSYMS = {
    ":": "colon", ";": "semicolon", "!": "exclam", ",": "comma", ".": "period", "/": "slash",
    "?": "question", "-": "minus", "=": "equal", "'": "apostrophe", "`": "grave", "*": "asterisk",
    "escape": "Escape", "esc": "Escape", "space": "space", "enter": "Return", "return": "Return",
    "tab": "Tab", "backspace": "BackSpace", "delete": "Delete", "insert": "Insert", "home": "Home",
    "end": "End", "pageup": "Prior", "pagedown": "Next", "up": "Up", "down": "Down", "left": "Left",
    "right": "Right", "pause": "Pause", "capslock": "Caps_Lock",
}
_MODIFIER_ORDER = ["CTRL", "ALT", "SHIFT"]


def preferred_trigger(spec: str) -> Optional[str]:
    """Convertit un raccourci Kaona (« Alt+Shift+A ») au format du spec XDG (« ALT+SHIFT+a »).

    Renvoie None quand aucune suggestion n'est possible : raccourci fait seulement de modificateurs
    (« RightCtrl », « Ctrl+Shift+Alt »), touche Super, bouton de souris ou touche inconnue.
    L'utilisateur choisit alors la touche dans la fenêtre du bureau.
    """
    if not spec:
        return None
    mods: List[str] = []
    key: Optional[str] = None
    for raw in spec.split("+"):
        part = raw.strip()
        low = part.lower()
        if not part:
            continue
        if low in _SUPER or low.startswith("mouse"):
            return None
        if low in _MODIFIERS:
            m = _MODIFIERS[low]
            if m not in mods:
                mods.append(m)
            continue
        if key is not None:
            return None  # deux touches non modificatrices : pas exprimable
        if low in _KEYSYMS:
            key = _KEYSYMS[low]
        elif len(part) == 1 and part.isalnum():
            key = part.lower()
        elif low.startswith("f") and 1 <= (parse_ascii_uint(low[1:]) or 0) <= 24:
            key = f"F{parse_ascii_uint(low[1:])}"
        else:
            return None
    if key is None:
        return None
    ordered = [m for m in _MODIFIER_ORDER if m in mods]
    return "+".join(ordered + [key])


def build_shortcut_list(settings: Dict[str, Any], french: bool) -> List[Tuple[str, Dict[str, Tuple[str, Any]]]]:
    """Corps D-Bus `a(sa{sv})` de BindShortcuts."""
    out: List[Tuple[str, Dict[str, Tuple[str, Any]]]] = []
    for action_id, setting_key, desc_fr, desc_en in ACTIONS:
        opts: Dict[str, Tuple[str, Any]] = {"description": ("s", desc_fr if french else desc_en)}
        trig = preferred_trigger(str(settings.get(setting_key) or ""))
        if trig:
            opts["preferred_trigger"] = ("s", trig)
        out.append((action_id, opts))
    return out


def request_path(unique_name: str, token: str) -> str:
    sender = unique_name.lstrip(":").replace(".", "_")
    return f"{PORTAL_PATH}/request/{sender}/{token}"


class PortalError(Exception):
    def __init__(self, state: str, detail: str) -> None:
        super().__init__(detail)
        self.state = state
        self.detail = detail


@dataclass
class Signal:
    member: str
    path: str
    body: Tuple[Any, ...]


class JeepneyTransport:
    """Connexion D-Bus de session réelle (jeepney, importé seulement ici)."""

    def __init__(self) -> None:
        from jeepney.io.blocking import open_dbus_connection

        self._conn = open_dbus_connection(bus="SESSION")
        self.unique_name: str = self._conn.unique_name

    def call(self, path: str, bus: str, iface: str, member: str, signature: str, body: tuple) -> tuple:
        from jeepney import DBusAddress, new_method_call
        from jeepney.wrappers import DBusErrorResponse, unwrap_msg

        msg = new_method_call(DBusAddress(path, bus_name=bus, interface=iface), member, signature, body)
        reply = self._conn.send_and_get_reply(msg, timeout=CALL_TIMEOUT_S)
        try:
            return tuple(unwrap_msg(reply))
        except DBusErrorResponse as e:
            raise PortalError("dbus_error", f"{iface}.{member}: {e.name}") from e

    def subscribe(self, path: str, iface: str, member: Optional[str] = None) -> Any:
        from jeepney import MatchRule
        from jeepney.bus_messages import message_bus

        rule = MatchRule(type="signal", path=path, interface=iface, member=member)
        self._conn.send_and_get_reply(message_bus.AddMatch(rule), timeout=CALL_TIMEOUT_S)
        flt = self._conn.filter(rule, bufsize=256)
        queue = flt.__enter__()
        return (flt, queue)

    def unsubscribe(self, handle: Any) -> None:
        try:
            handle[0].__exit__(None, None, None)
        except Exception:
            pass

    def receive(self, handle: Any, timeout: float) -> Optional[Signal]:
        from jeepney import HeaderFields

        try:
            msg = self._conn.recv_until_filtered(handle[1], timeout=timeout)
        except TimeoutError:
            return None
        return Signal(
            member=str(msg.header.fields.get(HeaderFields.member, "")),
            path=str(msg.header.fields.get(HeaderFields.path, "")),
            body=tuple(msg.body),
        )

    def close(self) -> None:
        try:
            self._conn.close()
        except Exception:
            pass


def _variant_value(v: Any) -> Any:
    # jeepney renvoie les variants sous forme (signature, valeur).
    if isinstance(v, tuple) and len(v) == 2 and isinstance(v[0], str):
        return v[1]
    return v


class GlobalShortcutsSession:
    """Une session de raccourcis : enregistrement, liaison, puis écoute des appuis/relâchements."""

    def __init__(self, transport: Any, app_id: str = APP_ID) -> None:
        self.t = transport
        self.app_id = app_id
        self.session_handle: str = ""
        self.version: int = 0

    def _request(self, member: str, signature: str, body_before_options: tuple, options: Dict[str, Tuple[str, Any]], timeout: float) -> Dict[str, Any]:
        token = "kaona_" + secrets.token_hex(8)
        options = dict(options)
        options["handle_token"] = ("s", token)
        expected = request_path(self.t.unique_name, token)
        # Abonnement posé avant l'appel : la réponse peut arriver avant le retour de la méthode.
        handle = self.t.subscribe(expected, IFACE_REQUEST, "Response")
        try:
            returned = self.t.call(PORTAL_PATH, PORTAL_BUS, IFACE_SHORTCUTS, member, signature, body_before_options + (options,))
            req_path = str(returned[0]) if returned else expected
            if req_path != expected:
                # Anciens portails : chemin différent de celui prédit, on suit celui renvoyé.
                self.t.unsubscribe(handle)
                handle = self.t.subscribe(req_path, IFACE_REQUEST, "Response")
            sig = self.t.receive(handle, timeout)
            if sig is None:
                raise PortalError("timeout", f"{member} : pas de réponse du portail")
            code = int(sig.body[0])
            results = {k: _variant_value(v) for k, v in dict(sig.body[1]).items()}
            if code == 1:
                raise PortalError("refused", f"{member} : refusé par l'utilisateur")
            if code != 0:
                raise PortalError("error", f"{member} : échec (code {code})")
            return results
        finally:
            self.t.unsubscribe(handle)

    def register_app(self) -> bool:
        """Associe la connexion à l'identifiant d'application. Doit précéder tout autre appel."""
        try:
            self.t.call(PORTAL_PATH, PORTAL_BUS, IFACE_REGISTRY, "Register", "sa{sv}", (self.app_id, {}))
            return True
        except PortalError:
            # Portail trop ancien (pas de Registry) ou déjà enregistré : on continue.
            return False

    def probe_version(self) -> int:
        try:
            body = self.t.call(PORTAL_PATH, PORTAL_BUS, IFACE_PROPERTIES, "Get", "ss", (IFACE_SHORTCUTS, "version"))
        except PortalError as e:
            raise PortalError("unavailable", "Le bureau ne propose pas le portail GlobalShortcuts") from e
        self.version = int(_variant_value(body[0]) if body else 0)
        return self.version

    def open(self, shortcuts: List[Tuple[str, Dict[str, Tuple[str, Any]]]]) -> List[str]:
        """Enregistre, crée la session et lie les raccourcis. Renvoie les identifiants liés."""
        self.register_app()
        self.probe_version()
        res = self._request(
            "CreateSession", "a{sv}", (),
            {"session_handle_token": ("s", "kaona_" + secrets.token_hex(8))},
            CALL_TIMEOUT_S,
        )
        self.session_handle = str(res.get("session_handle") or "")
        if not self.session_handle:
            raise PortalError("error", "CreateSession : pas de session renvoyée")
        bound = self._request(
            "BindShortcuts", "oa(sa{sv})sa{sv}", (self.session_handle, shortcuts, ""),
            {}, BIND_TIMEOUT_S,
        )
        ids = [str(s[0]) for s in (bound.get("shortcuts") or [])]
        return ids

    def listen(self, on_event: Callable[[str, bool], None], stop: threading.Event, poll_s: float = 0.5) -> None:
        """Transmet (identifiant, appuyé ?) jusqu'à `stop`. Lève une exception si la connexion tombe."""
        handle = self.t.subscribe(PORTAL_PATH, IFACE_SHORTCUTS)
        try:
            while not stop.is_set():
                sig = self.t.receive(handle, poll_s)
                if sig is None:
                    continue
                if sig.member not in ("Activated", "Deactivated"):
                    continue
                if len(sig.body) < 2 or str(sig.body[0]) != self.session_handle:
                    continue
                on_event(str(sig.body[1]), sig.member == "Activated")
        finally:
            self.t.unsubscribe(handle)
