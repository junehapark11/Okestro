const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { spawnSync } = require('child_process');

function mkdirp(dir) {
  fs.mkdirSync(dir, { recursive: true });
}

function extractAr(buf) {
  if (buf.toString('ascii', 0, 8) !== '!<arch>\n') {
    throw new Error('deb 아카이브 형식이 아닙니다.');
  }
  const files = new Map();
  let offset = 8;
  while (offset + 60 <= buf.length) {
    const name = buf.toString('ascii', offset, offset + 16).trim().replace(/\/$/, '');
    const size = Number.parseInt(buf.toString('ascii', offset + 48, offset + 58).trim(), 10);
    const start = offset + 60;
    files.set(name, buf.subarray(start, start + size));
    offset = start + size + (size % 2);
  }
  return files;
}

function decodePayload(buf) {
  if (buf.length >= 2 && buf[0] === 0x1f && buf[1] === 0x8b) {
    return zlib.gunzipSync(buf);
  }
  if (buf.length >= 6 && buf[0] === 0xfd && buf[1] === 0x37 && buf[2] === 0x7a && buf[3] === 0x58) {
    const result = spawnSync('xz', ['-dc'], { input: buf, maxBuffer: 1024 * 1024 * 1024 });
    if (result.status !== 0) throw new Error('xz 로 패키지를 풀지 못했습니다.');
    return result.stdout;
  }
  if (buf.length >= 4 && buf[0] === 0x28 && buf[1] === 0xb5 && buf[2] === 0x2f && buf[3] === 0xfd) {
    const result = spawnSync('zstd', ['-dc'], { input: buf, maxBuffer: 1024 * 1024 * 1024 });
    if (result.status !== 0) throw new Error('zstd 로 패키지를 풀지 못했습니다.');
    return result.stdout;
  }
  return buf;
}

function extractCpio(buf, dest) {
  const magic = buf.toString('ascii', 0, 6);
  if (magic !== '070701' && magic !== '070702') {
    throw new Error('cpio 아카이브가 아닙니다.');
  }
  let offset = 0;
  while (offset + 110 <= buf.length) {
    const magic = buf.toString('ascii', offset, offset + 6);
    if (magic !== '070701' && magic !== '070702') break;
    const fields = [];
    for (let index = 0; index < 13; index += 1) {
      const start = offset + 6 + index * 8;
      fields.push(Number.parseInt(buf.toString('ascii', start, start + 8), 16));
    }
    const mode = fields[1];
    const filesize = fields[6];
    const namesize = fields[11];
    const nameStart = offset + 110;
    const name = buf.toString('utf8', nameStart, nameStart + namesize - 1);
    let dataStart = nameStart + namesize;
    if (dataStart % 4) dataStart += 4 - (dataStart % 4);
    if (name === 'TRAILER!!!') break;
    if (!name.split('/').includes('..')) {
      const output = path.join(dest, name);
      const kind = mode & 0o170000;
      if (kind === 0o040000) {
        mkdirp(output);
      } else if (kind === 0o120000 || kind === 0o100000) {
        mkdirp(path.dirname(output));
        fs.rmSync(output, { force: true });
        if (kind === 0o120000) {
          const target = buf.toString('utf8', dataStart, dataStart + filesize);
          fs.symlinkSync(target, output);
        } else {
          fs.writeFileSync(output, buf.subarray(dataStart, dataStart + filesize));
          fs.chmodSync(output, mode & 0o777);
        }
      }
    }
    let next = dataStart + filesize;
    if (next % 4) next += 4 - (next % 4);
    offset = next;
  }
}

function skipRpmHeader(buf, offset, padTo8) {
  if (offset + 16 > buf.length) {
    throw new Error(`RPM 헤더가 파일 끝을 넘었습니다. offset=${offset}`);
  }
  const magic = buf.readUInt32BE(offset) >>> 8;
  if (magic !== 0x8eade8) {
    throw new Error(`RPM 헤더가 아닙니다. offset=${offset}`);
  }
  const count = buf.readUInt32BE(offset + 8);
  const size = buf.readUInt32BE(offset + 12);
  const body = count * 16 + size;
  const pad = padTo8 ? (8 - (body % 8)) % 8 : 0;
  return offset + 16 + body + pad;
}

function extractRpm(rpmPath, dest) {
  const buf = fs.readFileSync(rpmPath);
  let offset = skipRpmHeader(buf, 96, true);
  offset = skipRpmHeader(buf, offset, false);
  extractCpio(decodePayload(buf.subarray(offset)), dest);
}

function extractDeb(debPath, dest) {
  const files = extractAr(fs.readFileSync(debPath));
  const entry = [...files.entries()].find(([name]) => name.startsWith('data.tar'));
  if (!entry) throw new Error(`data.tar 가 없습니다: ${debPath}`);
  const [name, payload] = entry;
  const decoded = name.endsWith('.zst') || name.endsWith('.xz') || name.endsWith('.gz')
    ? decodePayload(payload)
    : payload;
  const result = spawnSync('tar', ['-C', dest, '-xf', '-'], {
    input: decoded,
    maxBuffer: 1024 * 1024 * 1024,
  });
  if (result.status !== 0) throw new Error(`deb 를 풀지 못했습니다: ${debPath}`);
}

const command = process.argv[2];
const source = process.argv[3];
const dest = process.argv[4];
mkdirp(dest);
try {
  if (command === 'rpm') extractRpm(source, dest);
  else if (command === 'deb') extractDeb(source, dest);
  else throw new Error('사용법: extract-package.cjs rpm|deb 파일 대상폴더');
} catch (error) {
  process.stderr.write(`${error.message}\n`);
  process.exit(1);
}
