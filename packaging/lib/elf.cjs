const fs = require('fs');

function read(path) {
  const buf = fs.readFileSync(path);
  if (buf.length < 64 || buf.toString('latin1', 0, 4) !== '\x7fELF') {
    return null;
  }
  return buf;
}

function cstr(buf, offset) {
  let end = offset;
  while (end < buf.length && buf[end] !== 0) end += 1;
  return buf.toString('utf8', offset, end);
}

function soname(path) {
  const buf = read(path);
  if (!buf || buf[4] !== 2 || buf[5] !== 1) return '';
  const u16 = (offset) => buf.readUInt16LE(offset);
  const u32 = (offset) => buf.readUInt32LE(offset);
  const u64 = (offset) => Number(buf.readBigUInt64LE(offset));
  const shoff = u64(40);
  const shentsize = u16(58);
  const shnum = u16(60);
  const section = (index) => {
    const offset = shoff + index * shentsize;
    return {
      type: u32(offset + 4),
      offset: u64(offset + 24),
      size: u64(offset + 32),
      link: u32(offset + 40),
    };
  };
  for (let index = 0; index < shnum; index += 1) {
    const dynamic = section(index);
    if (dynamic.type !== 6) continue;
    const strings = section(dynamic.link);
    for (let cursor = 0; cursor + 16 <= dynamic.size; cursor += 16) {
      const tag = u64(dynamic.offset + cursor);
      const value = u64(dynamic.offset + cursor + 8);
      if (tag === 0) break;
      if (tag === 14) return cstr(buf, strings.offset + value);
    }
  }
  return '';
}

function hasDynamic(path) {
  const buf = read(path);
  if (!buf || buf[4] !== 2 || buf[5] !== 1) return false;
  const u16 = (offset) => buf.readUInt16LE(offset);
  const u32 = (offset) => buf.readUInt32LE(offset);
  const u64 = (offset) => Number(buf.readBigUInt64LE(offset));
  const phoff = u64(32);
  const phentsize = u16(54);
  const phnum = u16(56);
  for (let index = 0; index < phnum; index += 1) {
    const offset = phoff + index * phentsize;
    if (offset + 4 > buf.length) return false;
    if (u32(offset) === 2) return true;
  }
  return false;
}

function fixAlign(path) {
  const buf = read(path);
  if (!buf || buf[4] !== 2 || buf[5] !== 1) return;
  const u16 = (offset) => buf.readUInt16LE(offset);
  const u32 = (offset) => buf.readUInt32LE(offset);
  const u64 = (offset) => buf.readBigUInt64LE(offset);
  const phoff = Number(u64(32));
  const phentsize = u16(54);
  const phnum = u16(56);
  const page = 4096n;
  let changed = false;
  for (let index = 0; index < phnum; index += 1) {
    const offset = phoff + index * phentsize;
    if (offset + 56 > buf.length || u32(offset) !== 1) continue;
    const fileOff = u64(offset + 8);
    const vaddr = u64(offset + 16);
    const align = u64(offset + 48);
    if (align === 0n || fileOff % align === vaddr % align) continue;
    if (fileOff % page !== vaddr % page) {
      throw new Error(`정렬을 맞출 수 없습니다: ${path}`);
    }
    buf.writeBigUInt64LE(page, offset + 48);
    changed = true;
  }
  if (changed) fs.writeFileSync(path, buf);
}

function glibc(path) {
  const buf = read(path);
  if (!buf) {
    process.stdout.write('0\n');
    return;
  }
  const found = new Set();
  const text = buf.toString('latin1');
  const pattern = /GLIBC_(\d+(?:\.\d+)+)/g;
  let match = pattern.exec(text);
  while (match) {
    found.add(match[1]);
    match = pattern.exec(text);
  }
  const versions = [...found].sort((left, right) => {
    const a = left.split('.').map(Number);
    const b = right.split('.').map(Number);
    const length = Math.max(a.length, b.length);
    for (let index = 0; index < length; index += 1) {
      const diff = (a[index] || 0) - (b[index] || 0);
      if (diff) return diff;
    }
    return 0;
  });
  process.stdout.write(`${versions.at(-1) || '0'}\n`);
}

if (require.main === module) {
  const command = process.argv[2];
  const file = process.argv[3];
  if (command === 'soname') {
    process.stdout.write(`${soname(file)}\n`);
  } else if (command === 'is-elf') {
    process.exit(read(file) ? 0 : 1);
  } else if (command === 'dynamic') {
    process.exit(hasDynamic(file) ? 0 : 1);
  } else if (command === 'fix-align') {
    fixAlign(file);
  } else if (command === 'glibc') {
    glibc(file);
  } else {
    process.stderr.write('사용법: elf.cjs soname|is-elf|dynamic|fix-align|glibc 파일\n');
    process.exit(1);
  }
}

module.exports = { fixAlign };
