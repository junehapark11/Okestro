import {
  readFileSync,
} from 'node:fs';
import {
  arch,
  platform,
  release,
  type as osType,
  version,
} from 'node:os';

const OS_RELEASE_PATHS = [
  '/etc/os-release',
  '/usr/lib/os-release',
];

function unquoteOsReleaseValue(
  value,
) {
  const trimmed = value.trim();

  if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
    return trimmed
      .slice(1, -1)
      .replace(/\\(.)/g, '$1');
  }

  if (trimmed.startsWith("'") && trimmed.endsWith("'")) {
    return trimmed.slice(1, -1);
  }

  return trimmed;
}

function readOsReleaseFields(
  text,
) {
  const fields = {};

  for (const line of text.split('\n')) {
    const trimmed = line.trim();

    if (!trimmed || trimmed.startsWith('#')) {
      continue;
    }

    const separator = trimmed.indexOf('=');

    if (separator <= 0) {
      continue;
    }

    const key = trimmed.slice(0, separator);
    fields[key] = unquoteOsReleaseValue(
      trimmed.slice(separator + 1),
    );
  }

  return fields;
}

/*
 * Ubuntu, Rocky, RHEL, SUSE는 /etc/os-release 의 PRETTY_NAME 으로 구분합니다.
 * 파일이 없으면 커널 정보로 돌아갑니다.
 */
function readLinuxDistroName() {
  for (const path of OS_RELEASE_PATHS) {
    let text;

    try {
      text = readFileSync(path, 'utf8');
    } catch {
      continue;
    }

    const fields = readOsReleaseFields(text);
    const prettyName = fields.PRETTY_NAME?.trim();

    if (prettyName) {
      return prettyName;
    }

    const name = [
      fields.NAME,
      fields.VERSION || fields.VERSION_ID,
    ].filter(Boolean).join(' ').trim();

    if (name) {
      return name;
    }
  }

  return '';
}

export function formatLogOs() {
  const summary = `${platform()}/${arch()}`;

  if (platform() === 'win32') {
    const name = version().trim() || osType();

    return `${name} ${release()} (${summary})`;
  }

  if (platform() === 'linux') {
    const distro = readLinuxDistroName();

    if (distro) {
      return `${distro} (${summary})`;
    }
  }

  return `${osType()} ${release()} (${summary})`;
}

function machineArch() {
  switch (arch()) {
    case 'x64':
      return 'x86_64';
    case 'arm64':
      return 'aarch64';
    case 'ia32':
      return 'i686';
    default:
      return arch();
  }
}

/*
 * 헤더의 OS 줄입니다.
 * Linux는 PRETTY_NAME, 아키텍처는 uname -m 표기를 씁니다.
 */
export function formatHeaderOs() {
  const machine = machineArch();

  if (platform() === 'linux') {
    const distro = readLinuxDistroName();

    if (distro) {
      return `${distro} (${machine})`;
    }
  }

  if (platform() === 'win32') {
    const name = version().trim() || osType();

    return `${name} (${machine})`;
  }

  return `${osType()} ${release()} (${machine})`;
}
