// apps/macos/publish-update.mjs must never publish a macOS archive that is not
// notarized. It runs on the Windows PC, where `xcrun stapler validate` does not exist, with only
// the zip fetched from the Mac. So the check is read from the zip itself:
//   - its name must not carry the test mark of release_mac.command (KAONA_ALLOW_UNNOTARIZED=1);
//   - it holds exactly one top-level <name>.app (plus __MACOSX from ditto --sequesterRsrc);
//   - that app is code-signed (<name>.app/Contents/_CodeSignature/CodeResources);
//   - the notarization ticket is stapled to it: `xcrun stapler staple` on an app bundle writes
//     the ticket to <name>.app/Contents/CodeResources (not under _CodeSignature). Unstapled
//     apps do not have that file. Only its presence (non-empty) is checked, not its content:
//     mac-updater.cjs still checks codesign + Team ID on every Mac before swapping the app.
// Only the zip's central directory is read (ZIP64 included); nothing is extracted.

export const TEST_ARCHIVE_MARK = "NE-PAS-PUBLIER";

const EOCD_SIG = 0x06054b50;
const ZIP64_LOCATOR_SIG = 0x07064b50;
const ZIP64_EOCD_SIG = 0x06064b50;
const CDH_SIG = 0x02014b50;

/** Names and uncompressed sizes listed in the central directory of a zip held in `buf`. */
export function zipEntries(buf) {
  let eocd = -1;
  for (let i = buf.length - 22; i >= Math.max(0, buf.length - 22 - 0xffff); i--) {
    if (buf.readUInt32LE(i) === EOCD_SIG) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw new Error("archive zip illisible (fin de répertoire introuvable)");
  let count = buf.readUInt16LE(eocd + 10);
  let offset = buf.readUInt32LE(eocd + 16);
  if ((count === 0xffff || offset === 0xffffffff) && eocd >= 20 && buf.readUInt32LE(eocd - 20) === ZIP64_LOCATOR_SIG) {
    const z = Number(buf.readBigUInt64LE(eocd - 20 + 8));
    if (z < 0 || z + 56 > buf.length || buf.readUInt32LE(z) !== ZIP64_EOCD_SIG) throw new Error("archive zip64 illisible");
    count = Number(buf.readBigUInt64LE(z + 32));
    offset = Number(buf.readBigUInt64LE(z + 48));
  }
  const out = [];
  let p = offset;
  for (let n = 0; n < count; n++) {
    if (p + 46 > buf.length || buf.readUInt32LE(p) !== CDH_SIG) throw new Error("répertoire central de l'archive illisible");
    const size = buf.readUInt32LE(p + 24);
    const nameLen = buf.readUInt16LE(p + 28);
    const extraLen = buf.readUInt16LE(p + 30);
    const commentLen = buf.readUInt16LE(p + 32);
    out.push({ name: buf.subarray(p + 46, p + 46 + nameLen).toString("utf8"), size });
    p += 46 + nameLen + extraLen + commentLen;
  }
  return out;
}

/** Throws unless `buf` (the zip named `fileName`) is a signed, notarized-and-stapled .app archive. */
export function assertNotarizedMacArchive(buf, fileName) {
  if (String(fileName || "").toUpperCase().includes(TEST_ARCHIVE_MARK)) {
    throw new Error(`${fileName} : archive de test non notarisée (KAONA_ALLOW_UNNOTARIZED), publication refusée`);
  }
  const entries = zipEntries(buf);
  const apps = new Set();
  for (const { name } of entries) {
    const top = name.split("/")[0];
    if (top === "__MACOSX" || top === "") continue;
    if (!top.endsWith(".app")) throw new Error(`${fileName} : élément inattendu à la racine (${top}), publication refusée`);
    apps.add(top);
  }
  if (apps.size !== 1) throw new Error(`${fileName} : une seule .app attendue à la racine (${apps.size} trouvée(s)), publication refusée`);
  const app = [...apps][0];
  const size = (rel) => {
    const e = entries.find((x) => x.name === `${app}/${rel}`);
    return e ? e.size : -1;
  };
  if (size("Contents/_CodeSignature/CodeResources") <= 0) {
    throw new Error(`${fileName} : ${app} n'est pas signée, publication refusée`);
  }
  if (size("Contents/CodeResources") <= 0) {
    throw new Error(`${fileName} : aucun ticket de notarisation agrafé dans ${app} (xcrun stapler staple), publication refusée`);
  }
  return app;
}
