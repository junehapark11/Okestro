// 최소 zip 읽기·쓰기 (Node 내장 zlib만 사용 — 별도 모듈 설치 없이 동작)
// pptx 템플릿 조작에 필요한 만큼만 지원합니다: store/deflate, ZIP64·암호화·분할 압축은 미지원.
import {
  deflateRawSync,
  inflateRawSync,
} from 'node:zlib';

const SIG_LOCAL = 0x04034b50;
const SIG_CENTRAL = 0x02014b50;
const SIG_EOCD = 0x06054b50;
const FLAG_UTF8 = 0x0800;
const METHOD_STORE = 0;
const METHOD_DEFLATE = 8;
const MAX_U32 = 0xffffffff;
const MAX_U16 = 0xffff;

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

export function crc32(buffer) {
  let crc = 0xffffffff;

  for (let i = 0; i < buffer.length; i += 1) {
    crc = CRC_TABLE[(crc ^ buffer[i]) & 0xff] ^ (crc >>> 8);
  }

  return (crc ^ 0xffffffff) >>> 0;
}

function dosDateTime(date = new Date()) {
  const time = (date.getHours() << 11) | (date.getMinutes() << 5) | Math.floor(date.getSeconds() / 2);
  const day = ((Math.max(1980, date.getFullYear()) - 1980) << 9) | ((date.getMonth() + 1) << 5) | date.getDate();
  return { time, day };
}

function findEndOfCentralDirectory(buf) {
  // EOCD(22바이트) + 주석(최대 65535바이트)
  const min = Math.max(0, buf.length - 22 - MAX_U16);

  for (let i = buf.length - 22; i >= min; i -= 1) {
    if (buf.readUInt32LE(i) === SIG_EOCD) {
      return i;
    }
  }

  throw new Error('zip 형식이 아닙니다(끝 레코드 없음).');
}

export class ZipArchive {
  constructor() {
    /** @type {Map<string, { data?: Buffer, raw?: Buffer, method?: number, crc?: number, size?: number }>} */
    this.entries = new Map();
  }

  /** @param {Buffer} buf */
  static read(buf) {
    const zip = new ZipArchive();
    const eocd = findEndOfCentralDirectory(buf);
    const count = buf.readUInt16LE(eocd + 10);
    let p = buf.readUInt32LE(eocd + 16);

    if (count === MAX_U16 || p === MAX_U32) {
      throw new Error('ZIP64 형식은 지원하지 않습니다.');
    }

    for (let i = 0; i < count; i += 1) {
      if (buf.readUInt32LE(p) !== SIG_CENTRAL) {
        throw new Error('zip 중앙 디렉터리가 손상되었습니다.');
      }

      const flags = buf.readUInt16LE(p + 8);
      const method = buf.readUInt16LE(p + 10);
      const crc = buf.readUInt32LE(p + 16);
      const compressedSize = buf.readUInt32LE(p + 20);
      const size = buf.readUInt32LE(p + 24);
      const nameLen = buf.readUInt16LE(p + 28);
      const extraLen = buf.readUInt16LE(p + 30);
      const commentLen = buf.readUInt16LE(p + 32);
      const localOffset = buf.readUInt32LE(p + 42);
      const name = buf.toString(flags & FLAG_UTF8 ? 'utf8' : 'latin1', p + 46, p + 46 + nameLen);

      if (flags & 0x1) {
        throw new Error(`암호화된 zip 항목은 지원하지 않습니다: ${name}`);
      }

      if (method !== METHOD_STORE && method !== METHOD_DEFLATE) {
        throw new Error(`지원하지 않는 압축 방식(${method}): ${name}`);
      }

      if (buf.readUInt32LE(localOffset) !== SIG_LOCAL) {
        throw new Error(`zip 로컬 헤더가 손상되었습니다: ${name}`);
      }

      const dataStart = localOffset + 30 + buf.readUInt16LE(localOffset + 26) + buf.readUInt16LE(localOffset + 28);

      if (!name.endsWith('/')) {
        zip.entries.set(name, {
          raw: buf.subarray(dataStart, dataStart + compressedSize),
          method,
          crc,
          size,
        });
      }

      p += 46 + nameLen + extraLen + commentLen;
    }

    return zip;
  }

  names() {
    return [...this.entries.keys()];
  }

  has(name) {
    return this.entries.has(name);
  }

  /** @returns {Buffer | null} */
  buffer(name) {
    const entry = this.entries.get(name);

    if (!entry) {
      return null;
    }

    if (!entry.data) {
      entry.data = entry.method === METHOD_DEFLATE ? inflateRawSync(entry.raw) : Buffer.from(entry.raw);
    }

    return entry.data;
  }

  /** @returns {string | null} */
  text(name) {
    return this.buffer(name)?.toString('utf8') ?? null;
  }

  /** 기존 항목이면 자리(순서)를 유지하고 내용만 바꿉니다. */
  set(name, data) {
    this.entries.set(name, {
      data: Buffer.isBuffer(data) ? data : Buffer.from(String(data), 'utf8'),
    });
  }

  remove(name) {
    this.entries.delete(name);
  }

  /** @returns {Buffer} */
  toBuffer({ level = 6 } = {}) {
    const { time, day } = dosDateTime();
    const locals = [];
    const centrals = [];
    let offset = 0;

    if (this.entries.size > MAX_U16) {
      throw new Error('zip 항목이 너무 많습니다(ZIP64 미지원).');
    }

    for (const [name, entry] of this.entries) {
      let { raw, method, crc, size } = entry;

      // 바뀌지 않은 원본 항목은 압축 데이터를 그대로 재사용
      if (!raw) {
        const data = entry.data;
        const deflated = deflateRawSync(data, { level });

        crc = crc32(data);
        size = data.length;

        if (deflated.length < data.length) {
          raw = deflated;
          method = METHOD_DEFLATE;
        } else {
          raw = data;
          method = METHOD_STORE;
        }
      }

      const nameBuf = Buffer.from(name, 'utf8');
      const local = Buffer.alloc(30);
      local.writeUInt32LE(SIG_LOCAL, 0);
      local.writeUInt16LE(20, 4);
      local.writeUInt16LE(FLAG_UTF8, 6);
      local.writeUInt16LE(method, 8);
      local.writeUInt16LE(time, 10);
      local.writeUInt16LE(day, 12);
      local.writeUInt32LE(crc, 14);
      local.writeUInt32LE(raw.length, 18);
      local.writeUInt32LE(size, 22);
      local.writeUInt16LE(nameBuf.length, 26);
      local.writeUInt16LE(0, 28);

      const central = Buffer.alloc(46);
      central.writeUInt32LE(SIG_CENTRAL, 0);
      central.writeUInt16LE(20, 4);
      central.writeUInt16LE(20, 6);
      central.writeUInt16LE(FLAG_UTF8, 8);
      central.writeUInt16LE(method, 10);
      central.writeUInt16LE(time, 12);
      central.writeUInt16LE(day, 14);
      central.writeUInt32LE(crc, 16);
      central.writeUInt32LE(raw.length, 20);
      central.writeUInt32LE(size, 24);
      central.writeUInt16LE(nameBuf.length, 28);
      central.writeUInt32LE(offset, 42);

      locals.push(local, nameBuf, raw);
      centrals.push(central, nameBuf);
      offset += local.length + nameBuf.length + raw.length;

      if (offset > MAX_U32) {
        throw new Error('zip 크기가 4GB를 넘습니다(ZIP64 미지원).');
      }
    }

    const centralSize = centrals.reduce((sum, b) => sum + b.length, 0);
    const eocd = Buffer.alloc(22);
    eocd.writeUInt32LE(SIG_EOCD, 0);
    eocd.writeUInt16LE(this.entries.size, 8);
    eocd.writeUInt16LE(this.entries.size, 10);
    eocd.writeUInt32LE(centralSize, 12);
    eocd.writeUInt32LE(offset, 16);

    return Buffer.concat([...locals, ...centrals, eocd]);
  }
}
