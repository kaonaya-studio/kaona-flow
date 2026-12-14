import React, { useEffect, useState } from "react";
import {
  Ban,
  Briefcase,
  CalendarClock,
  Check,
  CircleHelp,
  Copy,
  Cpu,
  GripHorizontal,
  Handshake,
  Landmark,
  Languages,
  Loader2,
  Mic,
  PenLine,
  RefreshCw,
  Send,
  Sparkles,
  ThumbsUp,
  X,
} from "lucide-react";
import { InlineIcon } from "./InlineIcon";
import { apiFetch, openEngineSocket } from "../api";
import { useI18n } from "../i18n/I18nContext";
import { KaonaSelect } from "./KaonaSelect";

interface ModelOption {
  id: string;
  provider: string;
  model: string;
  label: string;
  key_name?: string;
  configured: boolean;
  is_default?: boolean;
}

const QUICK_INTENTS = [
  { id: "auto", label: "Auto", icon: Sparkles },
  { id: "accept", label: "Accepter" },
  { id: "schedule", label: "Proposer un créneau", icon: CalendarClock },
  { id: "clarify", label: "Demander des précisions", icon: CircleHelp },
  { id: "thank", label: "Remercier", icon: ThumbsUp },
  { id: "decline", label: "Décliner poliment", icon: Ban },
];

const QUICK_TONES = [
  { id: "professional", label: "Professionnel", icon: Briefcase },
  { id: "friendly", label: "Chaleureux", icon: Handshake },
  { id: "concise", label: "Très concis" },
  { id: "formal", label: "Formel", icon: Landmark },
  { id: "english", label: "English", icon: Languages },
];

export const ReplyPopupWindow: React.FC = () => {
  const { t } = useI18n();
  const [sourceText, setSourceText] = useState<string>("");
  const [senderName, setSenderName] = useState<string>("");
  const [subject, setSubject] = useState<string>("");
  const [replyBody, setReplyBody] = useState<string>("");
  const [customInstructions, setCustomInstructions] = useState<string>("");
  const [tone, setTone] = useState<string>("professional");
  const [replyIntent, setReplyIntent] = useState<string>("auto");
  const [models, setModels] = useState<ModelOption[]>([]);
  const [selectedModelId, setSelectedModelId] = useState<string>("");
  const [providerUsed, setProviderUsed] = useState<string>("");
  const [modelUsed, setModelUsed] = useState<string>("");
  const [latencyMs, setLatencyMs] = useState<number>(0);
  const [loading, setLoading] = useState<boolean>(false);
  const [copied, setCopied] = useState<boolean>(false);
  const [pasted, setPasted] = useState<boolean>(false);
  const [showSource, setShowSource] = useState<boolean>(false);

  const applyReplyResult = (res: any) => {
    if (!res) return;
    if (typeof res.reply_body === "string") setReplyBody(res.reply_body);
    else if (typeof res.reply_text === "string") setReplyBody(res.reply_text);
    if (typeof res.user_instructions === "string") setCustomInstructions(res.user_instructions);
    else if (typeof res.reply_instructions === "string") setCustomInstructions(res.reply_instructions);
    if (typeof res.email_text === "string" && res.email_text.trim()) {
      setSourceText(res.email_text);
    }
    if (typeof res.sender_name === "string") setSenderName(res.sender_name);
    if (typeof res.suggested_subject === "string" && res.suggested_subject) setSubject(res.suggested_subject);
    else if (typeof res.subject === "string") setSubject(res.subject);
    if (typeof res.tone === "string") setTone(res.tone);
    if (typeof res.reply_intent === "string") setReplyIntent(res.reply_intent);
    else if (typeof res.quick_intent === "string") setReplyIntent(res.quick_intent);
    if (typeof res.provider === "string") setProviderUsed(res.provider);
    if (typeof res.model === "string") setModelUsed(res.model);
    if (typeof res.latency_ms === "number") setLatencyMs(res.latency_ms);
    if (Array.isArray(res.available_models) && res.available_models.length > 0) {
      setModels(res.available_models);
      setSelectedModelId((prev) => {
        if (prev) return prev;
        const firstCfg =
          res.available_models.find((m: ModelOption) => m.configured && m.is_default) ||
          res.available_models.find((m: ModelOption) => m.configured) ||
          res.available_models[0];
        return firstCfg ? firstCfg.id : "";
      });
    }
  };

  useEffect(() => {
    // Load available models based on API keys in Settings and latest state
    apiFetch<any>("/api/email-reply/state")
      .then((st) => {
        if (Array.isArray(st?.available_models)) {
          setModels(st.available_models);
          const firstCfg =
            st.available_models.find((m: ModelOption) => m.configured && m.is_default) ||
            st.available_models.find((m: ModelOption) => m.configured) ||
            st.available_models[0];
          if (firstCfg) setSelectedModelId(firstCfg.id);
        }
        if (Array.isArray(st?.history) && st.history[0]) {
          applyReplyResult(st.history[0]);
        } else if (st?.captured_email?.email_text) {
          setSourceText(st.captured_email.email_text);
          setSenderName(st.captured_email.sender_name || "");
          setSubject(st.captured_email.subject || "");
        }
      })
      .catch(() => {});

    const offInit = (window.kaonaElectron as any)?.onReplyPopupData?.((data: any) => {
      if (data) {
        applyReplyResult(data);
      }
    });

    let ws: WebSocket | null = null;
    let reconnectTimer: number | null = null;
    const connect = () => {
      ws = openEngineSocket();
      ws.onmessage = (ev) => {
        try {
          const msg = JSON.parse(ev.data);
          if (msg.type === "email_reply_generated" && msg.result) {
            setLoading(false);
            applyReplyResult(msg.result);
          } else if ((msg.type === "email_reply_captured" || msg.type === "email_captured") && msg.captured) {
            if (msg.captured.email_text) setSourceText(msg.captured.email_text);
            if (msg.captured.sender_name) setSenderName(msg.captured.sender_name);
            if (msg.captured.subject) setSubject(msg.captured.subject);
          } else if (msg.type === "reload_window") {
            window.location.reload();
          }
        } catch {}
      };
      ws.onclose = () => {
        reconnectTimer = window.setTimeout(connect, 1500);
      };
    };
    connect();

    return () => {
      if (typeof offInit === "function") offInit();
      if (reconnectTimer) window.clearTimeout(reconnectTimer);
      if (ws) ws.close();
    };
  }, []);

  const triggerGenerate = async (opts?: {
    nextTone?: string;
    nextIntent?: string;
    nextModelId?: string;
  }) => {
    const useTone = opts?.nextTone ?? tone;
    const useIntent = opts?.nextIntent ?? replyIntent;
    const useModelId = opts?.nextModelId ?? selectedModelId;

    if (opts?.nextTone) setTone(opts.nextTone);
    if (opts?.nextIntent) setReplyIntent(opts.nextIntent);
    if (opts?.nextModelId !== undefined) setSelectedModelId(opts.nextModelId);

    let prefProvider: string | undefined = undefined;
    let prefModel: string | undefined = undefined;
    if (useModelId && useModelId.includes(":")) {
      const idx = useModelId.indexOf(":");
      prefProvider = useModelId.slice(0, idx);
      prefModel = useModelId.slice(idx + 1);
    }

    setLoading(true);
    try {
      const res = await apiFetch<any>("/api/email-reply/generate", {
        method: "POST",
        body: JSON.stringify({
          email_text: sourceText,
          user_instructions: customInstructions,
          tone: useTone,
          reply_intent: useIntent,
          sender_name: senderName,
          subject,
          auto_paste: false,
          preferred_provider: prefProvider,
          preferred_model: prefModel,
        }),
      });
      applyReplyResult(res);
    } catch {
    } finally {
      setLoading(false);
    }
  };

  const handleCopyOnly = async () => {
    if (!replyBody.trim()) return;
    try {
      await navigator.clipboard.writeText(replyBody);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1800);
    } catch {}
  };

  const handleCopyAndPaste = async () => {
    if (!replyBody.trim()) return;
    try {
      await navigator.clipboard.writeText(replyBody);
    } catch {}
    setPasted(true);
    try {
      await apiFetch("/api/email-reply/paste", {
        method: "POST",
        body: JSON.stringify({ reply_text: replyBody }),
      });
    } catch {}
    window.setTimeout(() => {
      setPasted(false);
      (window.kaonaElectron as any)?.closeReplyWindow?.();
    }, 450);
  };

  const configuredCount = models.filter((m) => m.configured).length;

  return (
    <div className="w-screen h-screen bg-[#0e1017] text-[#f5f6fa] flex flex-col border border-[#c4a8ff]/35 rounded-2xl overflow-hidden shadow-2xl select-none">
      {/* Draggable Native Window Header (NO fullscreen overlay, NO blurred backdrop) */}
      <div
        style={{ WebkitAppRegion: "drag" } as React.CSSProperties}
        className="h-11 px-3.5 bg-[#131620] border-b border-white/10 flex items-center justify-between gap-2 shrink-0 cursor-grab active:cursor-grabbing"
      >
        <div className="flex items-center gap-2 min-w-0">
          <span className="w-7 h-7 rounded-lg bg-[#c4a8ff]/18 border border-[#c4a8ff]/40 flex items-center justify-center text-[#c4a8ff] shrink-0">
            <PenLine className="w-3.5 h-3.5" />
          </span>
          <div className="min-w-0">
            <div className="text-xs font-bold text-white flex items-center gap-1.5 truncate">
              <span>{t("reply.windowTitle")}</span>
            </div>
          </div>
        </div>

        <div
          style={{ WebkitAppRegion: "no-drag" } as React.CSSProperties}
          className="flex items-center gap-1.5 shrink-0"
        >
          {/* Model Selector based on API keys configured in Settings */}
          <div className="flex items-center gap-1 bg-[#181c28] border border-[#c4a8ff]/35 rounded-lg px-2 py-1">
            <Cpu className="w-3 h-3 text-[#c4a8ff] shrink-0" />
            <KaonaSelect
              value={selectedModelId}
              onChange={(e) => {
                const nextId = e.target.value;
                setSelectedModelId(nextId);
                triggerGenerate({ nextModelId: nextId });
              }}
              title="Choisir le modèle IA suivant les clés API renseignées dans les paramètres"
              className="bg-transparent text-[11px] font-semibold text-[#f5f6fa] outline-none cursor-pointer max-w-[205px] truncate"
            >
              {models.map((m) => (
                <option
                  key={m.id}
                  value={m.id}
                  disabled={!m.configured}
                  className="bg-[#131620] text-[#f5f6fa]"
                >
                  {m.configured ? m.label : `${m.label} (Clé non configurée)`}
                </option>
              ))}
            </KaonaSelect>
          </div>

          <button
            type="button"
            onClick={() => (window.kaonaElectron as any)?.closeReplyWindow?.()}
            className="w-7 h-7 rounded-lg bg-white/8 hover:bg-rose-500/25 hover:text-rose-200 flex items-center justify-center text-[#9ba1b3] cursor-pointer transition-colors"
            title="Fermer (Échap)"
          >
            <X className="w-4 h-4" />
          </button>
        </div>
      </div>

      {/* Main Content Body */}
      <div className="flex-1 overflow-y-auto p-3.5 flex flex-col gap-2.5">
        {/* Source Email / Message Collapsible Bar */}
        <div className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-xl bg-white/[0.03] border border-white/10 text-[11px]">
          <div className="flex items-center gap-2 min-w-0 truncate">
            <span className="text-[#9ba1b3] shrink-0">Contexte :</span>
            <span className="text-[#e2e5ef] font-medium truncate">
              {senderName ? `De ${senderName} — ` : ""}
              {sourceText
                ? sourceText.replace(/\s+/g, " ").slice(0, 75) + (sourceText.length > 75 ? "…" : "")
                : "(Aucun texte capturé — collez ou dictez ci-dessous)"}
            </span>
          </div>
          <button
            type="button"
            onClick={() => setShowSource((v) => !v)}
            className="text-[10.5px] text-[#c4a8ff] hover:underline shrink-0 cursor-pointer"
          >
            {showSource ? "Masquer source" : "Modifier source"}
          </button>
        </div>

        {showSource && (
          <textarea
            value={sourceText}
            onChange={(e) => setSourceText(e.target.value)}
            rows={3}
            placeholder="Collez ici le message ou l'e-mail auquel vous souhaitez répondre…"
            className="w-full rounded-xl bg-black/45 border border-white/15 px-3 py-2 text-xs text-[#e2e5ef] outline-none focus:border-[#c4a8ff] resize-y select-text"
          />
        )}

        {/* Quick Intentions Row (1-Click) */}
        <div className="flex flex-col gap-1">
          <div className="text-[10px] font-semibold uppercase tracking-wider text-[#9ba1b3]">
            Intention rapide (1 clic)
          </div>
          <div className="flex items-center gap-1.5 flex-wrap">
            {QUICK_INTENTS.map((item) => {
              const active = replyIntent === item.id;
              return (
                <button
                  key={item.id}
                  type="button"
                  disabled={loading}
                  onClick={() => triggerGenerate({ nextIntent: item.id })}
                  className={`px-2.5 py-1 rounded-lg text-[11px] font-semibold cursor-pointer transition-all ${
                    active
                      ? "bg-[#c4a8ff] text-[#0e1017] shadow-sm"
                      : "bg-white/6 hover:bg-white/12 text-[#d0d5e6] border border-white/10"
                  }`}
                >
                  {item.icon && <InlineIcon icon={item.icon} size={12} />}
                  {item.label}
                </button>
              );
            })}
          </div>
        </div>

        {/* Tone Row (1-Click) */}
        <div className="flex flex-col gap-1">
          <div className="text-[10px] font-semibold uppercase tracking-wider text-[#9ba1b3]">
            Ton de la réponse (1 clic)
          </div>
          <div className="flex items-center gap-1.5 flex-wrap">
            {QUICK_TONES.map((t) => {
              const active = tone === t.id;
              return (
                <button
                  key={t.id}
                  type="button"
                  disabled={loading}
                  onClick={() => triggerGenerate({ nextTone: t.id })}
                  className={`px-2.5 py-1 rounded-lg text-[11px] font-semibold cursor-pointer transition-all ${
                    active
                      ? "bg-[#8fd3ff] text-[#0e1017] shadow-sm"
                      : "bg-white/6 hover:bg-white/12 text-[#d0d5e6] border border-white/10"
                  }`}
                >
                  {t.icon && <InlineIcon icon={t.icon} size={12} />}
                  {t.label}
                </button>
              );
            })}
          </div>
        </div>

        {/* Custom Instruction / Voice Input Bar */}
        <div className="flex items-center gap-1.5">
          <input
            type="text"
            value={customInstructions}
            onChange={(e) => setCustomInstructions(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter") triggerGenerate();
            }}
            placeholder="Consigne optionnelle (ex: dis-lui que je suis dispo jeudi à 14h, tutoie-le…)"
            className="flex-1 px-3 py-1.5 rounded-xl bg-black/45 border border-white/15 text-xs text-white placeholder-[#9ba1b3]/60 outline-none focus:border-[#c4a8ff] select-text"
          />
          <button
            type="button"
            disabled={loading}
            onClick={() => triggerGenerate()}
            className="px-3 py-1.5 rounded-xl bg-[#c4a8ff]/20 hover:bg-[#c4a8ff]/35 border border-[#c4a8ff]/45 text-[#e4d5ff] text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition-colors shrink-0"
          >
            {loading ? <Loader2 className="w-3.5 h-3.5 animate-spin" /> : <RefreshCw className="w-3.5 h-3.5" />}
            <span>Régénérer</span>
          </button>
        </div>

        {/* Editable Generated Reply Textarea */}
        <div className="flex-1 flex flex-col gap-1 min-h-[135px]">
          <div className="flex items-center justify-between text-[10.5px] text-[#9ba1b3]">
            <span className="flex items-center gap-1.5">
              <Sparkles className="w-3 h-3 text-[#c4a8ff]" />
              <span>Réponse générée (modifiable avant copie)</span>
            </span>
            <span>
              {providerUsed ? `${providerUsed}${modelUsed ? ` • ${modelUsed}` : ""}` : ""}
              {latencyMs ? ` • ${latencyMs} ms` : ""}
              {configuredCount > 0 ? ` (${configuredCount} modèle${configuredCount > 1 ? "s" : ""} actif${configuredCount > 1 ? "s" : ""})` : ""}
            </span>
          </div>
          <div className="relative flex-1 flex">
            <textarea
              value={replyBody}
              onChange={(e) => setReplyBody(e.target.value)}
              placeholder={loading ? "Rédaction de la réponse en cours…" : "La réponse rédigée apparaîtra ici…"}
              className="w-full h-full min-h-[130px] rounded-xl bg-black/55 border border-white/15 p-3 text-xs leading-relaxed text-[#f5f6fa] outline-none focus:border-[#c4a8ff] resize-none select-text"
            />
            {loading && (
              <div className="absolute inset-0 rounded-xl bg-[#0e1017]/60 flex items-center justify-center gap-2 text-xs text-[#e4d5ff] font-medium">
                <Loader2 className="w-4 h-4 animate-spin text-[#c4a8ff]" />
                <span>Rédaction IA en cours…</span>
              </div>
            )}
          </div>
        </div>
      </div>

      {/* Footer Actions */}
      <div className="px-3.5 py-2.5 bg-[#131620] border-t border-white/10 flex items-center justify-between gap-2 shrink-0">
        <button
          type="button"
          onClick={async () => {
            try {
              await apiFetch("/api/dictation/toggle-handsfree", { method: "POST" });
            } catch {}
          }}
          className="px-2.5 py-1.5 rounded-xl bg-white/8 hover:bg-white/14 text-[#d0d5e6] text-xs font-medium flex items-center gap-1.5 cursor-pointer transition-colors"
          title="Dicter une consigne à la voix"
        >
          <Mic className="w-3.5 h-3.5 text-[#c4a8ff]" />
          <span>Dicter une consigne</span>
        </button>

        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={handleCopyOnly}
            disabled={!replyBody.trim()}
            className="px-3 py-1.5 rounded-xl bg-white/10 hover:bg-white/18 text-white text-xs font-semibold flex items-center gap-1.5 cursor-pointer transition-colors disabled:opacity-40"
          >
            {copied ? (
              <>
                <Check className="w-3.5 h-3.5 text-emerald-400" />
                <span>Copié !</span>
              </>
            ) : (
              <>
                <Copy className="w-3.5 h-3.5" />
                <span>{t("pill.copy")}</span>
              </>
            )}
          </button>

          <button
            type="button"
            onClick={handleCopyAndPaste}
            disabled={!replyBody.trim()}
            className="px-3.5 py-1.5 rounded-xl bg-[#c4a8ff] hover:bg-[#d5bfff] text-[#0e1017] text-xs font-bold flex items-center gap-1.5 cursor-pointer transition-colors shadow-md disabled:opacity-40"
          >
            {pasted ? (
              <>
                <Check className="w-3.5 h-3.5" />
                <span>{t("pill.injected")}</span>
              </>
            ) : (
              <>
                <Send className="w-3.5 h-3.5" />
                <span>{t("reply.pasteInMail")}</span>
              </>
            )}
          </button>
        </div>
      </div>
    </div>
  );
};
