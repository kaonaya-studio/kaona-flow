// Environment of the uv commands that install the engine (Python + locked wheels), on every OS.
//
// uv ran with the whole user environment. `--no-config` ignores
// uv.toml, but uv still read UV_INDEX_URL, UV_EXTRA_INDEX_URL, UV_PYTHON_INSTALL_MIRROR,
// SSL_CERT_FILE… set by any program of the account. `--require-hashes` protects the wheels, not
// the Python that `uv python install` downloads. So uv now gets an allow-list: what it needs to
// run (home, PATH, temp, locale, Windows system folders) and the network proxies, nothing else;
// UV_NO_CONFIG=1 covers `uv python install` and `uv venv`, which have no --no-config of ours.
"use strict";

const ALLOWED = new Set(
  [
    "HOME", "PATH", "LANG", "LANGUAGE", "LC_ALL", "LC_CTYPE", "TMPDIR", "TMP", "TEMP",
    "USER", "LOGNAME", "SHELL",
    "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY",
    // Windows: uv and Python need these to find the system, the profile and the temp folder.
    "SYSTEMROOT", "WINDIR", "SYSTEMDRIVE", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "PROGRAMDATA",
    "COMSPEC", "PATHEXT", "HOMEDRIVE", "HOMEPATH", "USERNAME", "NUMBER_OF_PROCESSORS",
    "PROCESSOR_ARCHITECTURE",
  ].map((k) => k.toUpperCase())
);

function isAllowed(name) {
  const key = String(name).toUpperCase();
  return ALLOWED.has(key) || key.startsWith("XDG_");
}

/** The allowed part of `source` (process.env by default) plus `extra` (the UV_PYTHON_* we set). */
function uvSafeEnv(extra = {}, source = process.env) {
  const env = {};
  for (const [name, value] of Object.entries(source || {})) {
    if (value !== undefined && isAllowed(name)) env[name] = value;
  }
  return { ...env, UV_NO_CONFIG: "1", ...extra };
}

module.exports = { uvSafeEnv, isAllowed };
