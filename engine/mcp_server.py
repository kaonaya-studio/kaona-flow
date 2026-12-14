"""
Kaona Speech — Built-in Local MCP Server (`kaona-speech-mcp`)

Implements Model Context Protocol (JSON-RPC 2.0) over BOTH:
  1. Standard `stdio` (`python -m engine.mcp_server`) for Claude Code, Cursor, Windsurf, and Antigravity
  2. Streamable HTTP (`POST /api/mcp` on `127.0.0.1:18765`)

Exposes the user's live vocal context to coding & productivity agents:
  - `ask_kaona_memory`: Ask a question across all past meetings, dictations (PC + Mobile), and voice notes
  - `search_kaona_memory`: Fast hybrid FTS5 + semantic search across vocal history
  - `get_recent_dictations`: Read recent spoken prompts / dictations (e.g. "what did I just dictate?")
  - `list_conferences` & `get_conference`: Read structured meeting summaries, hybrid notes, and speaker turns
  - `create_voice_note`: Save a structured note into Kaona Speech (synced via Kaona ID)
  - `add_dictionary_word`: Teach Kaona Speech new codebase terms, product names, or phonetic corrections
  - `speak_alert`: Speak a short non-intrusive voice notification aloud when an agent finishes a background job
"""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

import httpx

from .brain.memory_engine import KaonaMemoryEngine
from .security import TOKEN_HEADER, default_token_file
from .storage.db import DatabaseManager

MCP_PROTOCOL_VERSION = "2024-11-05"
SERVER_INFO = {"name": "kaona-speech-mcp", "version": "1.2.0"}

MCP_TOOLS_SCHEMA: List[Dict[str, Any]] = [
    {
        "name": "ask_kaona_memory",
        "description": (
            "Ask a natural-language question across the user's entire Kaona Speech vocal memory "
            "(all past conferences/meetings, PC & mobile dictations, and voice notes). Returns a synthesized answer with cited sources."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "question": {"type": "string", "description": "Natural language question to answer from vocal memory."},
                "kind_filter": {
                    "type": "string",
                    "enum": ["all", "conference", "dictation", "note"],
                    "default": "all",
                },
            },
            "required": ["question"],
        },
    },
    {
        "name": "search_kaona_memory",
        "description": "Fast hybrid FTS5 + semantic search across all dictations, conferences, and voice notes.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Keywords or phrase to search (empty returns latest items)."},
                "kind": {"type": "string", "enum": ["all", "conference", "dictation", "note"], "default": "all"},
                "limit": {"type": "integer", "default": 12},
            },
            "required": ["query"],
        },
    },
    {
        "name": "get_recent_dictations",
        "description": "Retrieve the user's most recent voice dictations (desktop + mobile) with app context and timestamps.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {"type": "integer", "default": 10},
                "app_filter": {"type": "string", "description": "Optional app name substring filter (e.g. 'Discord', 'Cursor')."},
            },
        },
    },
    {
        "name": "list_conferences",
        "description": "List recorded meetings/conferences with title, date, participants, duration, and summary preview.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {"type": "integer", "default": 10},
            },
        },
    },
    {
        "name": "get_conference",
        "description": "Get the full details of a conference: hybrid notes (user notes + AI), summary, action items, and timestamped speaker transcript.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "conference_id": {"type": "string", "description": "ID of the conference (or 'latest' for the most recent meeting)."},
            },
            "required": ["conference_id"],
        },
    },
    {
        "name": "create_voice_note",
        "description": "Create a persistent note inside Kaona Speech Notes (synced across devices via Kaona ID).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string"},
                "content": {"type": "string"},
            },
            "required": ["title", "content"],
        },
    },
    {
        "name": "add_dictionary_word",
        "description": "Register a project symbol, brand name, or spoken->written replacement into Kaona Speech's custom dictionary.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "word": {"type": "string", "description": "Exact term (or spoken misrecognition if replacement is set)."},
                "replacement": {"type": "string", "description": "Optional corrected spelling when `word` is a spoken variant."},
                "category": {"type": "string", "default": "tech"},
            },
            "required": ["word"],
        },
    },
    {
        "name": "speak_alert",
        "description": "Speak a short voice notification aloud via Kaona Speech's neural/cloned TTS engine (e.g. when finishing a long build).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "message": {"type": "string", "description": "Short natural sentence to speak aloud (max 240 chars)."},
            },
            "required": ["message"],
        },
    },
]


def _call_running_engine(method: str, path: str, json_body: Optional[Dict[str, Any]] = None) -> Optional[Dict[str, Any]]:
    """
    Calls the running Kaona Speech engine on 127.0.0.1:18765 using the user's local engine token if active.
    """
    try:
        tok_file = default_token_file()
        token = tok_file.read_text(encoding="ascii").strip() if tok_file.exists() else ""
        headers = {TOKEN_HEADER: token} if token else {}
        with httpx.Client(timeout=15.0) as client:
            resp = client.request(method, f"http://127.0.0.1:18765{path}", json=json_body, headers=headers)
            if resp.status_code == 200:
                return resp.json()
    except Exception:
        pass
    return None


class KaonaMCPDispatcher:
    """
    Executes MCP JSON-RPC 2.0 requests either inside `engine/main.py` directly or standalone via SQLite + local HTTP bridge.
    """

    def __init__(self, db: Optional[DatabaseManager] = None, memory: Optional[KaonaMemoryEngine] = None, llm_engine: Any = None) -> None:
        self.db = db or DatabaseManager()
        self.memory = memory or KaonaMemoryEngine(self.db)
        self.llm_engine = llm_engine

    def execute_tool(self, name: str, args: Dict[str, Any]) -> str:
        if name == "ask_kaona_memory":
            q = str(args.get("question") or "").strip()
            kf = str(args.get("kind_filter") or "all")
            if self.llm_engine is None:
                live = _call_running_engine("POST", "/api/memory/ask", {"question": q, "kind_filter": kf})
                if live and live.get("ok"):
                    return json.dumps(live, ensure_ascii=False, indent=2)
            res = self.memory.ask_memory(
                question=q,
                llm_engine=self.llm_engine,
                settings=self.db.get_settings(),
                api_keys=self.db.get_api_keys(),
                kind_filter=kf,
            )
            return json.dumps(res, ensure_ascii=False, indent=2)

        if name == "search_kaona_memory":
            res = self.memory.search(
                query=str(args.get("query") or ""),
                kind_filter=str(args.get("kind") or "all"),
                limit=int(args.get("limit") or 12),
            )
            return json.dumps(res, ensure_ascii=False, indent=2)

        if name == "get_recent_dictations":
            limit = min(50, max(1, int(args.get("limit") or 10)))
            app_f = str(args.get("app_filter") or "").strip().lower()
            rows = self.db.list_history(limit=limit * 3 if app_f else limit)
            out = []
            for r in rows:
                if app_f and app_f not in (r.get("app_name") or "").lower() and app_f not in (r.get("window_title") or "").lower():
                    continue
                out.append(
                    {
                        "id": r.get("id"),
                        "created_at": r.get("created_at"),
                        "app_name": r.get("app_name"),
                        "window_title": r.get("window_title"),
                        "text": r.get("polished_text") or r.get("raw_text"),
                        "duration_sec": r.get("duration_sec"),
                    }
                )
                if len(out) >= limit:
                    break
            return json.dumps({"count": len(out), "dictations": out}, ensure_ascii=False, indent=2)

        if name == "list_conferences":
            limit = min(30, max(1, int(args.get("limit") or 10)))
            confs = self.db.list_conferences(limit=limit)
            slim = [
                {
                    "id": c.get("id"),
                    "title": c.get("title"),
                    "created_at": c.get("created_at"),
                    "participants": c.get("participants"),
                    "duration_sec": c.get("duration_sec"),
                    "word_count": c.get("word_count"),
                    "human_notes": (c.get("human_notes") or "")[:400],
                    "summary_preview": (c.get("compacted_summary") or "")[:500],
                }
                for c in confs
            ]
            return json.dumps({"count": len(slim), "conferences": slim}, ensure_ascii=False, indent=2)

        if name == "get_conference":
            cid = str(args.get("conference_id") or "latest").strip()
            if cid.lower() == "latest":
                confs = self.db.list_conferences(limit=1)
                conf = confs[0] if confs else None
            else:
                conf = self.db.get_conference(cid)
            if not conf:
                return json.dumps({"error": f"Conference '{cid}' not found."}, ensure_ascii=False)
            return json.dumps(conf, ensure_ascii=False, indent=2)

        if name == "create_voice_note":
            title = str(args.get("title") or "Note Agent MCP").strip()
            content = str(args.get("content") or "").strip()
            note = self.db.create_note(title=title, content=content)
            self.memory.upsert_single_item(
                kind="note",
                source_id=note["id"],
                timestamp_ms=int(note.get("timestamp_ms") or 0),
                title=title,
                body=content,
                device_badge="MCP",
            )
            return json.dumps({"ok": True, "note": note}, ensure_ascii=False, indent=2)

        if name == "add_dictionary_word":
            word = str(args.get("word") or "").strip()
            rep = str(args.get("replacement") or "").strip() or None
            cat = str(args.get("category") or "tech").strip()
            item = self.db.upsert_dictionary_word(word=word, replacement=rep, category=cat, source="mcp")
            return json.dumps({"ok": True, "item": item}, ensure_ascii=False, indent=2)

        if name == "speak_alert":
            msg = str(args.get("message") or "").strip()[:260]
            if not msg:
                return json.dumps({"ok": False, "error": "Empty message"})
            live = _call_running_engine("POST", "/api/suite/tts", {"text": msg, "play_immediately": True})
            if live is not None:
                return json.dumps({"ok": True, "spoken": msg, "engine": live}, ensure_ascii=False)
            return json.dumps({"ok": False, "error": "Kaona Speech desktop engine is not currently running."}, ensure_ascii=False)

        raise ValueError(f"Unknown MCP tool: {name}")

    def handle_rpc(self, req: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        method = req.get("method") or ""
        req_id = req.get("id")

        # Notifications have no `id` and expect no response
        if req_id is None and method.startswith("notifications/"):
            return None

        try:
            if method == "initialize":
                result = {
                    "protocolVersion": MCP_PROTOCOL_VERSION,
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": SERVER_INFO,
                }
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": MCP_TOOLS_SCHEMA}
            elif method == "tools/call":
                params = req.get("params") or {}
                tool_name = str(params.get("name") or "")
                tool_args = params.get("arguments") or {}
                text_out = self.execute_tool(tool_name, tool_args)
                result = {
                    "content": [{"type": "text", "text": text_out}],
                    "isError": False,
                }
            else:
                return {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"Method not found: {method}"},
                }
            return {"jsonrpc": "2.0", "id": req_id, "result": result}
        except Exception as err:
            if method == "tools/call":
                return {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "content": [{"type": "text", "text": f"Error: {err}"}],
                        "isError": True,
                    },
                }
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32000, "message": str(err)},
            }


def build_mcp_client_config_snippet() -> Dict[str, Any]:
    root_dir = Path(__file__).resolve().parent.parent
    if sys.platform == "win32":
        py_bin = root_dir / "engine" / ".venv" / "Scripts" / "python.exe"
    else:
        py_bin = root_dir / "engine" / ".venv" / "bin" / "python"
    return {
        "mcpServers": {
            "kaona-speech": {
                "command": str(py_bin),
                "args": ["-m", "engine.mcp_server"],
                "cwd": str(root_dir),
            }
        }
    }


def main_stdio() -> None:
    dispatcher = KaonaMCPDispatcher()
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(msg, list):
            responses = [r for item in msg if (r := dispatcher.handle_rpc(item)) is not None]
            if responses:
                sys.stdout.write(json.dumps(responses, ensure_ascii=False) + "\n")
                sys.stdout.flush()
        elif isinstance(msg, dict):
            resp = dispatcher.handle_rpc(msg)
            if resp is not None:
                sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
                sys.stdout.flush()


if __name__ == "__main__":
    main_stdio()
