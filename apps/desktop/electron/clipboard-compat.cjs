// Electron 45 replaced the main-process clipboard API: only clear/has/read/readText/write/
// writeText remain, and they are asynchronous (W3C ClipboardItem model). writeImage,
// readImage, writeBuffer and availableFormats are gone and throw "not a function".
//
// This wrapper keeps the old method names used across the app, on top of either API:
// - writes never throw (failures are logged and reported as false);
// - reads always resolve: an empty image or "" when nothing usable is there.

const OS_FORMAT = (format) => `electron application/osclipboard;format="${format}"`;

function createClipboardCompat({ clipboard, nativeImage, ClipboardItem }) {
  const legacy = typeof clipboard.writeImage === "function";

  const warn = (what, err) => {
    try {
      console.warn(`[clipboard] ${what} failed:`, err && err.message ? err.message : err);
    } catch {}
  };

  function pngBlob(img) {
    const buf = img.toPNG();
    return new Blob([buf], { type: "image/png" });
  }

  /** Writes several representations at once: { image?, text?, raw?: { [osFormat]: Buffer } } */
  async function writeMany({ image, text, raw } = {}) {
    try {
      if (legacy) {
        const data = {};
        if (image) data.image = image;
        if (typeof text === "string") data.text = text;
        clipboard.write(data);
        for (const [fmt, buf] of Object.entries(raw || {})) clipboard.writeBuffer(fmt, buf);
        return true;
      }
      const entry = {};
      if (image && !image.isEmpty()) entry["image/png"] = pngBlob(image);
      if (typeof text === "string") entry["text/plain"] = text;
      for (const [fmt, buf] of Object.entries(raw || {})) {
        entry[OS_FORMAT(fmt)] = new Blob([buf]);
      }
      if (!Object.keys(entry).length) return false;
      await clipboard.write([new ClipboardItem(entry)]);
      return true;
    } catch (err) {
      warn("write", err);
      return false;
    }
  }

  async function writeImage(img) {
    if (!img || (typeof img.isEmpty === "function" && img.isEmpty())) return false;
    if (legacy) {
      try {
        clipboard.writeImage(img);
        return true;
      } catch (err) {
        warn("writeImage", err);
        return false;
      }
    }
    return writeMany({ image: img });
  }

  async function writeText(text) {
    try {
      await clipboard.writeText(String(text ?? ""));
      return true;
    } catch (err) {
      warn("writeText", err);
      return false;
    }
  }

  async function writeBuffer(format, buf) {
    return writeMany({ raw: { [format]: buf } });
  }

  async function readText() {
    try {
      const v = await clipboard.readText();
      return typeof v === "string" ? v : "";
    } catch (err) {
      warn("readText", err);
      return "";
    }
  }

  async function readImage() {
    try {
      if (legacy) return clipboard.readImage();
      const items = await clipboard.read();
      for (const item of items || []) {
        const type = (item.types || []).find((t) => /^image\/(png|jpeg|bmp|gif|webp)$/i.test(t));
        if (!type) continue;
        const blob = await item.getType(type);
        const buf = Buffer.from(await blob.arrayBuffer());
        const img = nativeImage.createFromBuffer(buf);
        if (!img.isEmpty()) return img;
      }
    } catch (err) {
      warn("readImage", err);
    }
    return nativeImage.createEmpty();
  }

  return { legacy, writeImage, writeText, writeBuffer, writeMany, readText, readImage };
}

module.exports = { createClipboardCompat };
