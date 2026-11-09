// 증적 이미지 축소 — 외부 모듈 없이 node:zlib 만으로 PNG 디코드·축소·재인코드
// (고객 VM·오프라인 패키지에서도 추가 설치 없이 동작해야 함)
import {
  deflateSync,
  inflateSync,
} from 'node:zlib';

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);

  for (let n = 0; n < 256; n += 1) {
    let c = n;

    for (let k = 0; k < 8; k += 1) {
      c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }

    table[n] = c >>> 0;
  }

  return table;
})();

function crc32(buf) {
  let c = 0xffffffff;

  for (let i = 0; i < buf.length; i += 1) {
    c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }

  return (c ^ 0xffffffff) >>> 0;
}

export function isPng(buf) {
  return Buffer.isBuffer(buf)
    && buf.length > 24
    && buf.subarray(0, 8).equals(PNG_SIGNATURE);
}

export function isJpeg(buf) {
  return Buffer.isBuffer(buf)
    && buf.length > 4
    && buf[0] === 0xff
    && buf[1] === 0xd8;
}

function jpegSize(buf) {
  let i = 2;

  while (i + 9 < buf.length) {
    if (buf[i] !== 0xff) {
      i += 1;
      continue;
    }

    const marker = buf[i + 1];
    const len = buf.readUInt16BE(i + 2);

    if (marker >= 0xc0 && marker <= 0xcf
      && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      return {
        height: buf.readUInt16BE(i + 5),
        width: buf.readUInt16BE(i + 7),
      };
    }

    i += 2 + len;
  }

  return null;
}

/** PNG/JPEG 헤더에서 픽셀 크기만 읽음. 모르면 null */
export function readImageSize(buf) {
  if (isPng(buf)) {
    return {
      width: buf.readUInt32BE(16),
      height: buf.readUInt32BE(20),
      extension: 'png',
    };
  }

  if (isJpeg(buf)) {
    const size = jpegSize(buf);

    return size ? { ...size, extension: 'jpeg' } : null;
  }

  return null;
}

// --- decode ---

function paeth(a, b, c) {
  const p = a + b - c;
  const pa = Math.abs(p - a);
  const pb = Math.abs(p - b);
  const pc = Math.abs(p - c);

  if (pa <= pb && pa <= pc) {
    return a;
  }

  return pb <= pc ? b : c;
}

const CHANNELS = {
  0: 1,
  2: 3,
  3: 1,
  4: 2,
  6: 4,
};

/** 8bit, 비인터레이스 PNG → RGB(알파는 흰 배경 합성). 지원하지 않으면 throw */
export function decodePngToRgb(buf) {
  if (!isPng(buf)) {
    throw new Error('PNG 형식이 아님');
  }

  let offset = 8;
  let width = 0;
  let height = 0;
  let bitDepth = 0;
  let colorType = 0;
  let interlace = 0;
  let palette = null;
  let transparency = null;
  const idat = [];

  while (offset + 8 <= buf.length) {
    const length = buf.readUInt32BE(offset);
    const type = buf.toString('latin1', offset + 4, offset + 8);
    const data = buf.subarray(offset + 8, offset + 8 + length);

    if (type === 'IHDR') {
      width = data.readUInt32BE(0);
      height = data.readUInt32BE(4);
      bitDepth = data[8];
      colorType = data[9];
      interlace = data[12];
    } else if (type === 'PLTE') {
      palette = data;
    } else if (type === 'tRNS') {
      transparency = data;
    } else if (type === 'IDAT') {
      idat.push(data);
    } else if (type === 'IEND') {
      break;
    }

    offset += 12 + length;
  }

  const channels = CHANNELS[colorType];

  if (!width || !height || bitDepth !== 8 || !channels || interlace !== 0) {
    throw new Error(
      `지원하지 않는 PNG (bitDepth=${bitDepth}, colorType=${colorType}, interlace=${interlace})`,
    );
  }

  if (colorType === 3 && !palette) {
    throw new Error('팔레트 PNG 에 PLTE 없음');
  }

  const raw = inflateSync(Buffer.concat(idat));
  const stride = width * channels;

  if (raw.length < (stride + 1) * height) {
    throw new Error('PNG 데이터 길이 부족');
  }

  const out = Buffer.alloc(width * height * 3);
  let prev = Buffer.alloc(stride);
  let cur = Buffer.alloc(stride);

  for (let y = 0; y < height; y += 1) {
    const base = y * (stride + 1);
    const filter = raw[base];

    for (let x = 0; x < stride; x += 1) {
      const v = raw[base + 1 + x];
      const a = x >= channels ? cur[x - channels] : 0;
      const b = prev[x];
      const c = x >= channels ? prev[x - channels] : 0;
      let r;

      switch (filter) {
        case 0: r = v; break;
        case 1: r = v + a; break;
        case 2: r = v + b; break;
        case 3: r = v + ((a + b) >> 1); break;
        case 4: r = v + paeth(a, b, c); break;
        default: throw new Error(`잘못된 PNG 필터 ${filter}`);
      }

      cur[x] = r & 0xff;
    }

    const o = y * width * 3;

    for (let x = 0; x < width; x += 1) {
      const p = x * channels;
      let r;
      let g;
      let bl;
      let alpha = 255;

      switch (colorType) {
        case 0:
          r = g = bl = cur[p];
          break;
        case 2:
          r = cur[p];
          g = cur[p + 1];
          bl = cur[p + 2];
          break;
        case 3: {
          const idx = cur[p];
          r = palette[idx * 3];
          g = palette[idx * 3 + 1];
          bl = palette[idx * 3 + 2];
          alpha = transparency && idx < transparency.length ? transparency[idx] : 255;
          break;
        }
        case 4:
          r = g = bl = cur[p];
          alpha = cur[p + 1];
          break;
        default:
          r = cur[p];
          g = cur[p + 1];
          bl = cur[p + 2];
          alpha = cur[p + 3];
      }

      if (alpha !== 255) {
        const inv = 255 - alpha;
        r = Math.round((r * alpha + 255 * inv) / 255);
        g = Math.round((g * alpha + 255 * inv) / 255);
        bl = Math.round((bl * alpha + 255 * inv) / 255);
      }

      out[o + x * 3] = r;
      out[o + x * 3 + 1] = g;
      out[o + x * 3 + 2] = bl;
    }

    const tmp = prev;
    prev = cur;
    cur = tmp;
  }

  return {
    width,
    height,
    data: out,
  };
}

// --- resize (area average) ---

function axisWeights(srcSize, dstSize) {
  const scale = srcSize / dstSize;
  const list = [];

  for (let d = 0; d < dstSize; d += 1) {
    const start = d * scale;
    const end = start + scale;
    const items = [];

    for (let s = Math.floor(start); s < Math.min(Math.ceil(end), srcSize); s += 1) {
      const w = Math.min(end, s + 1) - Math.max(start, s);

      if (w > 0) {
        items.push([s, w / scale]);
      }
    }

    list.push(items);
  }

  return list;
}

/** RGB 영역 평균 축소 (텍스트가 많은 화면 캡처에서 계단 현상이 적음) */
export function resizeRgb({ width, height, data }, dstWidth, dstHeight) {
  const xw = axisWeights(width, dstWidth);
  const yw = axisWeights(height, dstHeight);
  const tmp = new Float32Array(dstWidth * height * 3);

  for (let y = 0; y < height; y += 1) {
    const row = y * width * 3;
    const trow = y * dstWidth * 3;

    for (let x = 0; x < dstWidth; x += 1) {
      let r = 0;
      let g = 0;
      let b = 0;

      for (const [s, w] of xw[x]) {
        const p = row + s * 3;
        r += data[p] * w;
        g += data[p + 1] * w;
        b += data[p + 2] * w;
      }

      const t = trow + x * 3;
      tmp[t] = r;
      tmp[t + 1] = g;
      tmp[t + 2] = b;
    }
  }

  const out = Buffer.alloc(dstWidth * dstHeight * 3);

  for (let y = 0; y < dstHeight; y += 1) {
    const orow = y * dstWidth * 3;

    for (let x = 0; x < dstWidth * 3; x += 1) {
      let v = 0;

      for (const [s, w] of yw[y]) {
        v += tmp[s * dstWidth * 3 + x] * w;
      }

      out[orow + x] = Math.max(0, Math.min(255, Math.round(v)));
    }
  }

  return {
    width: dstWidth,
    height: dstHeight,
    data: out,
  };
}

// --- encode ---

function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const typeAndData = Buffer.concat([Buffer.from(type, 'latin1'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(typeAndData), 0);

  return Buffer.concat([len, typeAndData, crc]);
}

/** RGB → PNG (행마다 None/Sub/Up/Paeth 중 가장 작은 필터 선택) */
export function encodeRgbToPng({ width, height, data }, { level = 9 } = {}) {
  const stride = width * 3;
  const raw = Buffer.alloc((stride + 1) * height);
  const candidates = [0, 1, 2, 4].map(() => Buffer.alloc(stride));
  const zero = Buffer.alloc(stride);

  for (let y = 0; y < height; y += 1) {
    const cur = data.subarray(y * stride, (y + 1) * stride);
    const prev = y > 0 ? data.subarray((y - 1) * stride, y * stride) : zero;
    let best = 0;
    let bestScore = Infinity;

    [0, 1, 2, 4].forEach((filter, idx) => {
      const outRow = candidates[idx];
      let score = 0;

      for (let x = 0; x < stride; x += 1) {
        const a = x >= 3 ? cur[x - 3] : 0;
        const b = prev[x];
        const c = x >= 3 ? prev[x - 3] : 0;
        let v;

        switch (filter) {
          case 0: v = cur[x]; break;
          case 1: v = cur[x] - a; break;
          case 2: v = cur[x] - b; break;
          default: v = cur[x] - paeth(a, b, c);
        }

        v &= 0xff;
        outRow[x] = v;
        score += v < 128 ? v : 256 - v;
      }

      if (score < bestScore) {
        bestScore = score;
        best = idx;
      }
    });

    const base = y * (stride + 1);
    raw[base] = [0, 1, 2, 4][best];
    candidates[best].copy(raw, base + 1);
  }

  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  ihdr[9] = 2;
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;

  return Buffer.concat([
    PNG_SIGNATURE,
    chunk('IHDR', ihdr),
    chunk('IDAT', deflateSync(raw, { level })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

/**
 * 결과서용 축소. 실패하면 원본을 그대로 돌려주고 warning 에 사유를 남김 (결과서 생성은 계속).
 * @returns {{ buffer: Buffer, width: number, height: number, extension: 'png'|'jpeg', resized: boolean, warning?: string }}
 */
export function shrinkEvidenceImage(buf, { maxWidth = 1280 } = {}) {
  const size = readImageSize(buf);

  if (!size) {
    return {
      buffer: buf,
      width: 0,
      height: 0,
      extension: 'png',
      resized: false,
      warning: '이미지 형식을 알 수 없음',
    };
  }

  const original = {
    buffer: buf,
    width: size.width,
    height: size.height,
    extension: size.extension,
    resized: false,
  };

  if (size.extension !== 'png' || size.width <= maxWidth) {
    return original;
  }

  try {
    const decoded = decodePngToRgb(buf);
    const dstWidth = maxWidth;
    const dstHeight = Math.max(1, Math.round(decoded.height * (maxWidth / decoded.width)));
    const resized = resizeRgb(decoded, dstWidth, dstHeight);
    const encoded = encodeRgbToPng(resized);

    if (encoded.length >= buf.length) {
      return original;
    }

    return {
      buffer: encoded,
      width: dstWidth,
      height: dstHeight,
      extension: 'png',
      resized: true,
    };
  } catch (error) {
    return {
      ...original,
      warning: `축소 실패, 원본 사용: ${error?.message ?? error}`,
    };
  }
}
