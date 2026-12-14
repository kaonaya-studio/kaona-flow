import base64
import re
import threading
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

import httpx

from .prompts import (
    apply_deterministic_rules,
    apply_selection_instruction_fallback,
    build_email_reply_fallback,
    build_email_reply_prompts,
    build_kaona_system_prompt,
    build_quick_rephrase_fallback,
    build_quick_rephrase_prompts,
    build_selection_question_fallback,
    build_selection_question_prompts,
    build_translation_prompts,
    parse_email_metadata,
)
from .lexicon import lexicon_engine
from ..storage.db import DATA_DIR, DEFAULT_OLLAMA_MODEL, OLLAMA_KEEP_ALIVE

OLLAMA_BASE_URL = "http://127.0.0.1:11434"

# Translation that did not happen: the text stays as it was, and this label (translate_text's model) says why.
# No key at all, or a key whose engine did not answer (quota, network). No fallback to another service.
TRANSLATION_UNAVAILABLE = "pas de traduction : ajoute une clé API ou Ollama"
TRANSLATION_FAILED = "pas de traduction : le moteur configuré n'a pas répondu"
TRANSLATION_STRICT_LOCAL = "pas de traduction : mode 100 % Local actif et Ollama n'a pas répondu"
TRANSLATION_OLLAMA_DOWN = "pas de traduction : Ollama n'a pas répondu, lance-le ou ajoute une clé API"
UNTRANSLATED_LABELS = (TRANSLATION_UNAVAILABLE, TRANSLATION_FAILED, TRANSLATION_STRICT_LOCAL, TRANSLATION_OLLAMA_DOWN)


def is_untranslated(model: str) -> bool:
    """True when translate_text gave the text back untranslated (its model label says why)."""
    return model in UNTRANSLATED_LABELS


class TranslationUnavailable(Exception):
    """A translation was asked for and none could be made: the message says why (a 400 from the engine)."""

    def __init__(self, why: str):
        text = str(why or TRANSLATION_UNAVAILABLE)
        super().__init__(text[:1].upper() + text[1:] + ".")

COMPLEX_BACKTRACKING_RE = re.compile(
    r"\b(?:non\s+attends|attends\s+non|enfin\s+non|euh\s+non|en\s+fait\s+non|"
    r"(?:non|pardon|euh\s+non)\s*,?\s*je\s+(?:voulais|veux)\s+(?:plutôt\s+(?!qu(?:e\b|['’])))?dire|"
    r"en\s+fait\s*,?\s*je\s+voulais\s+plutôt\s+(?!qu(?:e\b|['’]))dire|"
    r"non\s+pardon(?:\s+plutôt(?!\s+qu(?:e\b|['’])))?|"
    r"non\s+plutôt(?!\s+qu(?:e\b|['’]))|"
    r"scratch\s+that|forget\s+what\s+i\s+just\s+said|"
    r"(?:oublie|efface|annule)\s+(?:cette\s+(?:dernière\s+)?phrase|la\s+dernière\s+phrase|ce\s+que\s+je\s+viens\s+de\s+dire))\b",
    flags=re.IGNORECASE,
)


def _needs_smart_compaction(raw_text: str, det_text: str, enable_backtracking: bool = True) -> bool:
    """
    Detects whether `det_text` still contains unresolved oral self-corrections
    ('en fait je voulais dire', 'non attends', 'oublie ça') or repeated 4-word clauses
    that require LLM cleanup after deterministic rules have run.
    Never triggers on normal repeated technical terms ('Kaona Player', 'Filmmaker Mode', 'dans les').
    """
    if enable_backtracking and COMPLEX_BACKTRACKING_RE.search(det_text):
        return True
    words = [
        re.sub(r"[^a-zàâäéèêëîïôöùûüç0-9]", "", w.lower())
        for w in det_text.split()
    ]
    words = [w for w in words if len(w) >= 2]
    # Only trigger if an entire 4-word phrase is repeated verbatim nearby (<= 12 words apart, real stutter/restart),
    # NOT when two normal sentences happen to share a 4-word phrase far apart in a long dictation.
    fourgrams: Dict[str, int] = {}
    for i in range(len(words) - 3):
        fg = f"{words[i]} {words[i + 1]} {words[i + 2]} {words[i + 3]}"
        prev_i = fourgrams.get(fg)
        if prev_i is not None and (i - prev_i) <= 12:
            return True
        fourgrams[fg] = i
    return False


class LLMPolishEngine:
    """
    Hybrid Cloud + Local GPU LLM reformulation and multimodal audio+text engine supporting:
      - Google Gemini (`gemini-3.8-flash` / `gemini-flash-latest`, plus native WAV audio multimodal input)
      - Local Ollama GPU (`qwen3.5:9b` via `http://127.0.0.1:11434`)
      - DeepSeek (`deepseek-chat`)
      - Anthropic Claude (`claude-3-5-haiku-latest` / `claude-3-7-sonnet-latest`)
      - OpenAI (`gpt-4o-mini` / `gpt-4o`)
    Automatically uses Instant Turbo Local (`deterministic+lexicon` in < 2 ms) or Local Ollama GPU (`qwen3.5:9b`)
    when no Cloud API key is configured yet.
    """

    GEMINI_FAST_MODELS: Tuple[str, ...] = (
        "gemini-3.5-flash",
        "gemini-3-flash-preview",
        "gemini-3.5-flash-lite",
        "gemini-3.1-flash-lite-preview",
        "gemini-flash-lite-latest",
    )
    GEMINI_LIVE_PREVIEW_MODELS: Tuple[str, ...] = (
        "gemini-3.5-flash-lite",
        "gemini-flash-lite-latest",
        "gemini-3.1-flash-lite-preview",
    )

    def __init__(self) -> None:
        self._client = httpx.Client(
            timeout=2.2,
            transport=httpx.HTTPTransport(local_address="0.0.0.0"),
        )
        self._deep_client = httpx.Client(
            timeout=28.0,
            transport=httpx.HTTPTransport(local_address="0.0.0.0"),
        )
        self._ollama_client = httpx.Client(timeout=15.0, trust_env=False)
        self.ollama_base_url: str = OLLAMA_BASE_URL
        self._ollama_available: Optional[bool] = None
        self._ollama_models: List[str] = []
        self._gemini_depleted_key: Optional[str] = None
        self._gemini_model_cooldown_until: Dict[str, float] = {}
        self._provider_cooldown_until: Dict[str, float] = {}
        self._last_gemini_model_used: str = "gemini-3.5-flash"
        self.last_cloud_warning: Optional[str] = None

    def _is_provider_cooled_down(self, provider: str, api_key: str) -> bool:
        if not api_key:
            return True
        token_id = f"{provider}:{api_key[:12]}"
        return time.monotonic() < self._provider_cooldown_until.get(token_id, 0.0)

    def _mark_provider_cooldown(self, provider: str, api_key: str, seconds: float = 1800.0) -> None:
        if api_key:
            self._provider_cooldown_until[f"{provider}:{api_key[:12]}"] = time.monotonic() + seconds

    def warmup_ollama_async(self, preferred_model: str = DEFAULT_OLLAMA_MODEL, preload_vram: bool = False) -> None:
        """
        Checks local Ollama availability in a background thread.
        Only preloads the model into VRAM when `preload_vram=True` (i.e. when the user explicitly
        selected `llm_provider == "ollama"`), preserving 100% of local GPU VRAM headroom
        for `faster-whisper` (`large-v3-turbo` float16) otherwise.
        """
        def _worker() -> None:
            try:
                resp = self._ollama_client.get(f"{OLLAMA_BASE_URL}/api/tags", timeout=2.0)
                if resp.status_code == 200:
                    models = [m.get("name", "") for m in (resp.json().get("models") or [])]
                    self._ollama_models = [m for m in models if m]
                    self._ollama_available = len(self._ollama_models) > 0
                    if preload_vram and self._ollama_available:
                        target = preferred_model if preferred_model in self._ollama_models else self._ollama_models[0]
                        warmup_client = httpx.Client(timeout=25.0, trust_env=False)
                        warmup_client.post(
                            f"{OLLAMA_BASE_URL}/api/chat",
                            json={
                                "model": target,
                                "messages": [{"role": "user", "content": "OK"}],
                                "stream": False,
                                "think": False,
                                "keep_alive": OLLAMA_KEEP_ALIVE,
                                "options": {"num_predict": 2},
                            },
                        )
            except Exception:
                self._ollama_available = False

        threading.Thread(target=_worker, daemon=True, name="OllamaWarmup").start()

    def get_ollama_status(self) -> Dict[str, Any]:
        try:
            resp = self._ollama_client.get(f"{OLLAMA_BASE_URL}/api/tags", timeout=1.5)
            if resp.status_code == 200:
                models = [m.get("name", "") for m in (resp.json().get("models") or []) if m.get("name")]
                self._ollama_models = models
                self._ollama_available = len(models) > 0
                return {"available": True, "models": models, "url": OLLAMA_BASE_URL}
        except Exception:
            pass
        self._ollama_available = False
        return {"available": False, "models": [], "url": OLLAMA_BASE_URL}

    @staticmethod
    def _is_valid_gemini_key_format(key: str) -> bool:
        k = (key or "").strip()
        return k.startswith(("AIza", "AQ."))

    def get_llm_status(self, settings: Dict[str, Any], api_keys: Dict[str, str]) -> Dict[str, Any]:
        strict_local = bool(settings.get("strict_local_only", False))
        provider = "ollama" if strict_local else settings.get("llm_provider", "gemini")
        gemini_key = (api_keys.get("GEMINI_API_KEY") or "").strip()
        deepseek_key = (api_keys.get("DEEPSEEK_API_KEY") or "").strip()
        anthropic_key = (api_keys.get("ANTHROPIC_API_KEY") or "").strip()
        openai_key = (api_keys.get("OPENAI_API_KEY") or "").strip()

        valid_fmt = self._is_valid_gemini_key_format(gemini_key) if gemini_key else False
        is_aq_token = gemini_key.startswith("AQ.")
        warning = None if strict_local else self.last_cloud_warning
        if not strict_local and provider == "gemini" and gemini_key:
            if not valid_fmt and not warning:
                warning = (
                    "Ta clé Gemini actuelle ne commence pas par 'AIzaSy...' ni 'AQ.'. "
                    "Génère une clé sur https://aistudio.google.com/app/apikey ou active ta clé DeepSeek ('sk-...')."
                )
        return {
            "provider": provider,
            "strict_local_only": strict_local,
            "cloud_warning": warning,
            "gemini_key_valid_format": valid_fmt,
            "gemini_is_aq_prepaid": is_aq_token,
            "deepseek_configured": bool(deepseek_key),
            "anthropic_configured": bool(anthropic_key),
            "openai_configured": bool(openai_key),
        }

    def polish(
        self,
        raw_text: str,
        audio_rel_path: Optional[str],
        dictionary_items: List[Dict[str, Any]],
        snippets: List[Dict[str, Any]],
        style_profile: Dict[str, Any],
        win_info: Dict[str, Any],
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        selected_context: Optional[str] = None,
        is_command_mode: bool = False,
        prosody_intonation: str = "neutral",
        ax_context: Optional[List[str]] = None,
        low_conf_words: Optional[List[str]] = None,
        before_text: Optional[str] = None,
    ) -> Tuple[str, int, str, str, List[str]]:
        """
        Polishes `raw_text` (and optionally `audio_rel_path` in multimodal mode).
        Returns:
          (polished_text, llm_latency_ms, provider_used, model_used, matched_dictionary_words)
        """
        remove_fillers = bool(settings.get("remove_fillers", True))
        natural_self_repair = bool(settings.get("resolve_backtracking", True))
        use_intonation = prosody_intonation if settings.get("detect_intonation", True) else "neutral"
        _, phonetic_hints = lexicon_engine.scan_phonetic_candidates(
            raw_text, low_conf_words=low_conf_words, ax_context=ax_context, win_info=win_info
        )
        voice_cmd_cfg = settings.get("voice_commands_config") if isinstance(settings.get("voice_commands_config"), dict) else None
        det_text, matched_words = apply_deterministic_rules(
            raw_text,
            dictionary_items=dictionary_items,
            snippets=snippets,
            remove_fillers=remove_fillers,
            prosody_intonation=use_intonation,
            win_info=win_info,
            ax_context=ax_context,
            low_conf_words=low_conf_words,
            voice_commands_config=voice_cmd_cfg,
            style_profile=style_profile,
            natural_self_repair=natural_self_repair,
        )

        # If a voice snippet matched 100%, return it immediately with 0 ms LLM latency
        for snip in snippets:
            if snip.get("is_active", 1) and det_text == snip.get("expansion") and raw_text.strip().lower() != det_text.lower():
                return det_text, 0, "snippet", "deterministic", matched_words

        strict_local = bool(settings.get("strict_local_only", False))
        pipeline_mode = settings.get("pipeline_mode", "hybrid_turbo")
        if pipeline_mode == "local_offline" or (strict_local and not is_command_mode and settings.get("llm_provider") != "ollama"):
            return det_text, 0, "local", "deterministic", matched_words

        provider = "ollama" if strict_local else settings.get("llm_provider", "gemini")
        sys_prompt = build_kaona_system_prompt(
            dictionary_items=dictionary_items,
            snippets=snippets,
            style_profile=style_profile,
            win_info=win_info,
            selected_context=selected_context,
            is_command_mode=is_command_mode,
            prosody_intonation=use_intonation,
            ax_context=ax_context,
            phonetic_hints=phonetic_hints,
            before_text=before_text,
        )

        def _post_rule_pass(llm_out: str) -> Tuple[str, List[str]]:
            if is_command_mode and selected_context:
                return (llm_out or "").strip(), []
            return apply_deterministic_rules(
                llm_out,
                dictionary_items=dictionary_items,
                snippets=snippets,
                remove_fillers=remove_fillers,
                prosody_intonation=use_intonation,
                win_info=win_info,
                ax_context=ax_context,
                low_conf_words=low_conf_words,
                voice_commands_config=voice_cmd_cfg,
                style_profile=style_profile,
                natural_self_repair=natural_self_repair,
            )

        has_compaction_triggers = _needs_smart_compaction(raw_text, det_text, enable_backtracking=natural_self_repair)
        # Fast-path (< 2 ms): for standard dictations without oral self-corrections or command mode,
        # deterministic + phonetic lexicon already cleaned fillers, punctuation, and capitalization.
        if (
            not is_command_mode
            and not has_compaction_triggers
            and pipeline_mode != "multimodal_audio"
            and (det_text or "").strip()
        ):
            return det_text, 0, "turbo_local", "deterministic+lexicon", matched_words

        if is_command_mode and selected_context:
            user_prompt = f"CONSIGNE VOCALE DICTÉE :\n{det_text or raw_text}"
        elif det_text or raw_text:
            user_prompt = (
                f"<dictation>\n{det_text or raw_text}\n</dictation>\n"
                "Renvoie le texte contenu dans <dictation> proprement ponctué et légèrement lissé (corrige uniquement la grammaire, les accords, les bégaiements directs et les erreurs phonétiques de transcription, SANS raccourcir la dictée, SANS résumer et SANS supprimer aucune proposition ni idée) :"
            )
        else:
            user_prompt = "Transcris et nettoie directement cet enregistrement vocal en suivant les règles système."

        t0 = time.perf_counter()
        try:
            gemini_key = (api_keys.get("GEMINI_API_KEY") or "").strip()
            if provider == "gemini" and gemini_key and not self._is_valid_gemini_key_format(gemini_key):
                self._gemini_depleted_key = gemini_key
                self.last_cloud_warning = (
                    "La clé Gemini enregistrée ne commence ni par 'AQ.' ni par 'AIzaSy...'. "
                    "Bascule instantanée sur le moteur local."
                )
            if provider == "gemini" and gemini_key and gemini_key != self._gemini_depleted_key:
                try:
                    include_audio = (pipeline_mode == "multimodal_audio") or not (det_text or raw_text).strip()
                    model = settings.get("gemini_model") or "gemini-3.5-flash"
                    out = self._call_gemini(
                        api_key=gemini_key,
                        model=model,
                        system_prompt=sys_prompt,
                        user_prompt=user_prompt,
                        audio_rel_path=audio_rel_path if include_audio else None,
                    )
                    actual_model = self._last_gemini_model_used or model
                    latency_ms = int((time.perf_counter() - t0) * 1000)
                    final_out, extra_matched = _post_rule_pass(out)
                    final_out = self._guard_against_truncation(det_text, final_out, is_command_mode, has_compaction_triggers)
                    return final_out or det_text, latency_ms, "gemini", actual_model, list(set(matched_words + extra_matched))
                except Exception:
                    pass

            if provider == "ollama":
                model = settings.get("ollama_model") or DEFAULT_OLLAMA_MODEL
                out = self._call_ollama(
                    model=model,
                    system_prompt=sys_prompt,
                    user_prompt=user_prompt,
                )
                latency_ms = int((time.perf_counter() - t0) * 1000)
                final_out, extra_matched = _post_rule_pass(out)
                final_out = self._guard_against_truncation(det_text, final_out, is_command_mode, has_compaction_triggers)
                return final_out or det_text, latency_ms, "ollama", model, list(set(matched_words + extra_matched))

            if provider == "deepseek" and api_keys.get("DEEPSEEK_API_KEY") and not self._is_provider_cooled_down("deepseek", api_keys["DEEPSEEK_API_KEY"]):
                model = settings.get("deepseek_model") or "deepseek-chat"
                out = self._call_openai_compatible(
                    url="https://api.deepseek.com/chat/completions",
                    api_key=api_keys["DEEPSEEK_API_KEY"],
                    model=model,
                    system_prompt=sys_prompt,
                    user_prompt=user_prompt,
                    provider_tag="deepseek",
                )
                latency_ms = int((time.perf_counter() - t0) * 1000)
                final_out, extra_matched = _post_rule_pass(out)
                final_out = self._guard_against_truncation(det_text, final_out, is_command_mode, has_compaction_triggers)
                return final_out or det_text, latency_ms, "deepseek", model, list(set(matched_words + extra_matched))

            if provider == "claude" and api_keys.get("ANTHROPIC_API_KEY") and not self._is_provider_cooled_down("claude", api_keys["ANTHROPIC_API_KEY"]):
                model = settings.get("claude_model") or "claude-3-5-haiku-latest"
                out = self._call_claude(
                    api_key=api_keys["ANTHROPIC_API_KEY"],
                    model=model,
                    system_prompt=sys_prompt,
                    user_prompt=user_prompt,
                )
                latency_ms = int((time.perf_counter() - t0) * 1000)
                final_out, extra_matched = _post_rule_pass(out)
                final_out = self._guard_against_truncation(det_text, final_out, is_command_mode, has_compaction_triggers)
                return final_out or det_text, latency_ms, "claude", model, list(set(matched_words + extra_matched))

            if provider == "openai" and api_keys.get("OPENAI_API_KEY") and not self._is_provider_cooled_down("openai", api_keys["OPENAI_API_KEY"]):
                model = settings.get("openai_model") or "gpt-4o-mini"
                out = self._call_openai_compatible(
                    url="https://api.openai.com/v1/chat/completions",
                    api_key=api_keys["OPENAI_API_KEY"],
                    model=model,
                    system_prompt=sys_prompt,
                    user_prompt=user_prompt,
                    provider_tag="openai",
                )
                latency_ms = int((time.perf_counter() - t0) * 1000)
                final_out, extra_matched = _post_rule_pass(out)
                final_out = self._guard_against_truncation(det_text, final_out, is_command_mode, has_compaction_triggers)
                return final_out or det_text, latency_ms, "openai", model, list(set(matched_words + extra_matched))

            # Fallback 1: If primary provider key isn't set or exhausted, check if ANY other cloud provider key is active
            if not strict_local:
                for fallback_prov, key_name in [
                    ("gemini", "GEMINI_API_KEY"),
                    ("deepseek", "DEEPSEEK_API_KEY"),
                    ("claude", "ANTHROPIC_API_KEY"),
                    ("openai", "OPENAI_API_KEY"),
                ]:
                    k_val = (api_keys.get(key_name) or "").strip()
                    if (
                        k_val
                        and fallback_prov != provider
                        and not (fallback_prov == "gemini" and k_val == self._gemini_depleted_key)
                        and not (fallback_prov != "gemini" and self._is_provider_cooled_down(fallback_prov, k_val))
                    ):
                        temp_settings = dict(settings, llm_provider=fallback_prov)
                        return self.polish(
                            raw_text=raw_text,
                            audio_rel_path=audio_rel_path,
                            dictionary_items=dictionary_items,
                            snippets=snippets,
                            style_profile=style_profile,
                            win_info=win_info,
                            settings=temp_settings,
                            api_keys=api_keys,
                            selected_context=selected_context,
                            is_command_mode=is_command_mode,
                            prosody_intonation=use_intonation,
                            ax_context=ax_context,
                            low_conf_words=low_conf_words,
                            before_text=before_text,
                        )

            # Fallback 2: When no Cloud key is configured, use Instant Turbo Local (`deterministic+lexicon` in < 2 ms)
            # for standard dictations (preserving 100% of local GPU VRAM for `faster-whisper`), and only invoke
            # Local Ollama GPU when in Command Mode (`is_command_mode`).
            if self._ollama_available is not False and (det_text or raw_text).strip():
                if not is_command_mode:
                    return det_text, 0, "turbo_local", "deterministic+lexicon", matched_words

                model = settings.get("ollama_model") or DEFAULT_OLLAMA_MODEL
                try:
                    out = self._call_ollama(
                        model=model,
                        system_prompt=sys_prompt,
                        user_prompt=user_prompt,
                    )
                    latency_ms = int((time.perf_counter() - t0) * 1000)
                    final_out, extra_matched = _post_rule_pass(out)
                    final_out = self._guard_against_truncation(det_text, final_out, is_command_mode, has_compaction_triggers)
                    return final_out or det_text, latency_ms, "ollama", model, list(set(matched_words + extra_matched))
                except Exception:
                    if is_command_mode and selected_context:
                        fb_out = apply_selection_instruction_fallback(selected_context, det_text or raw_text, dictionary_items)
                        return fb_out, 0, "turbo_local", "selection_rewrite_fallback", matched_words
                    return det_text, 0, "turbo_local", "deterministic+lexicon", matched_words

        except Exception:
            # Never lose the user's dictation if network or API fails
            pass

        if is_command_mode and selected_context:
            fb_out = apply_selection_instruction_fallback(selected_context, det_text or raw_text, dictionary_items)
            return fb_out, 0, "turbo_local", "selection_rewrite_fallback", matched_words

        return det_text, 0, "turbo_local", "deterministic+lexicon", matched_words

    def _call_ollama(
        self,
        model: str,
        system_prompt: str,
        user_prompt: str,
    ) -> str:
        payload = {
            "model": model,
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
            "stream": False,
            "think": False,
            "keep_alive": OLLAMA_KEEP_ALIVE,
            "options": {
                "temperature": 0.1,
                "num_predict": 512,
            },
        }
        resp = self._ollama_client.post(f"{OLLAMA_BASE_URL}/api/chat", json=payload)
        resp.raise_for_status()
        data = resp.json()
        text_out = (data.get("message") or {}).get("content", "").strip()
        return self._strip_wrapping_quotes(text_out)

    def _call_gemini(
        self,
        api_key: str,
        model: str,
        system_prompt: str,
        user_prompt: str,
        audio_rel_path: Optional[str] = None,
        image_b64: Optional[str] = None,
        use_deep_timeout: bool = False,
        max_output_tokens: int = 2048,
    ) -> str:
        if model in (
            "gemini-2.5-flash",
            "gemini-2.5-flash-lite",
            "gemini-2.5-pro",
            "gemini-3.8-flash",
            "gemini-3.8-flash-lite",
            "gemini-3.7-flash",
            "gemini-3.1-flash-lite",
            "",
        ):
            model = "gemini-3.5-flash"

        parts: List[Dict[str, Any]] = []
        if audio_rel_path:
            audio_file = DATA_DIR / audio_rel_path
            if audio_file.exists():
                b64_audio = base64.b64encode(audio_file.read_bytes()).decode("ascii")
                parts.append(
                    {
                        "inline_data": {
                            "mime_type": "audio/wav",
                            "data": b64_audio,
                        }
                    }
                )

        if image_b64:
            parts.append(
                {
                    "inline_data": {
                        "mime_type": "image/png",
                        "data": image_b64,
                    }
                }
            )

        parts.append({"text": user_prompt})

        now_mono = time.monotonic()
        preferred_first: List[str] = []
        if (
            self._last_gemini_model_used
            and self._last_gemini_model_used in self.GEMINI_FAST_MODELS
            and now_mono >= self._gemini_model_cooldown_until.get(self._last_gemini_model_used, 0.0)
        ):
            preferred_first.append(self._last_gemini_model_used)
        base_ordered: List[str] = []
        for m in preferred_first + [model] + list(self.GEMINI_FAST_MODELS):
            if m and m not in base_ordered:
                base_ordered.append(m)
        active_candidates = [m for m in base_ordered if now_mono >= self._gemini_model_cooldown_until.get(m, 0.0)]
        cooled_candidates = [m for m in base_ordered if m not in active_candidates]
        # Prefer healthy models immediately (0 ms skip on 429/timeout models); keep 1 fallback if all were cooled
        candidates = active_candidates if active_candidates else cooled_candidates[:2]

        http_client = self._deep_client if use_deep_timeout else self._client
        req_timeout = 18.0 if use_deep_timeout else (3.6 if (audio_rel_path or image_b64) else 1.15)

        last_resp: Optional[httpx.Response] = None
        last_exc: Optional[Exception] = None

        for cand_model in candidates:
            gen_cfg: Dict[str, Any] = {
                "temperature": 0.15,
                "maxOutputTokens": max_output_tokens,
            }
            # Minimize thinking overhead on Gemini 3.x Flash models that support MINIMAL thinkingLevel
            if any(tag in cand_model for tag in ("3.5-flash", "3-flash", "3.1-flash")):
                gen_cfg["thinkingConfig"] = {"thinkingLevel": "MINIMAL"}

            payload: Dict[str, Any] = {
                "system_instruction": {"parts": [{"text": system_prompt}]},
                "contents": [{"role": "user", "parts": parts}],
                "generationConfig": gen_cfg,
            }
            url = f"https://generativelanguage.googleapis.com/v1beta/models/{cand_model}:generateContent"
            try:
                # La clé passe en en-tête, jamais dans l'URL (journaux de proxy).
                resp = http_client.post(url, json=payload, timeout=req_timeout, headers={"x-goog-api-key": api_key})
                last_resp = resp
            except httpx.HTTPError as exc:
                # Timeout or transient network failure on this model: cool it down 2 min and immediately try next fast model
                self._gemini_model_cooldown_until[cand_model] = time.monotonic() + 120.0
                last_exc = exc
                continue

            if resp.status_code == 200:
                data = resp.json()
                resp_cands = data.get("candidates") or []
                if resp_cands:
                    content_parts = resp_cands[0].get("content", {}).get("parts") or []
                    text_out = "".join(p.get("text", "") for p in content_parts if not p.get("thought")).strip()
                    if text_out:
                        self._last_gemini_model_used = cand_model
                        self.last_cloud_warning = None
                        return self._strip_wrapping_quotes(text_out)
                continue

            if resp.status_code == 429:
                # Per-model quota / RPM limit reached: cool down this model for 5 min so next dictations skip it in 0 ms
                self._gemini_model_cooldown_until[cand_model] = time.monotonic() + 300.0
                continue

            if resp.status_code == 404:
                self._gemini_model_cooldown_until[cand_model] = time.monotonic() + 86400.0
                continue

            if resp.status_code >= 500:
                self._gemini_model_cooldown_until[cand_model] = time.monotonic() + 120.0
                continue

            if resp.status_code == 400:
                # Model-specific schema rejection (e.g. unsupported generationConfig field): skip this model
                self._gemini_model_cooldown_until[cand_model] = time.monotonic() + 1800.0
                continue

            if resp.status_code in (401, 402, 403):
                self._gemini_depleted_key = api_key
                try:
                    err_msg = (resp.json().get("error") or {}).get("message", "")
                except Exception:
                    err_msg = f"HTTP {resp.status_code}"
                if resp.status_code == 402 or "prepayment credits are depleted" in err_msg.lower():
                    self.last_cloud_warning = (
                        "Ta clé Google AI Studio (format AQ. valide) est bien authentifiée, mais le projet Google Cloud associé "
                        "est en mode prépayé avec 0 crédit restant sur ai.studio/projects (HTTP 402). "
                        "Kaona utilise automatiquement ton moteur local en attendant."
                    )
                else:
                    self.last_cloud_warning = err_msg
                resp.raise_for_status()

        if last_resp is not None:
            last_resp.raise_for_status()
        if last_exc is not None:
            raise last_exc
        return ""

    def _call_openai_compatible(
        self,
        url: str,
        api_key: str,
        model: str,
        system_prompt: str,
        user_prompt: str,
        provider_tag: str = "openai",
    ) -> str:
        headers = {
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        }
        payload = {
            "model": model,
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
            "temperature": 0.15,
            "max_tokens": 2048,
        }
        resp = self._client.post(url, headers=headers, json=payload)
        if resp.status_code in (401, 402, 403):
            self._mark_provider_cooldown(provider_tag, api_key)
        resp.raise_for_status()
        data = resp.json()
        text_out = data["choices"][0]["message"]["content"].strip()
        return self._strip_wrapping_quotes(text_out)

    def _call_claude(
        self,
        api_key: str,
        model: str,
        system_prompt: str,
        user_prompt: str,
    ) -> str:
        headers = {
            "x-api-key": api_key,
            "anthropic-version": "2023-06-01",
            "Content-Type": "application/json",
        }
        payload = {
            "model": model,
            "max_tokens": 2048,
            "temperature": 0.15,
            "system": system_prompt,
            "messages": [{"role": "user", "content": user_prompt}],
        }
        resp = self._client.post("https://api.anthropic.com/v1/messages", headers=headers, json=payload)
        if resp.status_code in (401, 402, 403):
            self._mark_provider_cooldown("claude", api_key)
        resp.raise_for_status()
        data = resp.json()
        blocks = data.get("content") or []
        text_out = "".join(b.get("text", "") for b in blocks if b.get("type") == "text").strip()
        return self._strip_wrapping_quotes(text_out)

    @staticmethod
    def _guard_against_truncation(
        det_text: str,
        llm_text: str,
        is_command_mode: bool,
        has_compaction_triggers: bool = False,
    ) -> str:
        """
        Ensures that in standard dictation mode (not Command Mode), the LLM never accidentally
        summarizes, condenses, or drops clauses from the user's dictation.
        Only allows >16% word reduction when an explicit oral self-cancellation marker
        ('en fait je voulais dire', 'non attends', 'oublie ça', 'scratch that') is present.
        """
        if is_command_mode or not llm_text.strip():
            return llm_text or det_text
        det_words = det_text.split()
        llm_words = llm_text.split()
        has_explicit_backtracking = bool(COMPLEX_BACKTRACKING_RE.search(det_text))
        min_ratio = 0.68 if has_explicit_backtracking else 0.84
        if len(det_words) >= 6 and len(llm_words) < len(det_words) * min_ratio:
            return det_text
        return llm_text

    @staticmethod
    def _strip_wrapping_quotes(text: str) -> str:
        t = text.strip()
        # Strip accidental XML tags if echoed
        for tag in ("dictation", "oral_dictation", "source_text"):
            if t.startswith(f"<{tag}>") and t.endswith(f"</{tag}>"):
                t = t[len(f"<{tag}>") : -len(f"</{tag}>")].strip()
        if len(t) >= 2 and ((t[0] == '"' and t[-1] == '"') or (t[0] == "«" and t[-1] == "»")):
            return t[1:-1].strip()
        return t

    def translate_text(
        self,
        text: str,
        target_lang: str,
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        dictionary_items: Optional[List[Dict[str, Any]]] = None,
    ) -> Tuple[str, str, str, int]:
        """
        Translates `text` into `target_lang` ('en', 'fr', 'es', 'de', 'it', 'pt', 'ja') with the configured
        Cloud/Local LLM (`generate_structured_text`: the user's own key for DeepSeek, Gemini, Claude, OpenAI, or
        Ollama). Nothing else: without a key nor Ollama the text stays as it was, and the model label says why
        (no translation without a key through an undocumented service; offline packs will come later).
        Returns: (translated_text, provider_used, model_used, latency_ms)
        """
        src = (text or "").strip()
        if not src or not target_lang or target_lang == "off":
            return src, "Local", "none", 0

        t0 = time.perf_counter()
        sys_p, usr_p = build_translation_prompts(
            text=src,
            target_lang=target_lang,
            dictionary_items=dictionary_items,
        )
        llm_out, prov, mod, lat_ms = self.generate_structured_text(
            system_prompt=sys_p,
            user_prompt=usr_p,
            settings=settings,
            api_keys=api_keys,
            max_tokens=1536,
        )
        if llm_out and len(llm_out.strip()) >= 2:
            return llm_out.strip(), prov, mod, lat_ms

        if bool(settings.get("strict_local_only", False)):
            return src, "Local Strict", TRANSLATION_STRICT_LOCAL, int((time.perf_counter() - t0) * 1000)

        has_key = any(str(v or "").strip() for v in (api_keys or {}).values())
        if has_key:
            why = TRANSLATION_FAILED
        elif str(settings.get("llm_provider") or "").strip().lower() == "ollama":
            # Ollama chosen but not answering: no "add Ollama" to someone who already has it.
            why = TRANSLATION_OLLAMA_DOWN
        else:
            why = TRANSLATION_UNAVAILABLE
        return src, "Local", why, int((time.perf_counter() - t0) * 1000)

    def rephrase_selection(
        self,
        original_text: str,
        variation_index: int,
        previous_variants: List[str],
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        dictionary_items: Optional[List[Dict[str, Any]]] = None,
        win_info: Optional[Dict[str, Any]] = None,
    ) -> Tuple[str, str, str, str, int]:
        """
        Generates a distinct AI rephrase of `original_text` for `Alt+;` (`shortcut_quick_rephrase`).
        Each successive press increments `variation_index` (1, 2, 3...) and passes `previous_variants`
        so the LLM guarantees a brand-new formulation on every press.
        Returns: (rephrased_text, variation_label, provider_used, model_used, latency_ms)
        """
        t0 = time.perf_counter()
        sys_p, usr_p, var_label = build_quick_rephrase_prompts(
            original_text=original_text,
            variation_index=variation_index,
            previous_variants=previous_variants,
            dictionary_items=dictionary_items,
            win_info=win_info,
        )
        llm_out, prov, mod, lat_ms = self.generate_structured_text(
            system_prompt=sys_p,
            user_prompt=usr_p,
            settings=settings,
            api_keys=api_keys,
            max_tokens=1536,
        )
        if llm_out and len(llm_out.strip()) >= 2:
            return llm_out.strip(), var_label, prov, mod, lat_ms

        fb = build_quick_rephrase_fallback(
            original_text=original_text,
            variation_index=variation_index,
            dictionary_items=dictionary_items,
        )
        return fb, var_label, "Turbo Local", "multi_variant_rephrase", int((time.perf_counter() - t0) * 1000)

    def answer_selection_question(
        self,
        selected_text: str,
        question: str,
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        dictionary_items: Optional[List[Dict[str, Any]]] = None,
        win_info: Optional[Dict[str, Any]] = None,
    ) -> Tuple[str, str, str, int]:
        """
        Answers a spoken question about the currently highlighted text/code/error (`selected_text`)
        without overwriting the selection (Feature #3: Mode Sélection + Question Flash).
        Returns: (answer_text, provider_used, model_used, latency_ms)
        """
        t0 = time.perf_counter()
        sys_p, usr_p = build_selection_question_prompts(
            selected_text=selected_text,
            question=question,
            dictionary_items=dictionary_items,
            win_info=win_info,
        )
        llm_out, prov, mod, lat_ms = self.generate_structured_text(
            system_prompt=sys_p,
            user_prompt=usr_p,
            settings=settings,
            api_keys=api_keys,
            max_tokens=1024,
        )
        if llm_out and len(llm_out.strip()) >= 4:
            return llm_out.strip(), prov, mod, lat_ms

        fb = build_selection_question_fallback(selected_text=selected_text, question=question)
        return fb, "Turbo Local", "selection_qa_fallback", int((time.perf_counter() - t0) * 1000)

    def generate_email_reply(
        self,
        email_text: str,
        user_instructions: str,
        tone: str,
        reply_intent: str,
        sender_name: str,
        subject: str,
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        dictionary_items: Optional[List[Dict[str, Any]]] = None,
        win_info: Optional[Dict[str, Any]] = None,
        preferred_provider: Optional[str] = None,
        preferred_model: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Generates a polished reply for `Alt+M` (`shortcut_email_reply`) or the `Rédiger une réponse` popup.
        Returns a dictionary with `subject`, `sender_name`, `sender_email`, `mail_app`, `detected_lang`,
        `reply_body`, `provider`, `model`, and `latency_ms`.
        """
        t0 = time.perf_counter()
        settings = self.coordinator.db.get_settings() if (self.coordinator and hasattr(self.coordinator, "db")) else {}
        user_name = str(settings.get("user_display_name") or "").strip()
        fb_data = build_email_reply_fallback(
            email_text=email_text,
            user_instructions=user_instructions,
            tone=tone,
            reply_intent=reply_intent,
            sender_name=sender_name,
            subject=subject,
            dictionary_items=dictionary_items,
            win_info=win_info,
            user_display_name=user_name,
        )
        sys_p, usr_p = build_email_reply_prompts(
            email_text=email_text,
            user_instructions=user_instructions,
            tone=tone,
            reply_intent=reply_intent,
            sender_name=fb_data["sender_name"],
            subject=fb_data["subject"],
            dictionary_items=dictionary_items,
            win_info=win_info,
        )
        llm_out, prov, mod, lat_ms = self.generate_structured_text(
            system_prompt=sys_p,
            user_prompt=usr_p,
            settings=settings,
            api_keys=api_keys,
            preferred_provider=preferred_provider,
            preferred_model=preferred_model,
            max_tokens=1536,
        )
        if llm_out and len(llm_out.strip()) >= 8:
            fb_data["reply_body"] = llm_out.strip()
            fb_data["provider"] = prov
            fb_data["model"] = mod
            fb_data["latency_ms"] = lat_ms
            return fb_data

        fb_data["provider"] = "Turbo Local"
        fb_data["model"] = "smart_email_reply"
        fb_data["latency_ms"] = int((time.perf_counter() - t0) * 1000)
        return fb_data

    def generate_structured_text(
        self,
        system_prompt: str,
        user_prompt: str,
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        preferred_provider: Optional[str] = None,
        preferred_model: Optional[str] = None,
        max_tokens: int = 2048,
        image_b64: Optional[str] = None,
    ) -> Tuple[Optional[str], str, str, int]:
        """
        Multi-provider LLM generator for Mode Prompt Architect, Vision-Aware Prompt Architect,
        Rédiger une réponse (Alt+M), Conference Q&A, and Conference Synthesis.
        Tries the user's preferred provider/model first (e.g. Gemini, DeepSeek, Claude, Grok xAI, OpenAI, or Local Ollama),
        and automatically cascades to any other configured provider or local Ollama (`qwen2.5:7b`) on error!
        Returns: (response_text_or_None, provider_used, model_used, latency_ms)
        """
        t0 = time.perf_counter()
        req_prov = (preferred_provider or "").strip().lower()
        req_mod = (preferred_model or "").strip()
        if ":" in req_prov and not req_mod:
            parts = req_prov.split(":", 1)
            req_prov, req_mod = parts[0].strip().lower(), parts[1].strip()
        elif ":" in req_mod and not req_prov:
            parts = req_mod.split(":", 1)
            req_prov, req_mod = parts[0].strip().lower(), parts[1].strip()

        primary = req_prov or (settings.get("llm_provider") or "gemini").lower()
        strict_local = bool(settings.get("strict_local_only", False))

        if strict_local:
            provider_order: List[str] = ["ollama"]
        else:
            provider_order = [primary]
            for p in ("gemini", "deepseek", "claude", "xai", "openai", "ollama"):
                if p not in provider_order:
                    provider_order.append(p)

        for prov in provider_order:
            is_primary_choice = (prov == req_prov and bool(req_mod))
            try:
                if prov == "deepseek":
                    ds_key = (api_keys.get("DEEPSEEK_API_KEY") or "").strip()
                    if not ds_key or self._is_provider_cooled_down("deepseek", ds_key):
                        continue
                    model = req_mod if is_primary_choice else (settings.get("deepseek_model") or "deepseek-chat")
                    headers = {
                        "Authorization": f"Bearer {ds_key}",
                        "Content-Type": "application/json",
                    }
                    payload = {
                        "model": model,
                        "messages": [
                            {"role": "system", "content": system_prompt},
                            {"role": "user", "content": user_prompt},
                        ],
                        "temperature": 0.2,
                        "max_tokens": max_tokens,
                    }
                    resp = self._deep_client.post(
                        "https://api.deepseek.com/chat/completions",
                        headers=headers,
                        json=payload,
                    )
                    if resp.status_code in (401, 402, 403):
                        self._mark_provider_cooldown("deepseek", ds_key)
                    resp.raise_for_status()
                    out = (resp.json()["choices"][0]["message"]["content"] or "").strip()
                    if out:
                        return self._strip_wrapping_quotes(out), "DeepSeek", model, int((time.perf_counter() - t0) * 1000)

                elif prov == "gemini":
                    gem_key = (api_keys.get("GEMINI_API_KEY") or "").strip()
                    if not gem_key or gem_key == self._gemini_depleted_key or not self._is_valid_gemini_key_format(gem_key):
                        continue
                    model = req_mod if is_primary_choice else (settings.get("gemini_model") or "gemini-3.5-flash")
                    out = self._call_gemini(
                        api_key=gem_key,
                        model=model,
                        system_prompt=system_prompt,
                        user_prompt=user_prompt,
                        audio_rel_path=None,
                        image_b64=image_b64,
                        use_deep_timeout=True,
                        max_output_tokens=max_tokens,
                    )
                    if out:
                        actual_mod = self._last_gemini_model_used or model
                        return self._strip_wrapping_quotes(out), "Gemini", actual_mod, int((time.perf_counter() - t0) * 1000)

                elif prov == "claude":
                    cl_key = (api_keys.get("ANTHROPIC_API_KEY") or "").strip()
                    if not cl_key or self._is_provider_cooled_down("claude", cl_key):
                        continue
                    model = req_mod if is_primary_choice else (settings.get("claude_model") or "claude-3-5-haiku-latest")
                    out = self._call_claude(
                        api_key=cl_key,
                        model=model,
                        system_prompt=system_prompt,
                        user_prompt=user_prompt,
                    )
                    if out:
                        return self._strip_wrapping_quotes(out), "Claude", model, int((time.perf_counter() - t0) * 1000)

                elif prov == "xai":
                    xai_key = (api_keys.get("XAI_API_KEY") or "").strip()
                    if not xai_key or self._is_provider_cooled_down("xai", xai_key):
                        continue
                    model = req_mod if is_primary_choice else (settings.get("xai_model") or "grok-3-mini-fast")
                    out = self._call_openai_compatible(
                        url="https://api.x.ai/v1/chat/completions",
                        api_key=xai_key,
                        model=model,
                        system_prompt=system_prompt,
                        user_prompt=user_prompt,
                        provider_tag="xai",
                    )
                    if out:
                        return self._strip_wrapping_quotes(out), "Grok (xAI)", model, int((time.perf_counter() - t0) * 1000)

                elif prov == "openai":
                    oa_key = (api_keys.get("OPENAI_API_KEY") or "").strip()
                    if not oa_key or self._is_provider_cooled_down("openai", oa_key):
                        continue
                    model = req_mod if is_primary_choice else (settings.get("openai_model") or "gpt-4o-mini")
                    out = self._call_openai_compatible(
                        url="https://api.openai.com/v1/chat/completions",
                        api_key=oa_key,
                        model=model,
                        system_prompt=system_prompt,
                        user_prompt=user_prompt,
                        provider_tag="openai",
                    )
                    if out:
                        return self._strip_wrapping_quotes(out), "OpenAI", model, int((time.perf_counter() - t0) * 1000)

                elif prov == "ollama":
                    if not self.get_ollama_status().get("available"):
                        continue
                    ollama_model = req_mod if is_primary_choice else (settings.get("ollama_model") or DEFAULT_OLLAMA_MODEL)
                    trimmed_usr = user_prompt[:9500]
                    with httpx.Client(timeout=45.0, trust_env=False) as client:
                        resp = client.post(
                            f"{OLLAMA_BASE_URL}/api/chat",
                            json={
                                "model": ollama_model,
                                "stream": False,
                                "think": False,
                                "keep_alive": OLLAMA_KEEP_ALIVE,
                                "options": {"temperature": 0.2, "num_predict": min(max_tokens, 1200), "num_ctx": 8192},
                                "messages": [
                                    {"role": "system", "content": system_prompt},
                                    {"role": "user", "content": trimmed_usr},
                                ],
                            },
                        )
                        if resp.status_code == 200:
                            out = ((resp.json().get("message") or {}).get("content") or "").strip()
                            if out:
                                return self._strip_wrapping_quotes(out), "Ollama Local", ollama_model, int((time.perf_counter() - t0) * 1000)
            except Exception:
                continue

        return None, "Local", "deterministic", int((time.perf_counter() - t0) * 1000)

    def polish_live_preview(
        self,
        raw_text: str,
        dictionary_items: List[Dict[str, Any]],
        settings: Dict[str, Any],
        api_keys: Dict[str, str],
        win_info: Optional[Dict[str, Any]] = None,
        ax_context: Optional[List[str]] = None,
    ) -> Tuple[str, bool]:
        """
        Ultra-low-latency live subtitle corrector for the Floating Pill's real-time streaming bubble:
        1. Runs deterministic + phonetic lexicon + spoken self-repair rules in < 1 ms.
        2. Optionally performs a fast (~220 ms, non-blocking, 1.35s max timeout) contextual orthography,
           conjugation, agreement & homophone pass when `live_pill_realtime_correction` is enabled.
        Returns `(corrected_text, ai_applied)`.
        """
        base_raw = (raw_text or "").strip()
        if not base_raw:
            return "", False

        remove_fillers = bool(settings.get("remove_fillers", True))
        natural_self_repair = bool(settings.get("resolve_backtracking", True))
        _, _ = lexicon_engine.scan_phonetic_candidates(
            base_raw, low_conf_words=None, ax_context=ax_context, win_info=win_info or {}
        )
        det_text, _ = apply_deterministic_rules(
            base_raw,
            dictionary_items=dictionary_items,
            snippets=[],
            remove_fillers=remove_fillers,
            prosody_intonation="neutral",
            win_info=win_info or {},
            ax_context=ax_context,
            natural_self_repair=natural_self_repair,
        )
        det_clean = (det_text or base_raw).strip()
        # Instant <0.5ms live French phonetic & oral self-repair cleanups
        det_clean = re.sub(
            r"\b([\wÀ-ÿ'-]+(?:\s+[\wÀ-ÿ'-]+){0,2})\s+(?:non\s+pardon|enfin\s+non|euh\s+non)\s+\1\b",
            r"\1",
            det_clean,
            flags=re.IGNORECASE,
        )
        det_clean = re.sub(r"\bpilul\b", "pilule", det_clean, flags=re.IGNORECASE)
        det_clean = re.sub(r"\ben\s+temps\s+réelle\b", "en temps réel", det_clean, flags=re.IGNORECASE)
        det_clean = re.sub(
            r"\b(ces|les|des|mes|tes|ses|plusieurs|différentes|différents)\s+(bulle|pilule|faute|chose|idée|couleur|fenêtre|touche|option|phrase)\b",
            lambda m: f"{m.group(1)} {m.group(2)}s",
            det_clean,
            flags=re.IGNORECASE,
        )
        det_clean = re.sub(
            r"\b(ces|les|des|mes|tes|ses)\s+([\wÀ-ÿ]+s)\s+(bulle|pilule|faute|chose|idée|couleur|fenêtre|touche|option|phrase)\b",
            lambda m: f"{m.group(1)} {m.group(2)} {m.group(3)}s",
            det_clean,
            flags=re.IGNORECASE,
        )
        words = det_clean.split()
        if (
            bool(settings.get("strict_local_only", False))
            or not bool(settings.get("live_pill_realtime_correction", True))
            or settings.get("pipeline_mode") == "local_offline"
            or len(words) < 3
        ):
            return det_clean, False

        dict_terms = [
            f"{d.get('word')} -> {d.get('replacement')}"
            if d.get("replacement") and d.get("replacement") != d.get("word")
            else str(d.get("word"))
            for d in (dictionary_items or [])[:45]
            if d.get("word")
        ]
        vocab_hint = f"\nVocabulaire personnel prioritaire : {', '.join(dict_terms)}." if dict_terms else ""
        sys_prompt = (
            "Tu es un correcteur orthographique et grammatical temps réel pour sous-titres de dictée vocale. "
            "Corrige UNIQUEMENT les fautes d'orthographe, de conjugaison, d'accords (participe passé/infinitif, pluriels), "
            "d'homophones et les erreurs phonétiques de reconnaissance vocale. "
            "Ne reformule pas le style, ne résume jamais, conserve strictement les tournures comparatives (« plutôt que », « ou plutôt », « au lieu de ») sans jamais inverser le sens, "
            "ne rajoute aucun commentaire ni guillemet, "
            "et conserve les fins de phrases incomplètes telles quelles si l'utilisateur est encore en train de parler."
            + vocab_hint
        )
        usr_prompt = f"<live>{det_clean}</live>\nTexte corrigé uniquement :"

        if not hasattr(self, "_live_http"):
            self._live_http = httpx.Client(
                timeout=1.35,
                transport=httpx.HTTPTransport(local_address="0.0.0.0"),
            )

        def _validate_live_out(candidate: str) -> Optional[str]:
            c = self._strip_wrapping_quotes((candidate or "").strip())
            c = re.sub(r"^<\/?live>\s*|\s*<\/?live>$", "", c, flags=re.IGNORECASE).strip()
            if not c:
                return None
            cw = c.split()
            if len(cw) < max(1, int(len(words) * 0.72)) or len(cw) > len(words) + 6:
                return None
            # Re-apply deterministic dictionary rules so exact user spellings always win
            post_det, _ = apply_deterministic_rules(
                c,
                dictionary_items=dictionary_items,
                snippets=[],
                remove_fillers=False,
                prosody_intonation="neutral",
                win_info=win_info or {},
                ax_context=ax_context,
                natural_self_repair=False,
            )
            return (post_det or c).strip()

        provider = settings.get("llm_provider", "gemini")
        gemini_key = (api_keys.get("GEMINI_API_KEY") or "").strip()
        try:
            if (
                gemini_key
                and self._is_valid_gemini_key_format(gemini_key)
                and gemini_key != self._gemini_depleted_key
                and provider in ("gemini", "ollama")
            ):
                now_mono = time.monotonic()
                live_cands = [
                    m for m in self.GEMINI_LIVE_PREVIEW_MODELS
                    if now_mono >= self._gemini_model_cooldown_until.get(m, 0.0)
                ]
                for live_model in live_cands[:2]:
                    gen_cfg: Dict[str, Any] = {
                        "temperature": 0.05,
                        "maxOutputTokens": 320,
                    }
                    if any(tag in live_model for tag in ("3.5-flash", "3-flash", "3.1-flash")):
                        gen_cfg["thinkingConfig"] = {"thinkingLevel": "MINIMAL"}
                    url = f"https://generativelanguage.googleapis.com/v1beta/models/{live_model}:generateContent"
                    payload = {
                        "system_instruction": {"parts": [{"text": sys_prompt}]},
                        "contents": [{"role": "user", "parts": [{"text": usr_prompt}]}],
                        "generationConfig": gen_cfg,
                    }
                    try:
                        resp = self._live_http.post(url, json=payload, headers={"x-goog-api-key": gemini_key})
                    except httpx.HTTPError:
                        self._gemini_model_cooldown_until[live_model] = time.monotonic() + 120.0
                        continue
                    if resp.status_code in (401, 402, 403):
                        self._gemini_depleted_key = gemini_key
                        break
                    if resp.status_code == 429:
                        self._gemini_model_cooldown_until[live_model] = time.monotonic() + 300.0
                        continue
                    if resp.status_code == 404:
                        self._gemini_model_cooldown_until[live_model] = time.monotonic() + 86400.0
                        continue
                    if resp.status_code == 200:
                        cands = resp.json().get("candidates") or []
                        if cands:
                            parts = cands[0].get("content", {}).get("parts") or []
                            valid = _validate_live_out("".join(p.get("text", "") for p in parts if not p.get("thought")))
                            if valid:
                                return valid, True

            for prov_tag, prov_key, url, mod in (
                ("xai", "XAI_API_KEY", "https://api.x.ai/v1/chat/completions", settings.get("xai_model") or "grok-3-mini-fast"),
                ("deepseek", "DEEPSEEK_API_KEY", "https://api.deepseek.com/chat/completions", settings.get("deepseek_model") or "deepseek-chat"),
                ("openai", "OPENAI_API_KEY", "https://api.openai.com/v1/chat/completions", settings.get("openai_model") or "gpt-4o-mini"),
            ):
                ak = (api_keys.get(prov_key) or "").strip()
                if not ak or self._is_provider_cooled_down(prov_tag, ak):
                    continue
                resp = self._live_http.post(
                    url,
                    headers={"Authorization": f"Bearer {ak}", "Content-Type": "application/json"},
                    json={
                        "model": mod,
                        "messages": [
                            {"role": "system", "content": sys_prompt},
                            {"role": "user", "content": usr_prompt},
                        ],
                        "temperature": 0.05,
                        "max_tokens": 320,
                    },
                )
                if resp.status_code in (401, 402, 403, 429):
                    self._mark_provider_cooldown(prov_tag, ak, seconds=300.0 if resp.status_code == 429 else 1800.0)
                    continue
                if resp.status_code == 200:
                    txt = (((resp.json().get("choices") or [{}])[0].get("message") or {}).get("content") or "")
                    valid = _validate_live_out(txt)
                    if valid:
                        return valid, True
        except Exception:
            pass

        return det_clean, False
