'use strict';

// Paths received from a peer. Every relative name in an offer goes through
// safeRelPath, the single gate shared by the receiver and, for symmetry, the sender. Derived from
// zip.cjs safeRelative, but stricter: "\" is refused instead of being read as a separator, and
// every rule below applies on every platform, so an offer valid here is valid on Windows, macOS,
// Linux, iOS and Android alike. The hostile cases live in tests/fixtures/lan-hostile-paths.json,
// shared with the future Swift and Kotlin implementations.

const fs = require('fs');
const path = require('path');

const LIMITS = Object.freeze({ maxPathChars: 1024, maxDepth: 32, maxSegmentBytes: 255 });
// Characters that change how a name reads without being seen: C0 and C1
// controls, DEL, the Arabic letter mark, zero-width space / non-joiner / joiner, LRM and RLM, the
// bidi embeddings and overrides (U+202A-202E: "facture" + RLO + "fdp.exe" is shown as
// "factureexe.pdf"), word joiner and invisible operators, the bidi isolates (U+2066-2069), the
// byte order mark, and the line / paragraph separators. Same list for names and for display.
// Cost: names with ZWNJ / ZWJ (Persian, some Indic scripts, emoji sequences) are not sent.
const INVISIBLE = '\\u0000-\\u001F\\u007F-\\u009F\\u061C\\u200B-\\u200F\\u202A-\\u202E\\u2060-\\u2069\\uFEFF\\u2028\\u2029';
// Windows-forbidden characters, ":" (NTFS alternate streams, drive letters), and the above.
const BAD_CHARS = new RegExp(`[<>:"|?*\\\\${INVISIBLE}]`);
const DISPLAY_UNSAFE = new RegExp(`[${INVISIBLE}]`, 'g');
const RESERVED = /^(con|prn|aux|nul|conin\$|conout\$|com[0-9¹²³]|lpt[0-9¹²³])(\..*)?$/i;
const PART_SUFFIX = '.kaona-part';

/**
 * The normalized relative path ("a/b.txt", NFC, "/" separators), or null when `rel` is unsafe:
 * absolute, drive letter, UNC, "..", ".", empty segment, "\", ":", control, bidi or invisible
 * characters (refused, never stripped: stripping would alias two names), Windows-reserved names,
 * trailing dot or space, too long, too deep.
 */
function safeRelPath(rel) {
  if (typeof rel !== 'string' || rel.length === 0 || rel.length > LIMITS.maxPathChars) return null;
  const n = rel.normalize('NFC');
  if (n.length > LIMITS.maxPathChars || n.startsWith('/')) return null;
  const segments = n.split('/');
  if (segments.length > LIMITS.maxDepth) return null;
  for (const s of segments) {
    if (s === '' || s === '.' || s === '..') return null;
    if (BAD_CHARS.test(s) || RESERVED.test(s) || /[. ]$/.test(s)) return null;
    if (Buffer.byteLength(s, 'utf8') > LIMITS.maxSegmentBytes) return null;
    if (s.toLowerCase().endsWith(PART_SUFFIX)) return null;
  }
  return segments.join('/');
}

/** Key under which two names collide on a case-insensitive, normalization-insensitive disk. */
const collisionKey = (rel) => rel.normalize('NFC').toLowerCase().normalize('NFC');

/**
 * Display-safe text: the controls, bidi and invisible characters refused in names
 * (INVISIBLE above) become U+FFFD, length is capped. Rendered as text by the caller, never as HTML.
 */
function displaySafe(s, max = 120) {
  const clean = String(s == null ? '' : s).replace(DISPLAY_UNSAFE, '\uFFFD');
  return clean.length > max ? `${clean.slice(0, max - 1)}…` : clean;
}

/** "name (2).ext", "name (3).ext"… for `base`; dotfiles keep their leading dot. */
function numberedName(base, n) {
  if (n < 2) return base;
  const dot = base.lastIndexOf('.');
  if (dot > 0) return `${base.slice(0, dot)} (${n})${base.slice(dot)}`;
  return `${base} (${n})`;
}

/** True when `child` is `root` or inside it (both already resolved). Case-folded on Windows/macOS. */
function isInside(root, child) {
  const fold = process.platform === 'linux' ? (s) => s : (s) => s.toLowerCase();
  const r = fold(root);
  const c = fold(child);
  return c === r || c.startsWith(r.endsWith(path.sep) ? r : r + path.sep);
}

class PathError extends Error {
  constructor(code) {
    super(code);
    this.code = code;
  }
}

/**
 * Creates `relDir` ("a/b") under `realRoot` one segment at a time: every segment that
 * already exists must be a real directory (not a link or junction), and the real path of each
 * level must stay inside the real root. Returns the real path of the deepest folder.
 */
function ensureDirUnder(realRoot, relDir) {
  let cur = realRoot;
  if (!relDir) return cur;
  for (const seg of relDir.split('/')) {
    const next = path.join(cur, seg);
    try {
      fs.mkdirSync(next);
    } catch (err) {
      if (err.code !== 'EEXIST') throw err;
    }
    const st = fs.lstatSync(next);
    if (st.isSymbolicLink() || !st.isDirectory()) throw new PathError('unsafe-dir');
    const real = fs.realpathSync.native(next);
    if (!isInside(realRoot, real) || real === realRoot) throw new PathError('unsafe-dir');
    cur = real;
  }
  return cur;
}

module.exports = { safeRelPath, collisionKey, displaySafe, numberedName, isInside, ensureDirUnder, PathError, LIMITS, PART_SUFFIX };
