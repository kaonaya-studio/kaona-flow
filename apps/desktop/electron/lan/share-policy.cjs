'use strict';

// What a share link may carry, checked on the device that sends it and the one that receives it.
// A port of the share service's own rules (share-worker/src/sniff.ts), so a file refused there is
// refused here too, whichever way it travels: programs, scripts, web pages, disk images and the
// other files a double-click runs. scripts/check-share-policy.mjs compares the two lists.
// The check reads the start of the file (its real type), the name, because a script has no magic
// bytes, and the names inside a zip archive.

const fs = require('fs');

/** Bytes read from the start of a file for the check (a disk image marks itself at 32 KiB). */
const SNIFF_BYTES = 40 * 1024;
const TEXT_BYTES = 4096;

const BLOCKED_EXTENSIONS = new Set([
  // Programs and installers
  'exe', 'com', 'scr', 'pif', 'msi', 'msix', 'msp', 'appx', 'appxbundle', 'dll', 'sys', 'cpl',
  'jar', 'apk', 'aab', 'ipa', 'app', 'pkg', 'deb', 'rpm', 'dmg', 'run', 'bin', 'elf', 'so', 'dylib',
  'application', 'appref-ms', 'xbap', 'jnlp', 'gadget', 'vsix', 'xpi', 'crx', 'diagcab', 'cab',
  // Disk images, mounted and opened by a double-click
  'iso', 'img', 'vhd', 'vhdx', 'udf',
  // Scripts, shortcuts and consoles
  'bat', 'cmd', 'ps1', 'psm1', 'psd1', 'ps1xml', 'ps2xml', 'psc1', 'psc2', 'vbs', 'vbe', 'js', 'jse', 'mjs',
  'cjs', 'wsf', 'wsh', 'wsc', 'sct', 'hta', 'msh', 'msh1', 'msh2', 'mshxml', 'msh1xml', 'msh2xml', 'msc',
  'sh', 'bash', 'zsh', 'command', 'py', 'pyw', 'pl', 'rb', 'php', 'lnk', 'url', 'reg', 'inf', 'scf',
  'library-ms', 'search-ms', 'searchconnector-ms', 'settingcontent-ms', 'website',
  'applescript', 'scpt', 'workflow', 'action',
  // Help files, notebooks and documents with macros
  'chm', 'one', 'onepkg', 'xll', 'xlam', 'ppam', 'docm', 'dotm', 'xlsm', 'xltm', 'pptm', 'potm', 'ppsm', 'sldm',
  // Web pages and documents that run code in a browser
  'html', 'htm', 'xhtml', 'xht', 'shtml', 'mht', 'mhtml', 'svg', 'svgz', 'xml', 'xsl', 'xslt', 'swf',
]);

// Inside a zip: what Windows runs or mounts from the opened archive.
const BLOCKED_IN_ZIP = new Set([
  'exe', 'com', 'scr', 'pif', 'msi', 'msix', 'msp', 'appx', 'appxbundle', 'cpl', 'jar',
  'application', 'appref-ms', 'jnlp', 'cab', 'iso', 'img', 'vhd', 'vhdx',
  'bat', 'cmd', 'ps1', 'psm1', 'vbs', 'vbe', 'js', 'jse', 'wsf', 'wsh', 'wsc', 'sct', 'hta', 'msc',
  'lnk', 'url', 'reg', 'inf', 'scf', 'library-ms', 'search-ms', 'settingcontent-ms', 'website',
  'chm', 'one', 'xll', 'docm', 'xlsm', 'pptm',
]);

// Old Office files share their container with installers: kept under these names only.
const OFFICE_CONTAINER = new Set(['doc', 'dot', 'xls', 'xlt', 'ppt', 'pot', 'pps', 'msg', 'pub', 'vsd', 'mpp', 'wps']);

/** The service's name cleaning, applied to the names inside an archive before they are checked. */
function cleanFileName(raw) {
  let name = String(raw == null ? '' : raw)
    .toWellFormed()
    .normalize('NFC')
    .replace(/[\u0000-\u001f\u007f-\u009f"\\/:*?<>|]/g, '_')
    .replace(/\p{Cf}/gu, '')
    .trim()
    .replace(/[. ]+$/, '');
  const chars = Array.from(name);
  if (chars.length > 150) {
    const dot = name.lastIndexOf('.');
    const ext = dot > 0 && name.length - dot <= 12 ? Array.from(name.slice(dot)) : [];
    name = chars.slice(0, 150 - ext.length).join('') + ext.join('');
  }
  return name || 'fichier';
}

const extensionsOf = (name) =>
  String(name || '')
    .toLowerCase()
    .split(/[\\/]/)
    .pop()
    .split('.')
    .slice(1)
    .map((p) => p.trim());

/** True when any extension of the name (".tar.gz" counts both) is on the refused list. */
const extensionBlocked = (name) => extensionsOf(name).some((p) => BLOCKED_EXTENSIONS.has(p));
const zipEntryBlocked = (name) => extensionsOf(name).some((p) => BLOCKED_IN_ZIP.has(p));

function startsWith(bytes, magic, offset = 0) {
  const m = typeof magic === 'string' ? Array.from(magic, (c) => c.charCodeAt(0)) : magic;
  if (bytes.length < offset + m.length) return false;
  return m.every((b, i) => bytes[offset + i] === b);
}

const MAGIC = [
  ['windows-program', [0x4d, 0x5a]],
  ['linux-program', [0x7f, 0x45, 0x4c, 0x46]],
  ['mac-program', [0xfe, 0xed, 0xfa, 0xce]],
  ['mac-program', [0xfe, 0xed, 0xfa, 0xcf]],
  ['mac-program', [0xce, 0xfa, 0xed, 0xfe]],
  ['mac-program', [0xcf, 0xfa, 0xed, 0xfe]],
  ['mac-program', [0xca, 0xfe, 0xba, 0xbe]],
  ['shortcut', [0x4c, 0x00, 0x00, 0x00, 0x01, 0x14, 0x02, 0x00]],
  ['webassembly', [0x00, 0x61, 0x73, 0x6d]],
  ['android-program', [0x64, 0x65, 0x78, 0x0a]],
  ['flash', [0x46, 0x57, 0x53]],
  ['flash', [0x43, 0x57, 0x53]],
  ['flash', [0x5a, 0x57, 0x53]],
  ['help-file', 'ITSF'],
  ['cabinet', 'MSCF'],
  ['onenote', [0xe4, 0x52, 0x5c, 0x7b, 0x8c, 0xd8, 0xa7, 0x4d]],
  ['disk-image', 'vhdxfile'],
  ['disk-image', 'conectix'],
  ['disk-image', 'EFI PART', 512],
  ['disk-image', 'CD001', 0x8001],
  ['disk-image', 'CD001', 0x8801],
  ['disk-image', 'CD001', 0x9001],
  ['disk-image', 'BEA01', 0x8001],
  ['disk-image', 'NSR02', 0x8801],
  ['disk-image', 'NSR03', 0x8801],
];
const CONTAINER = [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1];

const MARKUP_START = /^<(!doctype|html|head|body|script|svg|iframe|object|embed|\?xml|\?php|xsl|math|meta|link|style|title|frameset|base|form|a\s|img|div|p\s|p>|!--)/;
const MARKUP_ANYWHERE = /<(script|svg|html|iframe)[\s>/]/;

function utf16Without(bytes) {
  const n = Math.min(bytes.length, 1024) & ~1;
  if (n < 16) return null;
  let evenZero = 0;
  let oddZero = 0;
  for (let i = 0; i < n; i += 2) {
    if (bytes[i] === 0) evenZero++;
    if (bytes[i + 1] === 0) oddZero++;
  }
  const pairs = n / 2;
  if (oddZero >= pairs * 0.9 && evenZero <= pairs * 0.1) return 'utf-16le';
  if (evenZero >= pairs * 0.9 && oddZero <= pairs * 0.1) return 'utf-16be';
  return null;
}

function decodeText(bytes) {
  if (startsWith(bytes, [0xff, 0xfe])) return new TextDecoder('utf-16le').decode(bytes.subarray(2));
  if (startsWith(bytes, [0xfe, 0xff])) return new TextDecoder('utf-16be').decode(bytes.subarray(2));
  const body = startsWith(bytes, [0xef, 0xbb, 0xbf]) ? bytes.subarray(3) : bytes;
  if (body.subarray(0, 1024).includes(0)) {
    const wide = utf16Without(body);
    return wide ? new TextDecoder(wide).decode(body) : null;
  }
  return new TextDecoder('utf-8').decode(body);
}

/** The reason the start of a file is refused, or null when it may be shared. */
function sniffBlocked(head, name = '') {
  for (const [reason, magic, offset] of MAGIC) if (startsWith(head, magic, offset || 0)) return reason;
  if (startsWith(head, CONTAINER)) {
    const ext = extensionsOf(name).pop() || '';
    if (!OFFICE_CONTAINER.has(ext)) return 'installer';
  }
  const text = decodeText(head.subarray(0, TEXT_BYTES));
  if (text === null) return null;
  const start = text.replace(/^[\s\u0000﻿]+/, '').toLowerCase();
  if (start.startsWith('#!')) return 'script';
  if (MARKUP_START.test(start)) return 'web-page';
  if (MARKUP_ANYWHERE.test(text.toLowerCase())) return 'web-page';
  return null;
}

const u16 = (b, at) => b[at] | (b[at + 1] << 8);
const u32 = (b, at) => (b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24)) >>> 0;
const u64 = (b, at) => u32(b, at) + u32(b, at + 4) * 2 ** 32;

const ZIP_DIRECTORY_MAX = 8 * 1024 * 1024;

/**
 * Reads the central directory of a zip archive and tells whether an entry is one Windows would
 * run: 'program', 'too_large' (directory past ZIP_DIRECTORY_MAX or malformed), or null.
 */
async function zipBlocked(size, read) {
  const tailLength = Math.min(size, 65557);
  const tail = await read(size - tailLength, tailLength);
  let end = -1;
  for (let i = tail.length - 22; i >= 0; i--) {
    if (u32(tail, i) === 0x06054b50) {
      end = i;
      break;
    }
  }
  if (end < 0) return null;
  let count = u16(tail, end + 10);
  let dirSize = u32(tail, end + 12);
  let dirOffset = u32(tail, end + 16);
  if (count === 0xffff || dirSize === 0xffffffff || dirOffset === 0xffffffff) {
    const loc = end - 20;
    if (loc < 0 || u32(tail, loc) !== 0x07064b50) return 'too_large';
    const at = u64(tail, loc + 8);
    if (!Number.isSafeInteger(at) || at + 56 > size) return 'too_large';
    const rec = await read(at, 56);
    if (u32(rec, 0) !== 0x06064b50) return 'too_large';
    count = u64(rec, 32);
    dirSize = u64(rec, 40);
    dirOffset = u64(rec, 48);
  }
  if (dirSize > ZIP_DIRECTORY_MAX || !Number.isSafeInteger(dirOffset) || dirOffset + dirSize > size) return 'too_large';
  const dir = dirSize ? await read(dirOffset, dirSize) : new Uint8Array();
  const dec = new TextDecoder('utf-8');
  let at = 0;
  for (let n = 0; n < count && at + 46 <= dir.length; n++) {
    if (u32(dir, at) !== 0x02014b50) return 'too_large';
    const nameLength = u16(dir, at + 28);
    const next = at + 46 + nameLength + u16(dir, at + 30) + u16(dir, at + 32);
    const entry = cleanFileName(dec.decode(dir.subarray(at + 46, at + 46 + nameLength)).split(/[\\/]/).pop() || '');
    if (zipEntryBlocked(entry)) return 'program';
    at = next;
  }
  return null;
}

const looksLikeZip = (head, name) =>
  startsWith(head, [0x50, 0x4b, 0x03, 0x04]) || startsWith(head, [0x50, 0x4b, 0x05, 0x06]) || extensionsOf(name).pop() === 'zip';

/**
 * Checks a file on disk under the name it will have. Resolves null when it may travel, else the
 * reason ('extension', a sniffed type, 'program' or 'too_large' for an archive, 'unreadable').
 */
async function vetFile(file, name) {
  if (extensionBlocked(name)) return 'extension';
  let fh;
  try {
    fh = await fs.promises.open(file, 'r');
    const { size } = await fh.stat();
    const read = async (offset, length) => {
      const buf = Buffer.alloc(length);
      let got = 0;
      while (got < length) {
        const { bytesRead } = await fh.read(buf, got, length - got, offset + got);
        if (!bytesRead) break;
        got += bytesRead;
      }
      return new Uint8Array(buf.buffer, buf.byteOffset, got);
    };
    const head = await read(0, Math.min(size, SNIFF_BYTES));
    const sniffed = sniffBlocked(head, name);
    if (sniffed) return sniffed;
    if (looksLikeZip(head, name)) return await zipBlocked(size, read);
    return null;
  } catch {
    return 'unreadable';
  } finally {
    if (fh) await fh.close().catch(() => {});
  }
}

module.exports = {
  vetFile,
  extensionBlocked,
  sniffBlocked,
  zipBlocked,
  cleanFileName,
  SNIFF_BYTES,
  BLOCKED_EXTENSIONS,
  BLOCKED_IN_ZIP,
  OFFICE_CONTAINER,
  MAGIC,
};
