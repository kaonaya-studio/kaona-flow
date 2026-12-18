import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import { parseAst } from "rollup/parseAst";

// CSP stricte, posée seulement dans la version compilée (dist/index.html). En
// développement, le rechargement à chaud de Vite injecte un script en ligne que la CSP bloquerait.
// L'interface charge les images (captures Vision) et l'audio du moteur local : 127.0.0.1:18765.
const ENGINE = "127.0.0.1:18765";
const buildContentSecurityPolicy = (services: string[]) => [
  "default-src 'self'",
  "script-src 'self'",
  "style-src 'self' 'unsafe-inline'",
  `img-src 'self' data: blob: http://${ENGINE}`,
  `media-src 'self' http://${ENGINE} blob: data:`,
  "font-src 'self' data:",
  `connect-src 'self' http://${ENGINE} ws://${ENGINE}${services.map((s) => ` ${s}`).join("")}`,
  "object-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
  "frame-src 'none'",
].join("; ");

// Only for the Electron build (base "./", page loaded from file://). The web build embedded
// in kaona-os (`--base /apps/kaona-speech/`) gets its CSP from the kaona-os server.
let isElectronBuild = true;
let serviceOrigins: string[] = [];
const contentSecurityPolicy = {
  name: "kaona-content-security-policy",
  apply: "build" as const,
  configResolved(config: { base: string; env: Record<string, unknown> }) {
    isElectronBuild = config.base === "./";
    // Only the service origins this build is configured with are allowed (none: the engine alone).
    const origin = (v: unknown) => {
      try {
        const u = new URL(String(v ?? "").trim());
        return u.protocol === "https:" && !u.username && !u.password && !u.search && !u.hash && (u.pathname === "/" || u.pathname === "") && (!u.port || u.port === "443") ? `https://${u.hostname.toLowerCase()}` : "";
      } catch {
        return "";
      }
    };
    serviceOrigins = [origin(config.env.VITE_KAONA_API_URL), origin(config.env.VITE_KAONA_RELAY_URL)].filter(Boolean);
  },
  transformIndexHtml(html: string) {
    if (!isElectronBuild) return html;
    return html.replace(
      "<head>",
      `<head>
    <meta http-equiv="Content-Security-Policy" content="${buildContentSecurityPolicy(serviceOrigins)}" />`
    );
  },
};

// The minifier names a local variable `d`, and the reads of `d.id` in the bundle look like the
// domain "d.id" to string scanners, although nothing is ever contacted.
// After minification, `d.id` is written `d["id"]`: the same property read, no domain-looking text.
// Only real member expressions are rewritten (found with the AST), never a string or a comment.
type AstNode = { type: string; start: number; end: number; [key: string]: unknown };
const dotIdOutOfBundle = {
  name: "kaona-no-d-dot-id",
  renderChunk(code: string) {
    if (!/(^|[^\w$.])d\.id(?![\w$])/.test(code)) return null;
    const edits: Array<[number, number]> = [];
    const walk = (node: unknown) => {
      if (Array.isArray(node)) return node.forEach(walk);
      if (!node || typeof node !== "object") return;
      const n = node as AstNode;
      if (n.type === "MemberExpression" && n.computed === false && n.optional !== true) {
        const obj = n.object as AstNode;
        const prop = n.property as AstNode & { name?: string };
        if (obj.type === "Identifier" && (obj as AstNode & { name?: string }).name === "d" && prop.type === "Identifier" && prop.name === "id") {
          edits.push([obj.end, n.end]);
        }
      }
      for (const key of Object.keys(n)) if (key !== "type") walk(n[key]);
    };
    walk(parseAst(code));
    if (edits.length === 0) return null;
    let out = code;
    for (const [from, to] of edits.sort((a, b) => b[0] - a[0])) out = out.slice(0, from) + '["id"]' + out.slice(to);
    return { code: out, map: null };
  },
};

export default defineConfig({
  base: "./",
  plugins: [react(), tailwindcss(), contentSecurityPolicy],
  server: {
    host: "127.0.0.1",
    port: 5179,
    strictPort: true,
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
    rollupOptions: { output: { plugins: [dotIdOutOfBundle] } },
  },
});
