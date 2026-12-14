const { app, BrowserWindow, ipcMain, screen, Tray, Menu, nativeImage, shell, session, webContents } = require("electron");
const path = require("path");
const { spawn } = require("child_process");
const http = require("http");

// Kaona Flow (ex-Kaona Speech): the internal name stays "Kaona Speech" on purpose. It names the
// user data folder (%APPDATA%\Kaona Speech, ~/Library/Application Support/Kaona Speech), the
// single-instance lock and the macOS bundle the updater replaces. Only the displayed name changed.
app.setName("Kaona Speech");
if (process.platform === "win32") {
  app.setAppUserModelId("com.kaona.speech");
}

// Never let an automated/sandboxed run (e.g. ANTIGRAVITY_AGENT=1 inside exebox-* desktop)
// acquire the user's interactive %APPDATA%\Kaona Speech single-instance lock!
const IS_AGENT_SANDBOX =
  process.platform === "win32" && process.env.ANTIGRAVITY_AGENT === "1" && process.env.KAONA_ALLOW_REAL_LOCK !== "1";
if (process.env.KAONA_USER_DATA_DIR) {
  app.setPath("userData", process.env.KAONA_USER_DATA_DIR);
} else if (IS_AGENT_SANDBOX) {
  app.setPath("userData", path.join(app.getPath("temp"), "KaonaSpeech-AgentSandbox"));
}

// `--dev` n'est lu qu'en développement (`electron . --dev`, où process.defaultApp
// est vrai). Une version installée l'ignore, même s'il arrive par un lien kaonaspeech://.
const isDev = process.argv.includes("--dev") && Boolean(process.defaultApp);
const ROOT_DIR = path.resolve(__dirname, "../../..");
const IS_MAC = process.platform === "darwin";
const IS_LINUX = process.platform === "linux";
const IS_POSIX = IS_MAC || IS_LINUX;
const IS_WIN_PACKAGED =
  process.platform === "win32" &&
  !process.defaultApp &&
  require("fs").existsSync(path.join(process.resourcesPath || "", "engine-build.txt"));
const IS_LINUX_PACKAGED =
  IS_LINUX &&
  !process.defaultApp &&
  require("fs").existsSync(path.join(process.resourcesPath || "", "engine-build.txt"));
// macOS: the engine runs from ~/Library/Application Support/KaonaSpeech/runtime (installed by
// apps/macos/build_full_app.sh), started through its macOS layer (engine/macos/run.py).
// Packaged Windows (.exe): the engine runs from %LOCALAPPDATA%\KaonaSpeech\runtime.
// Packaged Ubuntu/Linux (.deb / .tar.gz): the engine runs from ~/.local/share/kaona-speech/runtime.
const WIN_RUNTIME_DIR = path.join(
  process.env.LOCALAPPDATA || path.join(app.getPath("home"), "AppData", "Local"),
  "KaonaSpeech",
  "runtime"
);
const LINUX_RUNTIME_DIR = path.join(
  process.env.XDG_DATA_HOME || path.join(app.getPath("home"), ".local", "share"),
  "kaona-speech",
  "runtime"
);
const ENGINE_ROOT = IS_MAC
  ? path.join(app.getPath("home"), "Library", "Application Support", "KaonaSpeech", "runtime")
  : IS_WIN_PACKAGED
  ? WIN_RUNTIME_DIR
  : IS_LINUX_PACKAGED
  ? LINUX_RUNTIME_DIR
  : ROOT_DIR;
const ENGINE_PYTHON = IS_POSIX
  ? path.join(ENGINE_ROOT, "engine", ".venv", "bin", "python")
  : path.join(ENGINE_ROOT, "engine", ".venv", "Scripts", "python.exe");
const ENGINE_MAIN = path.join(ENGINE_ROOT, "engine", "main.py");
const ENGINE_ARGS = IS_MAC
  ? ["-m", "engine.macos.run"]
  : IS_LINUX
  ? ["-m", "engine.linux.run"]
  : [ENGINE_MAIN];
const ENGINE_PORT = 18765;

// The engine requires its local token (X-Kaona-Token) on every request and on /ws.
// It writes it at each launch to a file of the user's profile (engine/security.py); it is read
// here, again when it changes (engine restarted), and never put in a URL.
const ENGINE_TOKEN_FILE = process.env.KAONA_TOKEN_FILE
  ? process.env.KAONA_TOKEN_FILE
  : process.platform === "win32"
  ? path.join(process.env.LOCALAPPDATA || path.join(app.getPath("home"), "AppData", "Local"), "KaonaSpeech", "engine-token")
  : IS_MAC
  ? path.join(app.getPath("home"), "Library", "Application Support", "KaonaSpeech", "engine-token")
  : path.join(app.getPath("home"), ".config", "kaona-speech", "engine-token");
let engineTokenCache = { value: "", readAt: 0 };
function invalidateEngineTokenCache() {
  engineTokenCache = { value: "", readAt: 0 };
}
function readEngineToken() {
  const now = Date.now();
  if (engineTokenCache.value && now - engineTokenCache.readAt < 250) return engineTokenCache.value;
  try {
    engineTokenCache = { value: require("fs").readFileSync(ENGINE_TOKEN_FILE, "ascii").trim(), readAt: now };
  } catch (e) {
    engineTokenCache = { value: "", readAt: now };
  }
  return engineTokenCache.value;
}
function engineHeaders(extra = {}) {
  const token = readEngineToken();
  return token ? { ...extra, "X-Kaona-Token": token } : extra;
}
// Adds the token to every request of the windows to the engine (fetch, <audio>, WebSocket).
function installEngineTokenHeader() {
  const filter = {
    urls: [
      `http://127.0.0.1:${ENGINE_PORT}/*`,
      `http://localhost:${ENGINE_PORT}/*`,
      `ws://127.0.0.1:${ENGINE_PORT}/*`,
      `ws://localhost:${ENGINE_PORT}/*`,
    ],
  };
  session.defaultSession.webRequest.onBeforeSendHeaders(filter, (details, callback) => {
    const requestHeaders = { ...details.requestHeaders };
    // Le jeton n'est ajouté qu'aux requêtes des fenêtres de l'app (interface
    // locale), jamais à celles d'un contenu étranger qui se serait chargé ailleurs.
    if (isAppWebContentsId(details.webContentsId)) {
      const token = readEngineToken();
      if (token) requestHeaders["X-Kaona-Token"] = token;
    }
    callback({ requestHeaders });
  });
}

// Verrouillage commun de la suite (window-security.cjs 1.1.0, copié
// sans modification depuis Kaona Wheel). L'interface de l'app = le serveur Vite en développement,
// sinon exactement dist/index.html (toutes les fenêtres le chargent, avec ?window=…).
const windowSecurity = require("./window-security.cjs");
const isAppUrl = windowSecurity.createAppPageMatcher({
  isDev,
  devOrigin: "http://127.0.0.1:5179",
  indexHtmlPath: path.join(__dirname, "../dist/index.html"),
});
// Avant le premier ipcMain.on/handle et la première fenêtre : navigation, redirections, webviews
// et nouvelles fenêtres bloquées ; tout appel IPC d'une autre page est refusé ou ignoré.
windowSecurity.installNavigationGuards(app, isAppUrl);
windowSecurity.installIpcSenderGuard(ipcMain, isAppUrl);
const appWebPreferences = (extra) => windowSecurity.secureWebPreferences(path.join(__dirname, "preload.cjs"), extra);

function isAppWebContentsId(id) {
  if (typeof id !== "number") return false;
  const wc = webContents.fromId(id);
  return Boolean(wc && !wc.isDestroyed() && isAppUrl(wc.getURL()));
}

// Posé après la garde commune, ce gestionnaire la remplace pour une seule chose : un lien web
// (http/https) part dans le navigateur de l'utilisateur. Aucune fenêtre Electron ne s'ouvre.
app.on("web-contents-created", (_event, contents) => {
  contents.setWindowOpenHandler(({ url }) => {
    if (typeof url === "string" && /^https?:\/\//i.test(url)) shell.openExternal(url);
    return { action: "deny" };
  });
});
ipcMain.on("engine-token", (event) => {
  event.returnValue = readEngineToken();
});

// macOS: the app carries its engine (Resources/engine, with uv in Resources/bin) so that an
// update of the app updates the engine too. At launch, a new build is copied into the
// runtime folder (its data/ and .venv/ stay) and its Python dependencies installed.
// macOS and Linux, like Windows (44f3e0a): uv installs the engine's Python into the runtime
// folder (runtime/python), never into the user's uv folder or ~/.local/bin, where
// `uv python install` would rewrite links and shims other tools rely on.
// uv gets an allow-listed environment, never UV_*, PIP_* or SSL_CERT_* of the
// account (electron/uv-env.cjs).
function engineUvEnv() {
  return require("./uv-env.cjs").uvSafeEnv({
    UV_PYTHON_INSTALL_DIR: path.join(ENGINE_ROOT, "python"),
    UV_PYTHON_PREFERENCE: "only-managed",
    UV_PYTHON_INSTALL_BIN: "0",
  });
}
// Microsoft Store (MSIX) build: the Store installs updates, the package is read-only and
// Windows owns start-up. The engine gets KAONA_WINDOWS_STORE=1.
// KAONA_TEST_WINDOWS_STORE=1 shows the Store behaviour from a normal build (tests, Windows Sandbox).
const IS_WINDOWS_STORE =
  process.platform === "win32" &&
  (Boolean(process.windowsStore) || process.env.KAONA_TEST_WINDOWS_STORE === "1");
// The first install of the engine (uv, Python, ~13 000 files) never starts on
// its own. The user starts it from the dashboard; an engine already installed (marker or venv
// present) is updated as before, without asking again.
const ENGINE_CONSENT_FILE = path.join(ENGINE_ROOT, "engine-consent.txt");
function isPackagedEngineHost() {
  if (IS_WIN_PACKAGED || IS_LINUX_PACKAGED) return true;
  return IS_MAC && !process.defaultApp && process.execPath.includes(".app/Contents/MacOS/");
}
function engineNeedsConsent() {
  if (!isPackagedEngineHost()) return false;
  const fs = require("fs");
  return (
    !fs.existsSync(ENGINE_CONSENT_FILE) &&
    !fs.existsSync(path.join(ENGINE_ROOT, "engine-build.txt")) &&
    !fs.existsSync(ENGINE_PYTHON)
  );
}
// After a failed install, wait before trying again (the engine watchdog calls us often).
const ENGINE_RETRY_MS = 5 * 60 * 1000;
let engineInstalling = null;
let macEngineFailedAt = 0;
function prepareMacEngine() {
  // Not app.isPackaged: Electron decides it by the binary's name, still « Electron » here.
  if (!IS_MAC || process.defaultApp || !process.execPath.includes(".app/Contents/MacOS/")) return Promise.resolve();
  if (engineInstalling) return engineInstalling;
  if (macEngineFailedAt && Date.now() - macEngineFailedAt < ENGINE_RETRY_MS) return Promise.resolve();
  if (engineNeedsConsent()) return Promise.resolve();
  engineInstalling = (async () => {
    const fs = require("fs");
    const crypto = require("crypto");
    const { execFile } = require("child_process");
    const res = process.resourcesPath;
    const bundled = path.join(res, "engine");
    const buildFile = path.join(res, "engine-build.txt");
    if (!fs.existsSync(bundled) || !fs.existsSync(buildFile)) return;
    const build = fs.readFileSync(buildFile, "utf8").trim();
    const marker = path.join(ENGINE_ROOT, "engine-build.txt");
    const python = ENGINE_PYTHON;
    const installed = fs.existsSync(marker) ? fs.readFileSync(marker, "utf8").trim() : "";
    if (installed === build && fs.existsSync(python)) return;

    const run = (cmd, args) =>
      new Promise((resolve, reject) =>
        execFile(cmd, args, { maxBuffer: 32 * 1024 * 1024, env: engineUvEnv() }, (err, _out, stderr) =>
          err ? reject(new Error(`${path.basename(cmd)} : ${String(stderr || err.message).slice(-400)}`)) : resolve()
        )
      );
    fs.mkdirSync(path.join(ENGINE_ROOT, "engine"), { recursive: true });
    fs.mkdirSync(path.join(ENGINE_ROOT, "data"), { recursive: true });
    // The Mac app no longer ships engine/win32: drop the copy an older version left.
    if (!fs.existsSync(path.join(bundled, "win32"))) {
      fs.rmSync(path.join(ENGINE_ROOT, "engine", "win32"), { recursive: true, force: true });
    }
    fs.cpSync(bundled, path.join(ENGINE_ROOT, "engine"), {
      recursive: true,
      force: true,
      filter: (src) => !src.includes(`${path.sep}.venv`) && !src.includes("__pycache__"),
    });
    const req = path.join(ENGINE_ROOT, "engine", "macos", "requirements.lock.txt");
    const reqHash = crypto.createHash("sha256").update(fs.readFileSync(req)).digest("hex");
    const reqMarker = path.join(ENGINE_ROOT, "requirements-installed.txt");
    const reqDone = fs.existsSync(reqMarker) && fs.readFileSync(reqMarker, "utf8").trim() === reqHash;
    if (!fs.existsSync(python) || !reqDone) {
      const uv = path.join(res, "bin", "uv");
      // An existing venv keeps its Python: only a missing one is (re)created, in our folder.
      if (!fs.existsSync(python)) {
        await run(uv, ["python", "install", "3.12"]);
        await run(uv, ["venv", "-q", "-p", "3.12", path.join(ENGINE_ROOT, "engine", ".venv")]);
      }
      await run(uv, ["pip", "install", "-q", "--require-hashes", "--no-config", "-p", python, "-r", req]);
      fs.writeFileSync(reqMarker, reqHash);
    }
    fs.writeFileSync(marker, build);
    macEngineFailedAt = 0;
  })()
    .catch((e) => {
      macEngineFailedAt = Date.now();
      console.error(`[moteur] installation impossible : ${e.message}`);
    })
    .finally(() => {
      engineInstalling = null;
    });
  return engineInstalling;
}

// Les dépendances Python s'installent depuis un fichier verrouillé
// (requirements.lock.txt : versions exactes + empreintes SHA-256, généré par
// installer/lock_requirements.py). uv refuse tout paquet dont l'empreinte diffère, et
// --no-config ignore un uv.toml ou un index imposé par l'environnement de l'utilisateur.

// The runtime installs its Python with uv into its own folder (runtime\python), never into the
// user's uv folder (%APPDATA%\uv\python): `uv python install` rewrites the shared
// cpython-3.12 link there, and when another program runs from that link Windows refuses, uv
// leaves an empty folder, and every uv venv on the machine loses its Python (2.4.3, 27/11).
const WIN_ENGINE_PYTHON_DIR = path.join(WIN_RUNTIME_DIR, "python");
let winEngineInstalling = null;
// After a failed install, wait before trying again (the engine watchdog calls us often).
let winEngineFailedAt = 0;
const WIN_ENGINE_RETRY_MS = 5 * 60 * 1000;
function prepareWindowsEngine() {
  if (!IS_WIN_PACKAGED) return Promise.resolve();
  if (winEngineInstalling) return winEngineInstalling;
  if (winEngineFailedAt && Date.now() - winEngineFailedAt < WIN_ENGINE_RETRY_MS) return Promise.resolve();
  if (engineNeedsConsent()) return Promise.resolve();
  winEngineInstalling = (async () => {
    const fs = require("fs");
    const crypto = require("crypto");
    const { execFile } = require("child_process");
    const res = process.resourcesPath;
    const bundled = path.join(res, "engine");
    const buildFile = path.join(res, "engine-build.txt");
    if (!fs.existsSync(bundled) || !fs.existsSync(buildFile)) return;
    const build = fs.readFileSync(buildFile, "utf8").trim();
    const marker = path.join(ENGINE_ROOT, "engine-build.txt");
    const python = ENGINE_PYTHON;
    const installed = fs.existsSync(marker) ? fs.readFileSync(marker, "utf8").trim() : "";
    if (installed === build && fs.existsSync(python)) return;

    const uvEnv = require("./uv-env.cjs").uvSafeEnv({
      UV_PYTHON_INSTALL_DIR: WIN_ENGINE_PYTHON_DIR,
      UV_PYTHON_PREFERENCE: "only-managed",
      UV_PYTHON_INSTALL_BIN: "0",
      UV_PYTHON_INSTALL_REGISTRY: "0",
    });
    const run = (cmd, args) =>
      new Promise((resolve, reject) =>
        execFile(cmd, args, { maxBuffer: 32 * 1024 * 1024, windowsHide: true, env: uvEnv }, (err, _out, stderr) =>
          err ? reject(new Error(`${path.basename(cmd)} : ${String(stderr || err.message).slice(-400)}`)) : resolve()
        )
      );

    fs.mkdirSync(path.join(ENGINE_ROOT, "engine"), { recursive: true });
    fs.mkdirSync(path.join(ENGINE_ROOT, "data"), { recursive: true });
    fs.cpSync(bundled, path.join(ENGINE_ROOT, "engine"), {
      recursive: true,
      force: true,
      filter: (src) => !src.includes(`${path.sep}.venv`) && !src.includes("__pycache__"),
    });

    const req = path.join(ENGINE_ROOT, "engine", "requirements.lock.txt");
    const reqHash = crypto.createHash("sha256").update(fs.readFileSync(req)).digest("hex");
    const reqMarker = path.join(ENGINE_ROOT, "requirements-installed.txt");
    const reqDone = fs.existsSync(reqMarker) && fs.readFileSync(reqMarker, "utf8").trim() === reqHash;
    if (!fs.existsSync(python) || !reqDone) {
      const uv = path.join(res, "bin", "uv.exe");
      if (!fs.existsSync(uv)) throw new Error("uv.exe absent des ressources");
      // An existing venv keeps its Python: only a missing one is (re)created, in our folder.
      if (!fs.existsSync(python)) {
        await run(uv, ["python", "install", "3.12"]);
        await run(uv, ["venv", "-q", "-p", "3.12", path.join(ENGINE_ROOT, "engine", ".venv")]);
      }
      await run(uv, ["pip", "install", "-q", "--require-hashes", "--no-config", "-p", python, "-r", req]);
      fs.writeFileSync(reqMarker, reqHash);
    }
    fs.writeFileSync(marker, build);
    winEngineFailedAt = 0;
  })()
    .catch((e) => {
      winEngineFailedAt = Date.now();
      console.error(`[moteur-win] installation impossible : ${e.message}`);
    })
    .finally(() => {
      winEngineInstalling = null;
    });
  return winEngineInstalling;
}

let linuxEngineInstalling = null;
let linuxEngineFailedAt = 0;
function prepareLinuxEngine() {
  if (!IS_LINUX_PACKAGED) return Promise.resolve();
  if (linuxEngineInstalling) return linuxEngineInstalling;
  if (linuxEngineFailedAt && Date.now() - linuxEngineFailedAt < ENGINE_RETRY_MS) return Promise.resolve();
  if (engineNeedsConsent()) return Promise.resolve();
  linuxEngineInstalling = (async () => {
    const fs = require("fs");
    const crypto = require("crypto");
    const { execFile } = require("child_process");
    const res = process.resourcesPath;
    const bundled = path.join(res, "engine");
    const buildFile = path.join(res, "engine-build.txt");
    if (!fs.existsSync(bundled) || !fs.existsSync(buildFile)) return;
    const build = fs.readFileSync(buildFile, "utf8").trim();
    const marker = path.join(ENGINE_ROOT, "engine-build.txt");
    const python = ENGINE_PYTHON;
    const installed = fs.existsSync(marker) ? fs.readFileSync(marker, "utf8").trim() : "";
    if (installed === build && fs.existsSync(python)) return;

    const run = (cmd, args) =>
      new Promise((resolve, reject) =>
        execFile(cmd, args, { maxBuffer: 32 * 1024 * 1024, env: engineUvEnv() }, (err, _out, stderr) =>
          err ? reject(new Error(`${path.basename(cmd)} : ${String(stderr || err.message).slice(-400)}`)) : resolve()
        )
      );

    fs.mkdirSync(path.join(ENGINE_ROOT, "engine"), { recursive: true });
    fs.mkdirSync(path.join(ENGINE_ROOT, "data"), { recursive: true });
    fs.cpSync(bundled, path.join(ENGINE_ROOT, "engine"), {
      recursive: true,
      force: true,
      filter: (src) => !src.includes(`${path.sep}.venv`) && !src.includes("__pycache__"),
    });

    const req = path.join(ENGINE_ROOT, "engine", "linux", "requirements.lock.txt");
    const reqHash = crypto.createHash("sha256").update(fs.readFileSync(req)).digest("hex");
    const reqMarker = path.join(ENGINE_ROOT, "requirements-installed.txt");
    const reqDone = fs.existsSync(reqMarker) && fs.readFileSync(reqMarker, "utf8").trim() === reqHash;
    if (!fs.existsSync(python) || !reqDone) {
      const uv = path.join(res, "bin", "uv");
      if (!fs.existsSync(uv)) throw new Error("uv absent des ressources");
      if (!fs.existsSync(python)) {
        await run(uv, ["python", "install", "3.12"]);
        await run(uv, ["venv", "-q", "-p", "3.12", path.join(ENGINE_ROOT, "engine", ".venv")]);
      }
      await run(uv, ["pip", "install", "-q", "--require-hashes", "--no-config", "-p", python, "-r", req]);
      fs.writeFileSync(reqMarker, reqHash);
    }
    fs.writeFileSync(marker, build);
    linuxEngineFailedAt = 0;
  })()
    .catch((e) => {
      linuxEngineFailedAt = Date.now();
      console.error(`[moteur-linux] installation impossible : ${e.message}`);
    })
    .finally(() => {
      linuxEngineInstalling = null;
    });
  return linuxEngineInstalling;
}

let pillWindow = null;
let visionWindow = null;
let replyWindow = null;
let dashboardWindow = null;
let clipboardHub = null;
let tray = null;
// Settings > Startup & System Tray (window-prefs.cjs): read once, before any window exists.
const windowPrefs = require("./window-prefs.cjs").createWindowPrefs(app.getPath("userData"));
// macOS: true while the Dock icon is hidden by hideDashboardToBackground().
let dockHiddenByUs = false;
let pythonProc = null;
let isQuitting = false;
let userMovedPill = false;
let pillIsActiveOverlay = false;
let pillIgnoreMouse = true;
let pillEffectiveIgnoreMouse = true;
let pillDragging = false;
let pillFocusableKeyboard = false;
let pillScreenAnchor = "bottom-center";
let macDragTimer = null;
let pillHitRects = [];

let visionActive = false;
let visionLocked = false;
let visionWidth = 540;
let visionHeight = 340;
let lastVisionSyncTs = 0;

const PILL_WIDTH = 720;
const PILL_HEIGHT = 340;
const PILL_BOTTOM_MARGIN = 14;
const PILL_SIDE_MARGIN = 18;

function getIdealPillBounds(anchorOverride) {
  const anchor = anchorOverride || pillScreenAnchor || "bottom-center";
  let targetDisplay = screen.getPrimaryDisplay();
  try {
    const cursorPt = screen.getCursorScreenPoint();
    if (cursorPt) {
      targetDisplay = screen.getDisplayNearestPoint(cursorPt) || targetDisplay;
    }
  } catch (e) {}
  const { x, y, width, height } = targetDisplay.workArea;
  let posX = Math.round(x + (width - PILL_WIDTH) / 2);
  let posY = Math.round(y + height - PILL_HEIGHT - PILL_BOTTOM_MARGIN);
  if (anchor === "top-center") {
    posX = Math.round(x + (width - PILL_WIDTH) / 2);
    posY = Math.round(y + PILL_BOTTOM_MARGIN);
  } else if (anchor === "bottom-right") {
    posX = Math.round(x + width - PILL_WIDTH - PILL_SIDE_MARGIN);
    posY = Math.round(y + height - PILL_HEIGHT - PILL_BOTTOM_MARGIN);
  } else if (anchor === "bottom-left") {
    posX = Math.round(x + PILL_SIDE_MARGIN);
    posY = Math.round(y + height - PILL_HEIGHT - PILL_BOTTOM_MARGIN);
  } else if (anchor === "top-right") {
    posX = Math.round(x + width - PILL_WIDTH - PILL_SIDE_MARGIN);
    posY = Math.round(y + PILL_BOTTOM_MARGIN);
  } else if (anchor === "top-left") {
    posX = Math.round(x + PILL_SIDE_MARGIN);
    posY = Math.round(y + PILL_BOTTOM_MARGIN);
  }
  return { x: posX, y: posY, width: PILL_WIDTH, height: PILL_HEIGHT };
}

function isCursorInsideDipHitRects(relX, relY, rects, pad = 6) {
  if (!Array.isArray(rects) || rects.length === 0) return false;
  for (let i = 0; i < rects.length; i++) {
    const r = rects[i];
    if (!r) continue;
    const rx = Number(r.x || 0) - pad;
    const ry = Number(r.y || 0) - pad;
    const rw = Number(r.w || 0) + pad * 2;
    const rh = Number(r.h || 0) + pad * 2;
    if (relX >= rx && relX <= rx + rw && relY >= ry && relY <= ry + rh) {
      return true;
    }
  }
  return false;
}

function updatePillMouseInteractivity() {
  if (!pillWindow || pillWindow.isDestroyed()) return;
  try {
    let shouldCapture = false;
    if (pillDragging || pillFocusableKeyboard) {
      shouldCapture = true;
    } else if (pillIsActiveOverlay && pillHitRects.length > 0) {
      const pt = screen.getCursorScreenPoint();
      const b = pillWindow.getBounds();
      if (pt && b) {
        const relX = pt.x - b.x;
        const relY = pt.y - b.y;
        if (relX >= -8 && relX <= b.width + 8 && relY >= -8 && relY <= b.height + 8) {
          shouldCapture = isCursorInsideDipHitRects(relX, relY, pillHitRects, 6);
        }
      }
    }
    const shouldIgnore = !shouldCapture;
    if (shouldIgnore !== pillEffectiveIgnoreMouse) {
      pillEffectiveIgnoreMouse = shouldIgnore;
      if (shouldIgnore) {
        pillWindow.setIgnoreMouseEvents(true, { forward: true });
        syncPillWin32Clickable(false, true);
      } else {
        pillWindow.setFocusable(true);
        pillWindow.setIgnoreMouseEvents(false);
        syncPillWin32Clickable(false, false);
      }
    }
  } catch (e) {}
}

function syncPillWin32Clickable(focusableForKeyboard = false, clickThrough = false) {
  const body = JSON.stringify({
    focusable: Boolean(focusableForKeyboard),
    click_through: Boolean(clickThrough),
  });
  const req = http.request(
    `http://127.0.0.1:${ENGINE_PORT}/api/pill/focusable`,
    {
      method: "POST",
      headers: engineHeaders({
        "Content-Type": "application/json",
        "Content-Length": Buffer.byteLength(body),
      }),
    },
    () => {}
  );
  req.on("error", () => {});
  req.write(body);
  req.end();
}

// macOS: a pill with nothing on screen is hidden for real. A shown transparent panel, even
// click-through, is still a window of the app: Mission Control and "Show All Windows" list it as
// an empty Kaona Speech overlay window.
let pillMacHideTimer = null;
// macOS: an overlay (pill, Vision frame) is never a window of its own in Mission Control or App Exposé.
// Set at creation (hiddenInMissionControl), and again after any call that rewrites the collection
// behaviour. An idle overlay is also hidden (hideIdlePillOnMac, vision-set-active): a transparent window
// left shown still counts as a window of the app there.
function hideFromMissionControl(win) {
  if (!IS_MAC || !win || win.isDestroyed()) return;
  try {
    if (typeof win.setHiddenInMissionControl === "function") win.setHiddenInMissionControl(true);
  } catch (e) {}
}

function hideIdlePillOnMac() {
  if (!IS_MAC || !pillWindow || pillWindow.isDestroyed()) return;
  clearTimeout(pillMacHideTimer);
  // Leaves the pill's own fade-out the time to play before the window goes.
  pillMacHideTimer = setTimeout(() => {
    pillMacHideTimer = null;
    if (pillWindow && !pillWindow.isDestroyed() && !pillIsActiveOverlay && !pillDragging && pillWindow.isVisible()) {
      pillWindow.hide();
    }
  }, 450);
}

function elevatePillToTopmost(recenterOnActiveDisplay = false, forceShow = false) {
  if (!pillWindow || pillWindow.isDestroyed()) return;
  if (pillDragging) return;
  try {
    pillWindow.setTitle("KaonaSpeechPillOverlay");
    if (IS_POSIX && recenterOnActiveDisplay && !userMovedPill) {
      pillWindow.setBounds(getIdealPillBounds(), false);
    }
    // On macOS an idle pill stays hidden (hideIdlePillOnMac), even when forced to the front.
    if (!pillIsActiveOverlay && (!forceShow || IS_MAC)) {
      return;
    }
    if (pillMacHideTimer) {
      clearTimeout(pillMacHideTimer);
      pillMacHideTimer = null;
    }
    const wasHidden = forceShow || !pillWindow.isVisible();
    if (wasHidden) {
      pillWindow.showInactive();
    }
    pillWindow.setAlwaysOnTop(true, "screen-saver", 1);
    // Re-applied only when the window has just been shown: this runs every 1.5 s while the pill is
    // active, and re-arming setIgnoreMouseEvents(true, { forward: true }) (a mouse hook on Windows)
    // that often made the pointer hitch. updatePillMouseInteractivity() keeps the flag in sync.
    if (wasHidden) {
      if (pillEffectiveIgnoreMouse) {
        pillWindow.setIgnoreMouseEvents(true, { forward: true });
      } else {
        pillWindow.setIgnoreMouseEvents(false);
      }
    }
  } catch (e) {}
}

// The tray / menu bar icon is the only way back to a window hidden with its Dock icon or taskbar
// button: without a tray (it failed to load), never hide them.
function canHideFromDock() {
  return Boolean(tray) && windowPrefs.get().hideFromDockWhenMinimized;
}

function restoreDockIcon() {
  if (!IS_MAC || !dockHiddenByUs) return;
  dockHiddenByUs = false;
  try {
    const shown = app.dock && app.dock.show();
    if (shown && typeof shown.catch === "function") shown.catch(() => {});
  } catch (e) {}
}

// "Réduire" and "Fermer" (kept in the background): the window goes; with "Masquer du Dock quand réduit",
// so does the Dock icon on macOS (Windows and Linux: a hidden window has no taskbar button).
function hideDashboardToBackground() {
  if (!dashboardWindow || dashboardWindow.isDestroyed()) return;
  dashboardWindow.hide();
  if (IS_MAC && canHideFromDock() && app.dock && !dockHiddenByUs) {
    try {
      app.dock.hide();
      dockHiddenByUs = true;
    } catch (e) {}
  }
}

function minimizeDashboard() {
  if (!dashboardWindow || dashboardWindow.isDestroyed()) return;
  if (canHideFromDock()) hideDashboardToBackground();
  else dashboardWindow.minimize();
}

function closeDashboard() {
  if (!dashboardWindow || dashboardWindow.isDestroyed()) return;
  if (windowPrefs.get().closeToBackground) {
    hideDashboardToBackground();
  } else {
    isQuitting = true;
    app.quit();
  }
}

function bringDashboardToFront() {
  if (!dashboardWindow || dashboardWindow.isDestroyed()) return;
  restoreDockIcon();
  if (dashboardWindow.isMinimized()) {
    dashboardWindow.restore();
  }
  // Force Windows to bypass any inherited SW_HIDE startup flag by toggling show + topmost
  dashboardWindow.show();
  dashboardWindow.setAlwaysOnTop(true);
  dashboardWindow.focus();
  dashboardWindow.moveTop();
  setTimeout(() => {
    if (dashboardWindow && !dashboardWindow.isDestroyed()) {
      dashboardWindow.setAlwaysOnTop(false);
    }
    elevatePillToTopmost(false, true);
  }, 400);
}

let pendingForceShowDashboard = false;
let engineBootInFlight = null;

// Prevent multiple instances of Kaona Speech
const gotTheLock = app.requestSingleInstanceLock();
if (!gotTheLock) {
  app.quit();
} else {
  app.on("second-instance", () => {
    pendingForceShowDashboard = true;
    bringDashboardToFront();
    ensurePythonEngine();
  });
}

function checkEngineStatus() {
  return new Promise((resolve) => {
    const req = http.get(`http://127.0.0.1:${ENGINE_PORT}/api/status`, { headers: engineHeaders() }, (res) => {
      let raw = "";
      res.setEncoding("utf8");
      res.on("data", (chunk) => {
        if (raw.length < 65536) raw += chunk;
      });
      res.on("end", () => {
        if (res.statusCode !== 200) {
          invalidateEngineTokenCache();
          resolve({ running: false, statusCode: res.statusCode, win32Desktop: null });
          return;
        }
        let win32Desktop = null;
        try {
          const parsed = JSON.parse(raw);
          win32Desktop = parsed && parsed.win32_desktop ? String(parsed.win32_desktop) : null;
        } catch (e) {}
        resolve({ running: true, statusCode: 200, win32Desktop });
      });
    });
    req.on("error", () => resolve({ running: false, statusCode: 0, win32Desktop: null }));
    req.setTimeout(1200, () => {
      req.destroy();
      resolve({ running: false, statusCode: 0, win32Desktop: null });
    });
  });
}

function checkEngineRunning() {
  return checkEngineStatus().then((st) => st.running);
}

function requestRemoteEngineShutdown() {
  return new Promise((resolve) => {
    const req = http.request(
      `http://127.0.0.1:${ENGINE_PORT}/api/engine/shutdown`,
      {
        method: "POST",
        headers: engineHeaders({ "Content-Type": "application/json", "Content-Length": "2" }),
      },
      (res) => {
        res.resume();
        resolve(res.statusCode === 200);
      }
    );
    req.on("error", () => resolve(false));
    req.setTimeout(1000, () => {
      req.destroy();
      resolve(false);
    });
    req.write("{}");
    req.end();
  });
}

function ensurePythonEngine() {
  if (isQuitting) return Promise.resolve();
  if (engineBootInFlight) return engineBootInFlight;
  engineBootInFlight = (async () => {
    // Our engine child is still alive: a slow /api/status (Whisper busy, GIL contention) is NOT a
    // dead engine. Spawning a second one here used to leave an orphan WH_KEYBOARD_LL hook behind
    // that froze all keyboard input system-wide.
    if (pythonProc && pythonProc.exitCode === null && pythonProc.signalCode === null) return;
    if (IS_WIN_PACKAGED) {
      await prepareWindowsEngine();
    } else if (IS_LINUX_PACKAGED) {
      await prepareLinuxEngine();
    } else if (IS_MAC) {
      await prepareMacEngine();
    }
    let st = await checkEngineStatus();
    if (st.running) {
      // If we are on the user's real interactive Windows desktop ("Default") and port 18765 is held
      // by an orphaned sandbox engine (e.g. "exebox-*"), shut down that ghost engine so our new
      // engine binds WH_KEYBOARD_LL hotkeys and Pill HWNDs on the real "Default" desktop!
      if (
        process.platform === "win32" &&
        !IS_AGENT_SANDBOX &&
        st.win32Desktop &&
        st.win32Desktop.toLowerCase() !== "default"
      ) {
        await requestRemoteEngineShutdown();
        for (let w = 0; w < 10; w++) {
          await new Promise((r) => setTimeout(r, 150));
          const checkAgain = await checkEngineStatus();
          if (!checkAgain.running) break;
        }
        invalidateEngineTokenCache();
      } else {
        syncDictationLanguageFromEngine();
        return;
      }
    }
    let stdio = "ignore";
    if (IS_MAC || IS_WIN_PACKAGED || IS_LINUX_PACKAGED) {
      // Keep the engine's output for troubleshooting in packaged builds.
      try {
        const fs = require("fs");
        const logDir = IS_MAC
          ? path.join(app.getPath("home"), "Library", "Logs", "KaonaSpeech")
          : IS_LINUX
          ? path.join(
              process.env.XDG_DATA_HOME || path.join(app.getPath("home"), ".local", "share"),
              "kaona-speech",
              "logs"
            )
          : path.join(
              process.env.LOCALAPPDATA || path.join(app.getPath("home"), "AppData", "Local"),
              "KaonaSpeech",
              "logs"
            );
        fs.mkdirSync(logDir, { recursive: true });
        const fd = fs.openSync(path.join(logDir, "engine.log"), "a");
        stdio = ["ignore", fd, fd];
      } catch (e) {}
    }
    const childEnv = { ...process.env };
    if (process.resourcesPath) {
      childEnv.KAONA_RESOURCES_DIR = process.resourcesPath;
    }
    if (IS_WINDOWS_STORE) childEnv.KAONA_WINDOWS_STORE = "1";
    else delete childEnv.KAONA_WINDOWS_STORE;
    delete childEnv.ELECTRON_RUN_AS_NODE;
    if (!IS_AGENT_SANDBOX) {
      delete childEnv.ANTIGRAVITY_AGENT;
    }
    if (!require("fs").existsSync(ENGINE_PYTHON)) {
      // Runtime not installed (yet, or the install failed): no "spawn ENOENT" dialog; the
      // watchdog tries again later.
      console.error(`[moteur] Python du moteur absent : ${ENGINE_PYTHON}`);
      return;
    }
    pythonProc = spawn(ENGINE_PYTHON, ENGINE_ARGS, {
      cwd: ENGINE_ROOT,
      env: childEnv,
      windowsHide: true,
      stdio,
    });
    pythonProc.on("error", (e) => {
      console.error(`[moteur] lancement impossible : ${e.message}`);
      pythonProc = null;
    });
    pythonProc.on("exit", () => {
      pythonProc = null;
    });
    for (let i = 0; i < 20; i++) {
      await new Promise((r) => setTimeout(r, 250));
      invalidateEngineTokenCache();
      if (await checkEngineRunning()) {
        syncDictationLanguageFromEngine();
        break;
      }
    }
  })().finally(() => {
    engineBootInFlight = null;
  });
  return engineBootInFlight;
}

function getAppUrl(windowType) {
  if (isDev) {
    return `http://127.0.0.1:5179/?window=${windowType}`;
  }
  const indexHtml = path.join(__dirname, "../dist/index.html");
  return `file://${indexHtml.replace(/\\/g, "/")}?window=${windowType}`;
}

function createTrayIcon() {
  if (IS_MAC) {
    // A Template image (black + alpha, the orb's ring and core): macOS tints it for light and dark
    // menu bars. trayTemplate@2x.png is picked up by name on Retina screens.
    const tpl = nativeImage.createFromPath(path.join(__dirname, "trayTemplate.png"));
    if (!tpl.isEmpty()) {
      tpl.setTemplateImage(true);
      return tpl;
    }
    const img = nativeImage.createFromPath(path.join(__dirname, "icon.png"));
    return img.isEmpty() ? img : img.resize({ width: 18, height: 18, quality: "best" });
  }
  if (process.platform === "win32") {
    // The .ico carries 16, 24 and 32 px: Windows picks the one for the screen's scale. Read from
    // app.asar.unpacked in the packed build (scripts/pack-app.mjs unpacks the icons), else as is.
    const icoPath = path.join(__dirname, "icon.ico");
    for (const p of [icoPath.replace(`app.asar${path.sep}`, `app.asar.unpacked${path.sep}`), icoPath]) {
      const ico = nativeImage.createFromPath(p);
      if (!ico.isEmpty()) return ico;
    }
  }
  return nativeImage.createFromPath(path.join(__dirname, "icon.png"));
}

function createPillWindow() {
  const bounds = getIdealPillBounds();

  pillWindow = new BrowserWindow({
    width: bounds.width,
    height: bounds.height,
    x: bounds.x,
    y: bounds.y,
    frame: false,
    transparent: true,
    backgroundColor: "#00000000",
    resizable: false,
    movable: true,
    minimizable: false,
    maximizable: false,
    closable: false,
    alwaysOnTop: true,
    skipTaskbar: true,
    // CRITICAL: Must be `focusable: true` on Windows! In Electron's `native_window_views_win.cc`,
    // `focusable: false` calls `::EnableWindow(hwnd, FALSE)` (`WS_DISABLED`), which blocks ALL
    // mouse clicks on the pill and its dictionary Confirm/Edit/Cancel buttons!
    // Focus-stealing prevention is handled via `showInactive()` + Win32 `WS_EX_NOACTIVATE`.
    focusable: true,
    hasShadow: false,
    // macOS: a non-activating panel, so the pill never takes the focus from the app being dictated into.
    type: IS_MAC ? "panel" : "toolbar",
    // macOS: an overlay, not a window of its own in Mission Control / App Exposé.
    hiddenInMissionControl: true,
    title: "KaonaSpeechPillInit",
    show: false,
    webPreferences: appWebPreferences({ backgroundThrottling: false }),
  });

  // Synchronously map the Chromium DirectComposition surface (WM_SHOWWINDOW -> compositor->SetVisible(true))
  // BEFORE exposing the "KaonaSpeechPillOverlay" title to Python's Win32 guardian.
  pillWindow.setIgnoreMouseEvents(true, { forward: true });
  if (IS_MAC) {
    // skipTransformProcessType keeps the app's Dock / menu-bar state as it is.
    pillWindow.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true, skipTransformProcessType: true });
    // setVisibleOnAllWorkspaces rewrites the window's collection behaviour: out of Mission Control again.
    hideFromMissionControl(pillWindow);
  } else {
    // macOS shows it only once the pill has something on screen (pill-set-active-overlay).
    pillWindow.showInactive();
  }
  pillWindow.setAlwaysOnTop(true, "screen-saver", 1);
  pillWindow.setTitle("KaonaSpeechPillOverlay");

  pillWindow.on("page-title-updated", (e) => {
    e.preventDefault();
    if (pillWindow && !pillWindow.isDestroyed()) {
      pillWindow.setTitle("KaonaSpeechPillOverlay");
    }
  });

  pillWindow.webContents.on("did-finish-load", () => {
    if (pillWindow && !pillWindow.isDestroyed()) {
      pillWindow.setTitle("KaonaSpeechPillOverlay");
      if (!IS_MAC || pillIsActiveOverlay) pillWindow.showInactive();
      pillWindow.setAlwaysOnTop(true, "screen-saver", 1);
    }
  });

  pillWindow.loadURL(getAppUrl("pill"));
}

function syncVisionBoundsToEngine(force = false) {
  if (!visionWindow || visionWindow.isDestroyed()) return;
  const now = Date.now();
  if (!force && now - lastVisionSyncTs < 95) return;
  lastVisionSyncTs = now;
  try {
    const b = visionWindow.getBounds();
    const disp = screen.getDisplayMatching(b) || screen.getPrimaryDisplay();
    const scaleFactor = (disp && disp.scaleFactor) || 1.0;
    const body = JSON.stringify({
      x: b.x,
      y: b.y,
      width: b.width,
      height: b.height,
      scale_factor: scaleFactor,
    });
    const req = http.request(
      `http://127.0.0.1:${ENGINE_PORT}/api/vision-aware/bounds`,
      {
        method: "POST",
        headers: engineHeaders({
          "Content-Type": "application/json",
          "Content-Length": Buffer.byteLength(body),
        }),
      },
      () => {}
    );
    req.on("error", () => {});
    req.write(body);
    req.end();
  } catch (e) {}
}

function emitVisionStateToOverlay() {
  if (!visionWindow || visionWindow.isDestroyed()) return;
  try {
    const b = visionWindow.getBounds();
    visionWindow.webContents.send("vision-state", {
      active: visionActive,
      locked: visionLocked,
      x: b.x,
      y: b.y,
      width: b.width,
      height: b.height,
    });
  } catch (e) {}
}

function createVisionWindow() {
  const cursorPt = screen.getCursorScreenPoint();
  const initX = Math.round((cursorPt ? cursorPt.x : 640) - visionWidth / 2);
  const initY = Math.round((cursorPt ? cursorPt.y : 400) - visionHeight / 2);

  visionWindow = new BrowserWindow({
    width: visionWidth,
    height: visionHeight,
    x: initX,
    y: initY,
    frame: false,
    transparent: true,
    resizable: false,
    movable: false,
    minimizable: false,
    maximizable: false,
    closable: false,
    alwaysOnTop: true,
    skipTaskbar: true,
    focusable: true,
    hasShadow: false,
    type: "toolbar",
    hiddenInMissionControl: true,
    title: "KaonaSpeechVisionOverlay",
    show: false,
    webPreferences: appWebPreferences({ backgroundThrottling: false }),
  });

  visionWindow.setIgnoreMouseEvents(true);
  hideFromMissionControl(visionWindow);
  visionWindow.loadURL(getAppUrl("vision"));
}

function createDashboardWindow() {
  const isSilentStart =
    (process.argv.includes("--silent") ||
      process.argv.includes("--background") ||
      process.argv.includes("--hidden")) &&
    !pendingForceShowDashboard;
  dashboardWindow = new BrowserWindow({
    width: 1340,
    height: 860,
    minWidth: 1020,
    minHeight: 680,
    center: true,
    frame: false,
    backgroundColor: "#0c0c0e",
    title: "Kaona Flow",
    icon: path.join(__dirname, process.platform === "win32" ? "icon.ico" : "icon.png"),
    show: !isSilentStart,
    webPreferences: appWebPreferences(),
  });

  if (process.platform === "win32") {
    try {
      dashboardWindow.setAppDetails({
        appId: "com.kaona.speech",
        // Read by the Windows shell itself, which cannot look inside app.asar: the packed
        // build ships the icons in app.asar.unpacked (apps/desktop/scripts/pack-app.mjs).
        appIconPath: path.join(__dirname, "icon.ico").replace(`app.asar${path.sep}`, `app.asar.unpacked${path.sep}`),
        appIconIndex: 0,
        relaunchCommand: IS_WIN_PACKAGED
          ? `"${process.execPath}" --silent`
          : `wscript.exe "${path.join(ROOT_DIR, "Lancer Kaona Speech (Silencieux).vbs")}"`,
        relaunchDisplayName: "Kaona Flow",
      });
    } catch (e) {}
  }

  // macOS: the dashboard draws its own minimal buttons top right (.k-winbar--mac); never the
  // native traffic lights on the left, not even in full screen.
  if (IS_MAC) {
    try {
      dashboardWindow.setWindowButtonVisibility(false);
    } catch (e) {}
  }

  dashboardWindow.loadURL(getAppUrl("dashboard"));

  dashboardWindow.webContents.on("did-finish-load", () => {
    if (!isSilentStart || pendingForceShowDashboard) {
      pendingForceShowDashboard = false;
      bringDashboardToFront();
    }
  });

  dashboardWindow.on("close", (e) => {
    if (!isQuitting) {
      e.preventDefault();
      closeDashboard();
    }
  });

  // A minimize that did not come from our button (Cmd+M, the taskbar, Windows+Down).
  dashboardWindow.on("minimize", () => {
    if (canHideFromDock()) hideDashboardToBackground();
  });
}

const TRAY_I18N = {
  en: {
    tooltip: "Kaona Flow — AI Voice Dictation & Studio",
    openDashboard: "Open Kaona Flow",
    writeReply: "Write a Reply",
    togglePill: "Show / Hide Floating Pill",
    quit: "Quit Kaona Flow",
    replyWindowTitle: "Write a Reply — Kaona Flow",
  },
  fr: {
    tooltip: "Kaona Flow — Dictée & Studio Vocal IA",
    openDashboard: "Ouvrir Kaona Flow",
    writeReply: "Rédiger une réponse",
    togglePill: "Afficher / Masquer la Pilule flottante",
    quit: "Quitter Kaona Flow",
    replyWindowTitle: "Rédiger une réponse — Kaona Flow",
  },
  es: {
    tooltip: "Kaona Flow — Dictado y Estudio de Voz IA",
    openDashboard: "Abrir Kaona Flow",
    writeReply: "Redactar una respuesta",
    togglePill: "Mostrar / Ocultar píldora flotante",
    quit: "Salir de Kaona Flow",
    replyWindowTitle: "Redactar una respuesta — Kaona Flow",
  },
  de: {
    tooltip: "Kaona Flow — KI-Sprachdiktat & Studio",
    openDashboard: "Kaona Flow öffnen",
    writeReply: "Antwort verfassen",
    togglePill: "Schwebende Pille ein-/ausblenden",
    quit: "Kaona Flow beenden",
    replyWindowTitle: "Antwort verfassen — Kaona Flow",
  },
  it: {
    tooltip: "Kaona Flow — Dettatura e Studio Vocale IA",
    openDashboard: "Apri Kaona Flow",
    writeReply: "Scrivi una risposta",
    togglePill: "Mostra / Nascondi pillola mobile",
    quit: "Esci da Kaona Flow",
    replyWindowTitle: "Scrivi una risposta — Kaona Flow",
  },
  pt: {
    tooltip: "Kaona Flow — Ditado e Estúdio de Voz IA",
    openDashboard: "Abrir Kaona Flow",
    writeReply: "Redigir uma resposta",
    togglePill: "Mostrar / Ocultar pílula flutuante",
    quit: "Sair do Kaona Flow",
    replyWindowTitle: "Redigir uma resposta — Kaona Flow",
  },
  nl: {
    tooltip: "Kaona Flow — AI-spraakdictaat & Studio",
    openDashboard: "Kaona Flow openen",
    writeReply: "Antwoord schrijven",
    togglePill: "Zwevende pil tonen / verbergen",
    quit: "Kaona Flow afsluiten",
    replyWindowTitle: "Antwoord schrijven — Kaona Flow",
  },
  pl: {
    tooltip: "Kaona Flow — Dyktowanie głosowe AI",
    openDashboard: "Otwórz Kaona Flow",
    writeReply: "Napisz odpowiedź",
    togglePill: "Pokaż / Ukryj pływającą kapsułę",
    quit: "Zakończ Kaona Flow",
    replyWindowTitle: "Napisz odpowiedź — Kaona Flow",
  },
  tr: {
    tooltip: "Kaona Flow — Yapay Zekâ Sesli Dikte",
    openDashboard: "Kaona Flow'i Aç",
    writeReply: "Yanıt Yaz",
    togglePill: "Yüzen Kapsülü Göster / Gizle",
    quit: "Kaona Flow'ten Çık",
    replyWindowTitle: "Yanıt Yaz — Kaona Flow",
  },
  ru: {
    tooltip: "Kaona Flow — ИИ голосовой ввод и студия",
    openDashboard: "Открыть Kaona Flow",
    writeReply: "Написать ответ",
    togglePill: "Показать / Скрыть плавающую капсулу",
    quit: "Выйти из Kaona Flow",
    replyWindowTitle: "Написать ответ — Kaona Flow",
  },
  ja: {
    tooltip: "Kaona Flow — AI音声入力 & ボイススタジオ",
    openDashboard: "Kaona Flow を開く",
    writeReply: "返信を作成",
    togglePill: "フローティングピルを表示 / 非表示",
    quit: "Kaona Flow を終了",
    replyWindowTitle: "返信を作成 — Kaona Flow",
  },
  zh: {
    tooltip: "Kaona Flow — AI 语音听写与语音工作室",
    openDashboard: "打开 Kaona Flow",
    writeReply: "撰写回复",
    togglePill: "显示 / 隐藏悬浮胶囊",
    quit: "退出 Kaona Flow",
    replyWindowTitle: "撰写回复 — Kaona Flow",
  },
  ko: {
    tooltip: "Kaona Flow — AI 음성 받아쓰기 & 스튜디오",
    openDashboard: "Kaona Flow 열기",
    writeReply: "답장 작성",
    togglePill: "플로팅 캡슐 표시 / 숨기기",
    quit: "Kaona Flow 종료",
    replyWindowTitle: "답장 작성 — Kaona Flow",
  },
  ar: {
    tooltip: "Kaona Flow — الإملاء الصوتي بالذكاء الاصطناعي",
    openDashboard: "فتح Kaona Flow",
    writeReply: "كتابة رد",
    togglePill: "إظهار / إخفاء الكبسولة العائمة",
    quit: "إنهاء Kaona Flow",
    replyWindowTitle: "كتابة رد — Kaona Flow",
  },
  sv: {
    tooltip: "Kaona Flow — AI-röstinmatning & Studio",
    openDashboard: "Öppna Kaona Flow",
    writeReply: "Skriv ett svar",
    togglePill: "Visa / Dölj flytande kapsel",
    quit: "Avsluta Kaona Flow",
    replyWindowTitle: "Skriv ett svar — Kaona Flow",
  },
};

function detectHostSystemLanguage() {
  const fs = require("fs");
  const LCID_MAP = {
    1033: "en", 2057: "en", 1036: "fr", 2060: "fr", 3084: "fr", 4108: "fr",
    1034: "es", 2058: "es", 3082: "es", 1031: "de", 2055: "de", 1040: "it",
    1046: "pt", 2070: "pt", 1043: "nl", 1045: "pl", 1055: "tr", 1049: "ru",
    1053: "sv", 2077: "sv", 1041: "ja", 2052: "zh", 1028: "zh", 1042: "ko", 1025: "ar",
  };
  const normalize = (raw) => {
    if (!raw) return null;
    const s = String(raw).trim();
    if (/^\d+$/.test(s)) return LCID_MAP[Number(s)] || null;
    const code = s.toLowerCase().replace("_", "-").split("-")[0];
    return TRAY_I18N[code] ? code : null;
  };
  try {
    const installFile = process.platform === "win32"
      ? path.join(process.env.LOCALAPPDATA || path.join(app.getPath("home"), "AppData", "Local"), "KaonaSpeech", "install-language.txt")
      : IS_MAC
      ? path.join(app.getPath("home"), "Library", "Application Support", "KaonaSpeech", "install-language.txt")
      : path.join(app.getPath("home"), ".config", "kaona-speech", "install-language.txt");
    if (fs.existsSync(installFile)) {
      const m = normalize(fs.readFileSync(installFile, "utf8"));
      if (m) return m;
    }
  } catch (e) {}
  try {
    const prefs = typeof app.getPreferredSystemLanguages === "function" ? app.getPreferredSystemLanguages() : [];
    for (const loc of prefs || []) {
      const m = normalize(loc);
      if (m) return m;
    }
  } catch (e) {}
  try {
    const sysLoc = typeof app.getSystemLocale === "function" ? app.getSystemLocale() : app.getLocale();
    const m = normalize(sysLoc);
    if (m) return m;
  } catch (e) {}
  return "en";
}

let activeUiLanguage = detectHostSystemLanguage();
let activeDictationLanguage = "auto";

const TRAY_DICTATION_LANGS = [
  { code: "auto", label: "Auto (Multilingual)" },
  { code: "fr+en", label: "Français + English" },
  { code: "fr", label: "Français" },
  { code: "en", label: "English" },
  { code: "es", label: "Español" },
  { code: "de", label: "Deutsch" },
  { code: "it", label: "Italiano" },
  { code: "pt", label: "Português" },
  { code: "ja", label: "日本語" },
  { code: "zh", label: "中文" },
];

const TRAY_DICT_MENU_LABELS = {
  en: "Dictation Language",
  fr: "Langue de dictée",
  es: "Idioma de dictado",
  de: "Diktiersprache",
  it: "Lingua di dettatura",
  pt: "Idioma do ditado",
  nl: "Dicteertaal",
  pl: "Język dyktowania",
  tr: "Dikte Dili",
  ru: "Язык диктовки",
  ja: "音声入力の言語",
  zh: "听写语言",
  ko: "받아쓰기 언어",
  ar: "لغة الإملاء",
  sv: "Dikteringsspråk",
};

function syncDictationLanguageFromEngine() {
  const req = http.get(
    `http://127.0.0.1:${ENGINE_PORT}/api/settings`,
    { headers: engineHeaders() },
    (res) => {
      let raw = "";
      res.setEncoding("utf8");
      res.on("data", (c) => {
        if (raw.length < 32768) raw += c;
      });
      res.on("end", () => {
        if (res.statusCode !== 200) return;
        try {
          const parsed = JSON.parse(raw);
          const next = parsed && parsed.whisper_language ? String(parsed.whisper_language) : "auto";
          if (next !== activeDictationLanguage) {
            activeDictationLanguage = next;
            rebuildTrayMenu(activeUiLanguage);
          }
        } catch (e) {}
      });
    }
  );
  req.on("error", () => {});
  req.setTimeout(1200, () => req.destroy());
}

function setDictationLanguageFromTray(nextLang) {
  activeDictationLanguage = nextLang;
  rebuildTrayMenu(activeUiLanguage);
  const body = JSON.stringify({ whisper_language: nextLang });
  const req = http.request(
    `http://127.0.0.1:${ENGINE_PORT}/api/settings`,
    {
      method: "PUT",
      headers: engineHeaders({
        "Content-Type": "application/json",
        "Content-Length": Buffer.byteLength(body),
      }),
    },
    () => {}
  );
  req.on("error", () => {});
  req.write(body);
  req.end();
}

function rebuildTrayMenu(langCode) {
  if (!tray) return;
  const strings = TRAY_I18N[langCode] || TRAY_I18N.en;
  const dictMenuLabel = TRAY_DICT_MENU_LABELS[langCode] || TRAY_DICT_MENU_LABELS.en;
  tray.setToolTip(strings.tooltip);
  const contextMenu = Menu.buildFromTemplate([
    {
      label: strings.openDashboard,
      click: () => {
        bringDashboardToFront();
      },
    },
    {
      label: strings.writeReply,
      click: () => {
        openReplyPopupWindow();
      },
    },
    {
      label: dictMenuLabel,
      submenu: TRAY_DICTATION_LANGS.map((opt) => ({
        label: opt.label,
        type: "radio",
        checked: activeDictationLanguage === opt.code,
        click: () => setDictationLanguageFromTray(opt.code),
      })),
    },
    {
      label: strings.togglePill,
      click: () => {
        if (!pillWindow || pillWindow.isDestroyed()) return;
        if (pillWindow.isVisible()) pillWindow.hide();
        // macOS: an idle pill stays hidden (a ghost window in Mission Control otherwise); it shows
        // itself with the next dictation.
        else if (!IS_MAC || pillIsActiveOverlay) pillWindow.showInactive();
      },
    },
    { type: "separator" },
    {
      label: strings.quit,
      click: () => {
        isQuitting = true;
        app.quit();
      },
    },
  ]);
  tray.setContextMenu(contextMenu);
}

function setupTray() {
  try {
    activeUiLanguage = detectHostSystemLanguage();
    tray = new Tray(createTrayIcon());
    rebuildTrayMenu(activeUiLanguage);
    tray.on("click", () => {
      bringDashboardToFront();
    });
  } catch (err) {
    // Ignore tray icon fallback errors
  }
}

ipcMain.on("get-system-locale", (event) => {
  event.returnValue = detectHostSystemLanguage();
});

ipcMain.on("set-ui-language", (_event, lang) => {
  const code = typeof lang === "string" && TRAY_I18N[lang] ? lang : detectHostSystemLanguage();
  activeUiLanguage = code;
  rebuildTrayMenu(activeUiLanguage);
  if (replyWindow && !replyWindow.isDestroyed()) {
    const strings = TRAY_I18N[activeUiLanguage] || TRAY_I18N.en;
    replyWindow.setTitle(strings.replyWindowTitle);
  }
});

ipcMain.on("set-dictation-language", (_event, lang) => {
  if (typeof lang === "string" && lang.trim()) {
    activeDictationLanguage = lang.trim();
    rebuildTrayMenu(activeUiLanguage);
  }
});

ipcMain.on("pill-set-ignore-mouse", (_event, ignore) => {
  pillIgnoreMouse = Boolean(ignore);
  if (!pillIgnoreMouse && pillWindow && !pillWindow.isDestroyed()) {
    pillEffectiveIgnoreMouse = false;
    pillWindow.setFocusable(true);
    pillWindow.setIgnoreMouseEvents(false);
    syncPillWin32Clickable(false, false);
  } else {
    updatePillMouseInteractivity();
  }
});

ipcMain.on("pill-set-active-overlay", (_event, active) => {
  const wasActive = pillIsActiveOverlay;
  pillIsActiveOverlay = Boolean(active);
  if (pillIsActiveOverlay) {
    elevatePillToTopmost(!wasActive, true);
    updatePillMouseInteractivity();
  } else if (pillWindow && !pillWindow.isDestroyed() && !pillDragging) {
    pillEffectiveIgnoreMouse = true;
    pillWindow.setIgnoreMouseEvents(true, { forward: true });
    syncPillWin32Clickable(false, true);
    hideIdlePillOnMac();
  }
});

ipcMain.on("pill-set-hit-rects", (_event, rects) => {
  if (Array.isArray(rects)) {
    pillHitRects = rects;
  } else {
    pillHitRects = [];
  }
  updatePillMouseInteractivity();
});

ipcMain.on("pill-set-focusable", (_event, focusable) => {
  if (pillWindow && !pillWindow.isDestroyed()) {
    const canFocus = Boolean(focusable);
    pillFocusableKeyboard = canFocus;
    pillWindow.setFocusable(true);
    if (canFocus) {
      pillEffectiveIgnoreMouse = false;
      pillWindow.setIgnoreMouseEvents(false);
      pillWindow.focus();
    } else {
      elevatePillToTopmost(false);
      updatePillMouseInteractivity();
    }
    syncPillWin32Clickable(canFocus);
  }
});

ipcMain.on("pill-drag-start", () => {
  if (!pillWindow || pillWindow.isDestroyed()) return;
  pillDragging = true;
  userMovedPill = true;
  pillEffectiveIgnoreMouse = false;
  try {
    pillWindow.setFocusable(true);
    pillWindow.setIgnoreMouseEvents(false);
  } catch (e) {}

  if (!IS_POSIX) {
    const body = JSON.stringify({ action: "start" });
    const req = http.request(
      `http://127.0.0.1:${ENGINE_PORT}/api/pill/drag`,
      {
        method: "POST",
        headers: engineHeaders({
          "Content-Type": "application/json",
          "Content-Length": Buffer.byteLength(body),
        }),
      },
      () => {}
    );
    req.on("error", () => {});
    req.write(body);
    req.end();
  } else {
    if (macDragTimer) clearInterval(macDragTimer);
    const startPt = screen.getCursorScreenPoint();
    const startBounds = pillWindow.getBounds();
    macDragTimer = setInterval(() => {
      if (!pillDragging || !pillWindow || pillWindow.isDestroyed()) {
        clearInterval(macDragTimer);
        macDragTimer = null;
        return;
      }
      try {
        const curPt = screen.getCursorScreenPoint();
        const nx = Math.round(startBounds.x + (curPt.x - startPt.x));
        const ny = Math.round(startBounds.y + (curPt.y - startPt.y));
        pillWindow.setPosition(nx, ny);
      } catch (e) {}
    }, 14);
  }
});

ipcMain.on("pill-drag-end", (_event, payload) => {
  const save = payload && payload.save !== undefined ? Boolean(payload.save) : true;
  pillDragging = false;
  if (macDragTimer) {
    clearInterval(macDragTimer);
    macDragTimer = null;
  }
  if (!pillIsActiveOverlay) hideIdlePillOnMac();
  if (!IS_POSIX) {
    const body = JSON.stringify({ action: "stop", save });
    const req = http.request(
      `http://127.0.0.1:${ENGINE_PORT}/api/pill/drag`,
      {
        method: "POST",
        headers: engineHeaders({
          "Content-Type": "application/json",
          "Content-Length": Buffer.byteLength(body),
        }),
      },
      () => {}
    );
    req.on("error", () => {});
    req.write(body);
    req.end();
  } else if (save && pillWindow && !pillWindow.isDestroyed()) {
    try {
      const b = pillWindow.getBounds();
      const body = JSON.stringify({ x: Math.round(b.x), y: Math.round(b.y), save: true });
      const req = http.request(
        `http://127.0.0.1:${ENGINE_PORT}/api/pill/move`,
        {
          method: "POST",
          headers: engineHeaders({
            "Content-Type": "application/json",
            "Content-Length": Buffer.byteLength(body),
          }),
        },
        () => {}
      );
      req.on("error", () => {});
      req.write(body);
      req.end();
    } catch (e) {}
  }
  updatePillMouseInteractivity();
});

ipcMain.on("pill-set-anchor", (_event, anchor) => {
  if (typeof anchor === "string" && anchor) {
    pillScreenAnchor = anchor;
  }
  userMovedPill = false;
  if (IS_POSIX && pillWindow && !pillWindow.isDestroyed()) {
    pillWindow.setBounds(getIdealPillBounds(pillScreenAnchor), false);
  }
});

ipcMain.on("pill-set-capture-protection", (_event, hide) => {
  if (pillWindow && !pillWindow.isDestroyed()) {
    try {
      pillWindow.setContentProtection(Boolean(hide));
    } catch (e) {}
  }
});

function openReplyPopupWindow(data) {
  let targetDisplay = screen.getPrimaryDisplay();
  try {
    const cursorPt = screen.getCursorScreenPoint();
    if (cursorPt) {
      targetDisplay = screen.getDisplayNearestPoint(cursorPt) || targetDisplay;
    }
  } catch (e) {}
  const wa = targetDisplay.workArea;
  const winW = 620;
  const winH = 550;
  const initX = Math.round(wa.x + (wa.width - winW) / 2);
  const initY = Math.round(wa.y + (wa.height - winH) / 2);

  if (!replyWindow || replyWindow.isDestroyed()) {
    replyWindow = new BrowserWindow({
      width: winW,
      height: winH,
      minWidth: 460,
      minHeight: 400,
      x: initX,
      y: initY,
      frame: false,
      transparent: false,
      backgroundColor: "#0e1017",
      resizable: true,
      movable: true,
      minimizable: true,
      maximizable: false,
      closable: true,
      alwaysOnTop: true,
      skipTaskbar: false,
      title: (TRAY_I18N[activeUiLanguage] || TRAY_I18N.en).replyWindowTitle,
      icon: path.join(__dirname, process.platform === "win32" ? "icon.ico" : "icon.png"),
      show: false,
      webPreferences: appWebPreferences(),
    });

    if (IS_MAC) {
      try {
        replyWindow.setWindowButtonVisibility(false);
      } catch (e) {}
    }
    replyWindow.loadURL(getAppUrl("reply"));

    replyWindow.webContents.on("did-finish-load", () => {
      if (replyWindow && !replyWindow.isDestroyed()) {
        if (data) {
          replyWindow.webContents.send("reply-popup-data", data);
        }
        replyWindow.show();
        replyWindow.focus();
      }
    });

    replyWindow.on("closed", () => {
      replyWindow = null;
    });
  } else {
    if (data) {
      replyWindow.webContents.send("reply-popup-data", data);
    }
    if (!replyWindow.isVisible()) {
      replyWindow.setPosition(initX, initY);
    }
    if (replyWindow.isMinimized()) {
      replyWindow.restore();
    }
    replyWindow.show();
    replyWindow.focus();
  }
}

ipcMain.on("open-reply-window", (_event, data) => {
  openReplyPopupWindow(data);
});

ipcMain.on("close-reply-window", () => {
  if (replyWindow && !replyWindow.isDestroyed()) {
    replyWindow.hide();
  }
});

ipcMain.on("pill-move-by", (_event, { dx, dy, fromEngine, x, y, reset, anchor }) => {
  if (pillWindow && !pillWindow.isDestroyed()) {
    if (typeof anchor === "string" && anchor) {
      pillScreenAnchor = anchor;
    }
    if (reset) {
      userMovedPill = false;
      if (IS_POSIX) {
        pillWindow.setBounds(getIdealPillBounds(pillScreenAnchor), false);
      }
      return;
    }
    if (fromEngine) {
      // Python already positioned the physical HWND via SetWindowPos; never snap back to getIdealPillBounds()!
      return;
    }
    userMovedPill = true;
    const [cx, cy] = pillWindow.getPosition();
    const nx = Math.round(cx + (Number(dx) || 0));
    const ny = Math.round(cy + (Number(dy) || 0));
    pillWindow.setPosition(nx, ny);
    if (!IS_POSIX) {
      let physX = nx;
      let physY = ny;
      try {
        if (typeof screen.dipToScreenRect === "function") {
          const physRect = screen.dipToScreenRect(pillWindow, pillWindow.getBounds());
          physX = Math.round(physRect.x);
          physY = Math.round(physRect.y);
        }
      } catch (e) {}
      const body = JSON.stringify({ x: physX, y: physY, dragging: true });
      const req = http.request(
        `http://127.0.0.1:${ENGINE_PORT}/api/pill/move`,
        {
          method: "POST",
          headers: engineHeaders({
            "Content-Type": "application/json",
            "Content-Length": Buffer.byteLength(body),
          }),
        },
        () => {}
      );
      req.on("error", () => {});
      req.write(body);
      req.end();
    }
  }
});

ipcMain.on("open-dashboard", () => {
  bringDashboardToFront();
});

ipcMain.on("dashboard-minimize", () => {
  minimizeDashboard();
});

ipcMain.on("dashboard-maximize", () => {
  if (dashboardWindow && !dashboardWindow.isDestroyed()) {
    if (dashboardWindow.isMaximized()) dashboardWindow.unmaximize();
    else dashboardWindow.maximize();
  }
});

ipcMain.on("dashboard-close", () => {
  closeDashboard();
});

// Settings > Startup & System Tray. trayAvailable: without it the Dock / taskbar option does nothing.
ipcMain.handle("kaona-flow:window-prefs-get", () => ({ ...windowPrefs.get(), trayAvailable: Boolean(tray) }));
ipcMain.handle("kaona-flow:window-prefs-set", (event, patch) => {
  if (!dashboardWindow || dashboardWindow.isDestroyed() || event.sender !== dashboardWindow.webContents) {
    return { ...windowPrefs.get(), trayAvailable: Boolean(tray) };
  }
  const saved = windowPrefs.set(patch);
  if (!saved.hideFromDockWhenMinimized) restoreDockIcon();
  return { ...saved, trayAvailable: Boolean(tray) };
});

ipcMain.on("quit-app", () => {
  isQuitting = true;
  app.quit();
});

ipcMain.on("open-external", (_event, url) => {
  if (typeof url === "string" && (url.startsWith("https://") || url.startsWith("http://"))) {
    shell.openExternal(url);
  } else if (IS_MAC && typeof url === "string" && url.startsWith("x-apple.systempreferences:com.apple.preference.security?Privacy_")) {
    // The Privacy panes of System Settings (MacPermissionsCard), nothing else.
    shell.openExternal(url);
  }
});

ipcMain.on("vision-set-active", (_event, active) => {
  const nextActive = Boolean(active);
  visionActive = nextActive;
  if (!visionWindow || visionWindow.isDestroyed()) return;
  if (visionActive) {
    visionLocked = false;
    try {
      const pt = screen.getCursorScreenPoint();
      const nx = Math.round(pt.x - visionWidth / 2);
      const ny = Math.round(pt.y - visionHeight / 2);
      visionWindow.setBounds({ x: nx, y: ny, width: visionWidth, height: visionHeight }, false);
      visionWindow.setIgnoreMouseEvents(false);
      visionWindow.showInactive();
      visionWindow.setAlwaysOnTop(true, "screen-saver", 2);
      visionWindow.moveTop();
      syncVisionBoundsToEngine(true);
      emitVisionStateToOverlay();
    } catch (e) {}
  } else {
    visionLocked = false;
    try {
      visionWindow.setIgnoreMouseEvents(true);
      visionWindow.hide();
      emitVisionStateToOverlay();
    } catch (e) {}
  }
});

ipcMain.on("vision-resize-by", (_event, { dw, dh }) => {
  if (!visionWindow || visionWindow.isDestroyed() || !visionActive) return;
  try {
    const curBounds = visionWindow.getBounds();
    const disp = screen.getDisplayMatching(curBounds) || screen.getPrimaryDisplay();
    const maxW = Math.round((disp ? disp.bounds.width : 1920) * 0.92);
    const maxH = Math.round((disp ? disp.bounds.height : 1080) * 0.92);
    visionWidth = Math.max(160, Math.min(maxW, Math.round(visionWidth + (Number(dw) || 0))));
    visionHeight = Math.max(100, Math.min(maxH, Math.round(visionHeight + (Number(dh) || 0))));

    const centerPt = visionLocked
      ? { x: curBounds.x + curBounds.width / 2, y: curBounds.y + curBounds.height / 2 }
      : screen.getCursorScreenPoint();
    const nx = Math.round(centerPt.x - visionWidth / 2);
    const ny = Math.round(centerPt.y - visionHeight / 2);
    visionWindow.setBounds({ x: nx, y: ny, width: visionWidth, height: visionHeight }, false);
    syncVisionBoundsToEngine(true);
    emitVisionStateToOverlay();
  } catch (e) {}
});

ipcMain.on("vision-toggle-lock", () => {
  if (!visionWindow || visionWindow.isDestroyed() || !visionActive) return;
  visionLocked = !visionLocked;
  try {
    // When locked in place, make the rectangle click-through so the user can interact with the underlying app if needed
    visionWindow.setIgnoreMouseEvents(visionLocked);
    syncVisionBoundsToEngine(true);
    emitVisionStateToOverlay();
  } catch (e) {}
});

// macOS: clicking the app in the Dock, Finder or Spotlight brings the dashboard back
// (it only hides when closed, like on Windows).
app.on("activate", () => {
  if (dashboardWindow && !dashboardWindow.isDestroyed()) bringDashboardToFront();
});

// The dashboard's « Vérifier les mises à jour » on macOS (mac-updater.cjs); null elsewhere.
let macUpdateNow = null;
ipcMain.handle("mac-check-update", async () => (macUpdateNow ? macUpdateNow() : "unsupported"));

// The renderer learns at preload time whether this is the Microsoft Store build (no flash of
// the kaona-api update controls).
ipcMain.on("kaona-flow:platform-info-sync", (e) => {
  e.returnValue = { windowsStore: IS_WINDOWS_STORE };
});

// Engine setup card: "needs-consent" until the user starts the first install.
function engineSetupState() {
  if (!isPackagedEngineHost()) return "ready";
  if (engineInstalling || winEngineInstalling || linuxEngineInstalling) return "installing";
  if (engineNeedsConsent()) return "needs-consent";
  const fs = require("fs");
  if (fs.existsSync(ENGINE_PYTHON) && fs.existsSync(path.join(ENGINE_ROOT, "engine-build.txt"))) return "ready";
  if (macEngineFailedAt || winEngineFailedAt || linuxEngineFailedAt) return "failed";
  return "installing";
}
ipcMain.handle("engine-setup-state", async () => engineSetupState());
ipcMain.handle("engine-setup-start", async () => {
  if (!isPackagedEngineHost()) return "ready";
  const fs = require("fs");
  fs.mkdirSync(ENGINE_ROOT, { recursive: true });
  fs.writeFileSync(ENGINE_CONSENT_FILE, new Date().toISOString());
  macEngineFailedAt = 0;
  winEngineFailedAt = 0;
  linuxEngineFailedAt = 0;
  ensurePythonEngine();
  return engineSetupState();
});

// The Windows installer writes this file instead of killing the app:
// the app quits cleanly, which also stops its engine. A request left from before this start
// is ignored.
function watchInstallerQuitRequest() {
  // The Store installs and removes the package itself: no NSIS setup ever writes this file.
  if (process.platform !== "win32" || IS_WINDOWS_STORE) return;
  const fs = require("fs");
  const dir = path.join(process.env.LOCALAPPDATA || path.join(app.getPath("home"), "AppData", "Local"), "KaonaSpeech");
  const file = path.join(dir, "quit-request");
  try {
    fs.mkdirSync(dir, { recursive: true });
    fs.rmSync(file, { force: true });
  } catch (_) {}
  const check = () => {
    if (isQuitting || !fs.existsSync(file)) return;
    try {
      fs.rmSync(file, { force: true });
    } catch (_) {}
    isQuitting = true;
    app.quit();
  };
  try {
    fs.watch(dir, { persistent: false }, (_ev, name) => {
      if (!name || String(name) === "quit-request") check();
    });
  } catch (_) {}
  // fs.watch can miss events on some file systems: a slow check as well.
  setInterval(check, 3000).unref();
}

app.whenReady().then(async () => {
  installEngineTokenHeader();
  watchInstallerQuitRequest();
  if (IS_MAC) {
    await prepareMacEngine();
  } else if (IS_LINUX_PACKAGED) {
    await prepareLinuxEngine();
  }
  // Open UI windows immediately (< 300ms) instead of blocking behind Python engine cold-boot!
  createPillWindow();
  createVisionWindow();
  createDashboardWindow();
  setupTray();
  // Started in the background (login item with --silent) and "Masquer du Dock quand réduit": no Dock
  // icon until the window is opened from the menu bar.
  if (IS_MAC && canHideFromDock() && dashboardWindow && !dashboardWindow.isVisible() && app.dock) {
    try {
      app.dock.hide();
      dockHiddenByUs = true;
    } catch (e) {}
  }

  // Start / verify Python engine in parallel; Dashboard & Pill auto-connect as soon as /ws is up.
  ensurePythonEngine();
  // macOS: updates from kaona-api (mac-updater.cjs); the engine stops before the relaunch.
  macUpdateNow = require("./mac-updater.cjs").start({
    appKey: "speech",
    appName: "Kaona Speech",
    displayName: "Kaona Flow",
    version: app.getVersion(),
    // Le réglage vient du moteur. Sans réponse, on renvoie « inconnu » (exception)
    // et la vérification est reportée.
    isStrictLocal: async () => {
      const res = await fetch(`http://127.0.0.1:${ENGINE_PORT}/api/settings`, {
        headers: engineHeaders(),
        signal: AbortSignal.timeout(4000),
      });
      if (!res.ok) throw new Error(`réglages indisponibles (${res.status})`);
      return Boolean((await res.json()).strict_local_only);
    },
    beforeRelaunch: async () => {
      isQuitting = true;
      try {
        if (pythonProc) pythonProc.kill();
      } catch (e) {}
    },
    // The small "update available" icon next to Minimize (Dashboard.tsx).
    onAvailable: (info) => {
      if (dashboardWindow && !dashboardWindow.isDestroyed()) {
        dashboardWindow.webContents.send("kaona-flow:update-available", { version: String((info && info.version) || "").slice(0, 32) });
      }
    },
  });

  // Kaona Clipboard (fiche 02): LAN transfer + share links, from Kaona Capture's module.
  // The LAN hub stays off until the user turns it on in the Clipboard tab.
  try {
    const electron = require("electron");
    clipboardHub = require("./clipboard-hub.cjs").createClipboardHub({
      app,
      ipcMain,
      dialog: electron.dialog,
      clipboard: electron.clipboard,
      nativeImage,
      ClipboardItem: electron.ClipboardItem,
      safeStorage: electron.safeStorage,
      getParentWindow: () =>
        dashboardWindow && !dashboardWindow.isDestroyed() && dashboardWindow.isVisible() ? dashboardWindow : undefined,
      getUiLanguage: () => activeUiLanguage,
      fetchEngineSettings: async () => {
        const res = await fetch(`http://127.0.0.1:${ENGINE_PORT}/api/settings`, {
          headers: engineHeaders(),
          signal: AbortSignal.timeout(4000),
        });
        if (!res.ok) throw new Error(`settings unavailable (${res.status})`);
        return res.json();
      },
      // The relay's token, which the engine asks kaona-api for with its Kaona ID session.
      // 10 s at most (the engine gives kaona-api 8 s): a share waits for it before the local link.
      requestEngineRelayToken: () =>
        fetch(`http://127.0.0.1:${ENGINE_PORT}/api/kaona-id/relay-token`, {
          method: "POST",
          headers: engineHeaders(),
          signal: AbortSignal.timeout(10000),
        }),
      broadcast: (channel, payload) => {
        if (dashboardWindow && !dashboardWindow.isDestroyed()) dashboardWindow.webContents.send(channel, payload);
      },
    });
    clipboardHub.init().catch((err) => console.warn("[Kaona Clipboard] init failed:", err && err.message));
  } catch (err) {
    console.warn("[Kaona Clipboard] unavailable:", err && err.message);
  }

  const handleDisplayChange = () => {
    userMovedPill = false;
    if (pillWindow && !pillWindow.isDestroyed()) {
      try {
        pillWindow.setBounds(getIdealPillBounds(), false);
        elevatePillToTopmost(true);
      } catch (e) {}
    }
  };
  screen.on("display-metrics-changed", handleDisplayChange);
  screen.on("display-added", handleDisplayChange);
  screen.on("display-removed", handleDisplayChange);

  setInterval(() => {
    if (!isQuitting) {
      ensurePythonEngine();
    }
  }, 4000);
  // 50 Hz DIP hit-testing loop so Electron's internal ignoreMouseEvents flag matches [data-pill-hit]
  // rects (both Pill + Live Bubble + Popups) on any HiDPI scale factor without blocking clicks or drags
  setInterval(() => {
    if (!isQuitting) {
      updatePillMouseInteractivity();
    }
  }, 20);
  // Keep pill above borderless fullscreen windows (Antigravity, games, etc.) whenever active
  setInterval(() => {
    if (!isQuitting && pillIsActiveOverlay && !pillDragging) {
      elevatePillToTopmost(false);
    }
  }, 1500);
  // 60 FPS mouse tracking for the Vision-Aware selection rectangle (`Alt+!`) when active & unlocked
  setInterval(() => {
    if (!isQuitting && visionActive && !visionLocked && visionWindow && !visionWindow.isDestroyed()) {
      try {
        const pt = screen.getCursorScreenPoint();
        const nx = Math.round(pt.x - visionWidth / 2);
        const ny = Math.round(pt.y - visionHeight / 2);
        const cur = visionWindow.getBounds();
        if (cur.x !== nx || cur.y !== ny || cur.width !== visionWidth || cur.height !== visionHeight) {
          visionWindow.setBounds({ x: nx, y: ny, width: visionWidth, height: visionHeight }, false);
          syncVisionBoundsToEngine(false);
        }
      } catch (e) {}
    }
  }, 16);
});

app.on("before-quit", () => {
  isQuitting = true;
  try {
    if (clipboardHub) clipboardHub.stop();
  } catch (e) {}
  // The pill and the Vision overlay are `closable: false`: on macOS that cancels the whole
  // quit (the engine already stopped, the app left alive without it). Destroy them first.
  for (const w of [pillWindow, visionWindow]) {
    try {
      if (w && !w.isDestroyed()) w.destroy();
    } catch (e) {}
  }
  if (pythonProc) {
    try {
      pythonProc.kill();
    } catch (e) {}
    pythonProc = null;
  }
});
