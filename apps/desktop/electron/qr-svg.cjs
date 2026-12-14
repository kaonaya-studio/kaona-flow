// Self-Contained ISO/IEC 18004 QR Code SVG Generator (Versions 1..8, Byte Mode, EC Level L)
// Zero external dependencies — generates crisp vector QR codes offline for Kaona Clipboard LAN/Cloud sharing.

const EXP = new Uint8Array(512);
const LOG = new Uint8Array(256);
(() => {
  let x = 1;
  for (let i = 0; i < 255; i++) {
    EXP[i] = x;
    LOG[x] = i;
    x <<= 1;
    if (x & 0x100) x ^= 0x11d;
  }
  for (let i = 255; i < 512; i++) EXP[i] = EXP[i - 255];
})();

function gfMul(a, b) {
  return a === 0 || b === 0 ? 0 : EXP[LOG[a] + LOG[b]];
}

function rsGeneratorPoly(degree) {
  let poly = [1];
  for (let i = 0; i < degree; i++) {
    const next = new Array(poly.length + 1).fill(0);
    const factor = EXP[i];
    for (let j = 0; j < poly.length; j++) {
      next[j] ^= poly[j];
      next[j + 1] ^= gfMul(poly[j], factor);
    }
    poly = next;
  }
  return poly;
}

function rsRemainder(data, ecLen) {
  const gen = rsGeneratorPoly(ecLen);
  const rem = new Uint8Array(ecLen);
  for (let i = 0; i < data.length; i++) {
    const factor = data[i] ^ rem[0];
    rem.copyWithin(0, 1);
    rem[ecLen - 1] = 0;
    if (factor !== 0) {
      for (let j = 0; j < ecLen; j++) {
        rem[j] ^= gfMul(gen[j + 1], factor);
      }
    }
  }
  return rem;
}

// EC Level L table for Versions 1..8: [totalDataCodewords, ecCodewordsPerBlock, numBlocks, alignCenters[]]
const VERSION_TABLE = [
  null,
  { dataCw: 19, ecCw: 7, blocks: 1, align: [] },
  { dataCw: 34, ecCw: 10, blocks: 1, align: [6, 18] },
  { dataCw: 55, ecCw: 15, blocks: 1, align: [6, 22] },
  { dataCw: 80, ecCw: 20, blocks: 1, align: [6, 26] },
  { dataCw: 108, ecCw: 26, blocks: 1, align: [6, 30] },
  { dataCw: 136, ecCw: 18, blocks: 2, align: [6, 34] },
  { dataCw: 156, ecCw: 20, blocks: 2, align: [6, 22, 38] },
  { dataCw: 194, ecCw: 24, blocks: 2, align: [6, 24, 42] },
];

function generateQrSvg(text, options = {}) {
  const bytes = Buffer.from(String(text || ""), "utf8");
  let ver = 1;
  while (ver <= 8) {
    const cap = VERSION_TABLE[ver].dataCw - 2; // 4-bit mode + 8-bit len + 4-bit term
    if (bytes.length <= cap) break;
    ver++;
  }
  if (ver > 8) return null;

  const spec = VERSION_TABLE[ver];
  const size = ver * 4 + 17;

  // 1. Encode Byte-mode bit stream
  const bits = [];
  const pushBits = (val, len) => {
    for (let i = len - 1; i >= 0; i--) bits.push((val >>> i) & 1);
  };
  pushBits(0b0100, 4); // Byte mode
  pushBits(bytes.length, 8);
  for (let i = 0; i < bytes.length; i++) pushBits(bytes[i], 8);
  const maxBits = spec.dataCw * 8;
  pushBits(0, Math.min(4, maxBits - bits.length));
  while (bits.length % 8 !== 0) bits.push(0);

  const dataWords = new Uint8Array(spec.dataCw);
  for (let i = 0; i < bits.length / 8; i++) {
    let b = 0;
    for (let k = 0; k < 8; k++) b = (b << 1) | bits[i * 8 + k];
    dataWords[i] = b;
  }
  const padBytes = [0xec, 0x11];
  for (let i = bits.length / 8, p = 0; i < spec.dataCw; i++, p ^= 1) {
    dataWords[i] = padBytes[p];
  }

  // 2. Split into blocks & compute Reed-Solomon EC codewords
  const blockDataLen = Math.floor(spec.dataCw / spec.blocks);
  const dataBlocks = [];
  const ecBlocks = [];
  let offset = 0;
  for (let b = 0; b < spec.blocks; b++) {
    const slice = dataWords.slice(offset, offset + blockDataLen);
    offset += blockDataLen;
    dataBlocks.push(slice);
    ecBlocks.push(rsRemainder(slice, spec.ecCw));
  }

  const finalCw = [];
  for (let i = 0; i < blockDataLen; i++) {
    for (let b = 0; b < spec.blocks; b++) finalCw.push(dataBlocks[b][i]);
  }
  for (let i = 0; i < spec.ecCw; i++) {
    for (let b = 0; b < spec.blocks; b++) finalCw.push(ecBlocks[b][i]);
  }

  // 3. Place function patterns on matrix
  const modules = Array.from({ length: size }, () => new Uint8Array(size));
  const isFunc = Array.from({ length: size }, () => new Uint8Array(size));

  const setFunc = (x, y, dark) => {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    modules[y][x] = dark ? 1 : 0;
    isFunc[y][x] = 1;
  };

  const placeFinder = (ox, oy) => {
    for (let dy = -1; dy <= 7; dy++) {
      for (let dx = -1; dx <= 7; dx++) {
        const dist = Math.max(Math.abs(dx - 3), Math.abs(dy - 3));
        const dark = dx >= 0 && dx <= 6 && dy >= 0 && dy <= 6 && dist !== 2;
        setFunc(ox + dx, oy + dy, dark);
      }
    }
  };
  placeFinder(0, 0);
  placeFinder(size - 7, 0);
  placeFinder(0, size - 7);

  // Timing patterns
  for (let i = 8; i < size - 8; i++) {
    setFunc(i, 6, i % 2 === 0);
    setFunc(6, i, i % 2 === 0);
  }

  // Alignment patterns
  const ac = spec.align;
  for (let i = 0; i < ac.length; i++) {
    for (let j = 0; j < ac.length; j++) {
      if (
        (i === 0 && j === 0) ||
        (i === 0 && j === ac.length - 1) ||
        (i === ac.length - 1 && j === 0)
      ) {
        continue;
      }
      const cx = ac[i];
      const cy = ac[j];
      for (let dy = -2; dy <= 2; dy++) {
        for (let dx = -2; dx <= 2; dx++) {
          setFunc(cx + dx, cy + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1);
        }
      }
    }
  }

  // Reserve format info & dark module
  for (let i = 0; i <= 8; i++) {
    if (i !== 6) {
      isFunc[8][i] = 1;
      isFunc[i][8] = 1;
    }
  }
  for (let i = 0; i < 8; i++) {
    isFunc[8][size - 1 - i] = 1;
    isFunc[size - 1 - i][8] = 1;
  }
  setFunc(8, size - 8, true);

  // Version 7+ info bits
  if (ver >= 7) {
    let rem = ver;
    for (let i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >>> 11) * 0x1f25);
    const vBits = (ver << 12) | rem;
    for (let i = 0; i < 18; i++) {
      const bit = ((vBits >>> i) & 1) !== 0;
      const a = size - 11 + (i % 3);
      const b = Math.floor(i / 3);
      setFunc(b, a, bit);
      setFunc(a, b, bit);
    }
  }

  // 4. Zigzag codeword placement + Mask 0 ((x + y) % 2 === 0)
  let bitIdx = 0;
  const totalBits = finalCw.length * 8;
  let upward = true;
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let vert = 0; vert < size; vert++) {
      const y = upward ? size - 1 - vert : vert;
      for (let j = 0; j < 2; j++) {
        const x = right - j;
        if (!isFunc[y][x]) {
          let dark = false;
          if (bitIdx < totalBits) {
            dark = ((finalCw[bitIdx >>> 3] >>> (7 - (bitIdx & 7))) & 1) !== 0;
            bitIdx++;
          }
          if ((x + y) % 2 === 0) dark = !dark; // Mask 0
          modules[y][x] = dark ? 1 : 0;
        }
      }
    }
    upward = !upward;
  }

  // 5. Format bits for EC Level L (01) + Mask 0 (000) -> 0b01000 BCH + 0x5412 XOR = 0x77c4
  const fmtBits = 0x77c4;
  for (let i = 0; i <= 5; i++) modules[8][i] = (fmtBits >>> i) & 1;
  modules[8][7] = (fmtBits >>> 6) & 1;
  modules[8][8] = (fmtBits >>> 7) & 1;
  modules[7][8] = (fmtBits >>> 8) & 1;
  for (let i = 9; i < 15; i++) modules[14 - i][8] = (fmtBits >>> i) & 1;
  for (let i = 0; i < 8; i++) modules[size - 1 - i][8] = (fmtBits >>> i) & 1;
  for (let i = 8; i < 15; i++) modules[8][size - 15 + i] = (fmtBits >>> i) & 1;

  // 6. Render compact SVG path
  const margin = 2;
  const viewSize = size + margin * 2;
  const fg = options.fg || "#09090b";
  const bg = options.bg || "#ffffff";
  let pathData = "";
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      if (modules[y][x]) {
        pathData += `M${x + margin},${y + margin}h1v1h-1z`;
      }
    }
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${viewSize} ${viewSize}" shape-rendering="crispEdges"><rect width="${viewSize}" height="${viewSize}" rx="2" fill="${bg}"/><path d="${pathData}" fill="${fg}"/></svg>`;
}

module.exports = { generateQrSvg };
